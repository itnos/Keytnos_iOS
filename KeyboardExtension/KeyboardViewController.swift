import UIKit

/// Клавиатура-расширение: строка подсказок сверху, под ней клавиши.
/// Свайп: KeyboardView собирает точки и рисует след -> SwipeService распознаёт на своей очереди ->
/// TextInput вставляет слово в порядке жестов и показывает варианты замены.
/// Законченные слова учит личная база (PersonalDictionary) и отдаёт движку вторым словарём.
/// Пробел, который держат на месте, включает режим курсора: KeyboardView переводит палец в шаги,
/// TextInput и CursorMover двигают курсор по тексту.
/// Значок микрофона справа на пробеле включает голосовой ввод: VoiceController, движок tinyasr.
/// Глобус в нижнем ряду меняет язык, а удержание открывает над ним меню:
/// настройки (приложение Keytnos), свернуть клавиатуру, закрыть (следующая клавиатура).
final class KeyboardViewController: UIInputViewController {
    private let suggestionBar = SuggestionBar()
    private let keyboardView = KeyboardView()
    private let swipeService = SwipeService()
    private lazy var personal = PersonalDictionary(swipeService: swipeService)
    private let stats = SwipeStats()
    /// Отладочный счётчик старта свайпа: спасённые и потерянные свайпы, задержка касаний у краёв.
    private let startStats = SwipeStartStats()
    #if DEBUG
    /// Отладочные цифры в строке подсказок: движок и счётчик старта свайпа. Владелец 05.12.2026 попросил убрать
    /// их с клавиатуры, поэтому выключены; включить - true. Замеры и счётчик по-прежнему пишутся в журнал.
    private static let showsDebugInBar = false
    #endif
    private lazy var input = TextInput(proxy: textDocumentProxy)
    private var heightConstraint: NSLayoutConstraint?
    private var barHeightConstraint: NSLayoutConstraint?
    private var nextGestureId = 1
    /// Лёгкий отклик при входе в режим курсора.
    /// Голосовой ввод: панель с живым текстом встаёт на место клавиш, строка записи - на место подсказок.
    private lazy var voice = VoiceController(host: self, swipe: swipeService)
    /// Номера запросов вариантов к слову из панели голоса: отрицательные, чтобы не путать с набором.
    private var voiceRequestId = 0
    /// Панель смайликов: значок справа в строке подсказок открывает её на месте строки и клавиш (EmojiController).
    private lazy var emoji = EmojiController(host: self, history: emojiHistory)
    /// История смайликов живёт с клавиатурой: при каждом открытии она сверяется с общей папкой (перенос данных).
    private let emojiHistory = EmojiHistory()

    /// Язык запоминается между открытиями клавиатуры (настройки самого расширения, полный доступ не нужен).
    private static let languageKey = "keyboard.language"
    private var language = KeyboardLanguage(rawValue: UserDefaults.standard.string(forKey: languageKey) ?? "") ?? .russian {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: Self.languageKey) }
    }
    /// Ряд цифр над буквами: выключатель на главном экране приложения (файл `settings` в общей папке).
    /// Перечитывается при каждом открытии клавиатуры и по сигналу приложения (UserWordsFiles.settingsChanged).
    private var numberRow = KeyboardViewController.readSettings().numberRow
    /// Знаки мелко над буквами, долгое нажатие ставит знак: выключатель «Дополнительные символы», там же.
    private var extraSymbols = KeyboardViewController.readSettings().extraSymbols
    /// Звук и виброотклик нажатия клавиш: раздел «Звуки и вибрации» приложения, тот же файл `settings`.
    private let feedback = KeyFeedback()

    private var isCompact: Bool { traitCollection.verticalSizeClass == .compact }

    // MARK: - Жизненный цикл

    override func viewDidLoad() {
        super.viewDidLoad()
        for sub in [suggestionBar, keyboardView] as [UIView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(sub)
        }
        let barHeight = suggestionBar.heightAnchor.constraint(equalToConstant: 44)
        barHeightConstraint = barHeight
        NSLayoutConstraint.activate([
            suggestionBar.topAnchor.constraint(equalTo: view.topAnchor),
            suggestionBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            suggestionBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            barHeight,
            keyboardView.topAnchor.constraint(equalTo: suggestionBar.bottomAnchor),
            keyboardView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboardView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            keyboardView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        let height = view.heightAnchor.constraint(equalToConstant: 260)
        height.priority = UILayoutPriority(999)
        height.isActive = true
        heightConstraint = height
        voice.install(in: view, bar: suggestionBar, keys: keyboardView)
        emoji.install(in: view, bar: suggestionBar, keys: keyboardView)
        suggestionBar.onEmoji = { [weak self] in self?.emoji.open() }

        keyboardView.delegate = self
        keyboardView.onKeyDown = { [weak self] key, repeated in self?.playKeyFeedback(key, repeated: repeated) }
        keyboardView.onKeyHeld = { [weak self] in self?.feedback.keyHeld() }
        keyboardView.suggestionBar = suggestionBar  // нижнюю полоску строки клавиатура забирает себе ради свайпов
        keyboardView.layoutModel = layout(for: .letters)
        observeSettings()
        suggestionBar.onSelect = { [weak self] word in self?.input.choose(word) }
        input.onShiftChange = { [weak self] shift in
            if self?.emoji.isSearching == false { self?.keyboardView.shiftState = shift }  // запрос поиска - строчными
        }
        input.onSuggestionsChange = { [weak self] slots in self?.suggestionBar.show(slots) }
        input.onTypedWordChange = { [weak self] request in self?.suggest(for: request) }
        input.onWordCommitted = { [weak self] word in self?.learn(word) }
        input.onWordReverted = { [weak self] word in
            if let language = UserWords.language(of: word.text) { self?.personal.revert(word, language: language) }
        }
        suggestionBar.onLongPress = { [weak self] text in self?.offerToForget(text) }
        swipeService.onStateChange = { [weak self] state in self?.showEngineState(state) }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _: UITraitCollection) in
            self.applyTheme()
        }
        #if DEBUG
        if Self.showsDebugInBar { suggestionBar.showDebug("загрузка движка…") }
        keyboardView.onSwipeStartEvent = { [weak self] event in
            guard let self else { return }
            let line = self.startStats.record(event)  // счёт и журнал идут и без строки на клавиатуре
            if Self.showsDebugInBar { self.suggestionBar.showDebugCounter(line) }
        }
        suggestionBar.onDragOntoKeys = { [weak self] in
            guard let self else { return }
            let line = self.startStats.record(.lost(reason: "верх строки"))
            if Self.showsDebugInBar { self.suggestionBar.showDebugCounter(line) }
        }
        #endif
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyKeySettings()
        refreshForContext()
        personal.reload(fullAccess: hasFullAccess)
        KeyboardSetup.keyboardOpened(fullAccess: hasFullAccess)  // метка для «Как включить» в приложении
        emojiHistory.syncShared()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        personal.save()
        voice.keyboardWillDisappear()
        emoji.keyboardWillDisappear()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let compact = isCompact
        keyboardView.compact = compact
        // поиск смайликов (поле и ряд найденного) выше строки подсказок: клавиатура на это время выше
        let bar: CGFloat = compact ? 36 : 44
        let top = emoji.isSearching ? EmojiSearchView.height(compact: compact) : bar
        // клавиши - четыре обычных ряда; ряд цифр над буквами добавляет низкий ряд на всех страницах,
        // чтобы клавиатура не меняла высоту при переходе на «123»
        let keys: CGFloat = (compact ? 196 : 260) - bar
        let numberRowExtra = numberRow ? keys / 4 * KeyboardLayout.numberRowHeight : 0
        heightConstraint?.constant = keys + numberRowExtra + top
        barHeightConstraint?.constant = top
        keyboardView.topOverhang = compact ? 36 : 44  // окошко над верхним рядом может заходить на строку подсказок
        voice.setCompact(compact)
        emoji.setCompact(compact)
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        voice.memoryWarning()
        emoji.memoryWarning()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        refreshForContext()
        voice.fieldDidChange()
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        input.contextDidChange()
        voice.fieldDidChange()
    }

    private func layout(for page: KeyboardPage) -> KeyboardLayout {
        switch page {
        case .letters: return .letters(language, numberRow: numberRow, extraSymbols: extraSymbols)
        case .symbols: return .symbols(language)
        case .moreSymbols: return .symbols(language, more: true)
        }
    }

    private func refreshForContext() {
        applyTheme()
        keyboardView.returnKeyTitle = returnKeyTitle
        input.contextDidChange()
    }

    /// Надпись клавиши ввода: по полю, а в поиске смайликов «Готово» (назад к панели).
    private var returnKeyTitle: String? {
        emoji.isSearching ? "Готово" : Self.returnTitle(for: textDocumentProxy.returnKeyType)
    }

    private func applyTheme() {
        // Тема - по traitCollection расширения: система сама выставляет его тёмным, если поле просит
        // тёмную клавиатуру. textDocumentProxy.keyboardAppearance не годится: в симуляторе 04.12.2026
        // оно оставалось прежним после смены темы, и клавиши не перекрашивались.
        let dark = traitCollection.userInterfaceStyle == .dark
        let theme = KeyboardTheme.make(dark: dark)
        keyboardView.theme = theme
        suggestionBar.theme = theme
        voice.setTheme(dark: dark)
        emoji.setTheme(dark: dark)
    }

    private func showEngineState(_ state: SwipeService.State) {
        #if DEBUG
        guard Self.showsDebugInBar else { return }  // время загрузки движка и так пишется в журнал (SwipeService)
        switch state {
        case .loading: suggestionBar.showDebug("загрузка движка…")
        case .ready(let ms): suggestionBar.showDebug(String(format: "движок %.0f мс · %.0f МБ", ms, SwipeStats.footprintMB()))
        case .failed(let message): suggestionBar.showDebug("ошибка: \(message)")
        }
        #endif
    }

    /// Подсказки к слову, набранному нажатиями: ломаная через точки нажатий уходит в движок (TypingSuggester).
    private func suggest(for request: TypedWordRequest) {
        // на странице цифр буквенных клавиш нет: точки только у нажатых букв, остальное сделает словарь
        let geometry = keyboardView.geometry
        let centers = geometry?.letterCenters ?? (letters: "", x: [], y: [])
        let keys = Array(centers.letters)
        var points: [CGPoint] = []
        for (character, point) in zip(request.text, request.points) {
            if let point {
                points.append(point)
            } else if let i = Self.keyIndex(of: character, in: keys) {
                points.append(CGPoint(x: CGFloat(centers.x[i]), y: CGFloat(centers.y[i])))  // буква стояла в поле раньше
            }
        }
        if points.count != request.text.count { points = [] }  // не все буквы нашлись на клавишах: без движка
        let path = TypingSuggester.gesture(through: points, area: geometry?.lettersArea.size ?? CGSize(width: 396, height: 162))
        let touches = points.map { SIMD2(Float($0.x), Float($0.y)) }
        swipeService.suggest(TypingRequest(id: request.id, text: request.text, touches: touches,
                                           x: path.x, y: path.y, t: path.t)) { [weak self] result in
            self?.input.typedSuggestionsArrived(id: result.id, options: result.options)
        }
    }

    // MARK: - Выключатели приложения: ряд цифр и знаки над буквами

    /// Открытые клавиатуры этого процесса: сигнал приложения о новых настройках доходит до каждой.
    private static let liveControllers = NSHashTable<KeyboardViewController>.weakObjects()
    private static var settingsObserverAdded = false

    private static func readSettings() -> UserWordsSettings {
        UserWordsFiles.sharedFolder.map(UserWordsFiles.readSettings) ?? UserWordsSettings()
    }

    /// Выключатели перечитаны: если ряд цифр или знаки над буквами изменились, клавиши (и высота клавиатуры)
    /// меняются сразу.
    private func applyKeySettings() {
        let settings = Self.readSettings()
        // звук и вибрация - без полного доступа iOS их клавиатуре не даёт, поэтому и не просим
        feedback.apply(settings, allowed: hasFullAccess)
        guard settings.numberRow != numberRow || settings.extraSymbols != extraSymbols else { return }
        numberRow = settings.numberRow
        extraSymbols = settings.extraSymbols
        if keyboardView.layoutModel.page == .letters { keyboardView.layoutModel = layout(for: .letters) }
        view.setNeedsLayout()
    }

    /// Приложение после записи настроек шлёт сигнал Darwin: клавиатура, открытая в поле самого приложения,
    /// меняется, не дожидаясь следующего открытия. Подписка одна на процесс и не снимается.
    private func observeSettings() {
        Self.liveControllers.add(self)
        guard !Self.settingsObserverAdded else { return }
        Self.settingsObserverAdded = true
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.async {
                for controller in KeyboardViewController.liveControllers.allObjects { controller.applyKeySettings() }
            }
        }, UserWordsFiles.settingsChanged as CFString, nil, .deliverImmediately)
    }

    // MARK: - Личная база слов

    /// Слово закончено: учится в базе своего языка (по буквам слова, а не по раскладке: язык могли сменить
    /// между словом и пробелом). В полях, где набирают не слова человека, база не учится.
    /// Сами учатся только слова из словаря; если человек оставил своё написание (нажал слово в кавычках),
    /// а такого слова нет ни в словаре, ни в базе, - строка подсказок предлагает добавить его в мои слова.
    private func learn(_ word: CommittedWord) {
        guard learningAllowedHere, let language = UserWords.language(of: word.text) else { return }
        personal.learn(word, language: language) { [weak self] result in
            guard let self, result == .unknown, word.confirmed, self.suggestionBar.isEmpty else { return }
            self.suggestionBar.showOffer("+ «\(word.text)» в мои слова") { [weak self] in
                self?.personal.add(word, language: language)
                self?.suggestionBar.showNote("«\(word.text)» в моих словах")
            }
        }
    }

    /// Почта, адреса сайтов, цифры, логины, одноразовые коды и данные карт - не слова человека.
    /// В поля паролей и телефонов iOS сама ставит системную клавиатуру.
    private var learningAllowedHere: Bool {
        let proxy = textDocumentProxy
        if proxy.isSecureTextEntry == true { return false }
        switch proxy.keyboardType ?? .default {
        case .emailAddress, .URL, .numberPad, .phonePad, .namePhonePad, .decimalPad, .asciiCapableNumberPad,
             .numbersAndPunctuation:
            return false
        default:
            break
        }
        if let type = proxy.textContentType ?? nil, Self.privateContentTypes.contains(type) { return false }
        return true
    }

    private static let privateContentTypes: Set<UITextContentType> = [
        .username, .password, .newPassword, .oneTimeCode, .emailAddress, .URL, .telephoneNumber,
        .creditCardNumber, .creditCardSecurityCode, .creditCardExpiration, .creditCardExpirationMonth,
        .creditCardExpirationYear, .creditCardName, .creditCardGivenName, .creditCardMiddleName,
        .creditCardFamilyName, .creditCardType,
    ]

    /// Долгое нажатие на вариант: слово личной базы можно забыть, про слово общего словаря или нецензурное - подсказка.
    private func offerToForget(_ text: String) {
        guard let language = UserWords.language(of: text) else { return }
        personal.contains(text, language: language) { [weak self] has in
            guard let self else { return }
            guard has else {
                let listed = language == ProfanityWords.language && ProfanityWords.entry(text.lowercased()) != nil
                self.suggestionBar.showNote(listed ? "«\(text)» из нецензурных слов, выключаются в «Персонализации»"
                                                   : "«\(text)» из общего словаря")
                return
            }
            self.suggestionBar.showPrompt("Забыть «\(text)»") { [weak self] in
                self?.personal.forget(text, language: language)
                self?.suggestionBar.showNote("Слово «\(text)» забыто")
            }
        }
    }

    /// Клавиша буквы: заглавные, «ё», «ъ» и буквы со знаками (é) - по своей основной клавише.
    private static func keyIndex(of character: Character, in keys: [Character]) -> Int? {
        var s = String(character).lowercased()
        if s == "ё" { s = "е" } else if s == "ъ" { s = "ь" }
        if let c = s.first, let i = keys.firstIndex(of: c) { return i }
        let base = s.folding(options: .diacriticInsensitive, locale: nil)
        return base.first.flatMap { keys.firstIndex(of: $0) }
    }

    private static func returnTitle(for type: UIReturnKeyType?) -> String? {
        switch type ?? .default {
        case .go, .route, .join: return "Перейти"
        case .google, .yahoo, .search: return "Найти"
        case .send: return "Отправить"
        case .next: return "Далее"
        case .done: return "Готово"
        case .continue: return "Продолжить"
        default: return nil
        }
    }
}

// MARK: - Клавиши и свайп

extension KeyboardViewController: KeyboardViewDelegate {
    func keyboardView(_ view: KeyboardView, didTap key: Key, text: String?, at point: CGPoint?) {
        if emoji.isSearching, searchTap(key, text: text) { return }
        switch key.action {
        case .page(let page):
            keyboardView.layoutModel = layout(for: page)
        case .globe:
            // глобус меняет язык, как свайп по пробелу; со страниц знаков сразу возвращает буквы
            language = language.switched(1)
            keyboardView.layoutModel = layout(for: .letters)
        default:
            input.handleTap(key, text: text, point: point)
            // пробел на страницах знаков («123» и «#+=») возвращает буквы, как в системной клавиатуре
            if key.action == .space, keyboardView.layoutModel.page != .letters {
                keyboardView.layoutModel = layout(for: .letters)
            }
        }
    }

    func keyboardViewDidBeginSwipe(_ view: KeyboardView) {}

    func keyboardView(_ view: KeyboardView, didFinishSwipe gesture: SwipeGesture) {
        guard gesture.x.count >= 2 else { return }
        let id = nextGestureId
        nextGestureId += 1
        if emoji.isSearching {  // слово свайпа - в запрос поиска смайликов, не в поле
            swipeService.recognize(gesture, id: id) { [weak self] result in
                if let word = TextInput.options(from: result.candidates).first { self?.emoji.typeWord(word) }
            }
            return
        }
        input.swipeSubmitted(id: id)
        swipeService.recognize(gesture, id: id) { [weak self] result in
            guard let self else { return }
            let options = TextInput.options(from: result.candidates)
            self.input.swipeRecognized(id: result.gestureId, options: options)
            let line = self.stats.record(result, word: options.first, insertedAt: CACurrentMediaTime())
            #if DEBUG
            if Self.showsDebugInBar { self.suggestionBar.showDebug(line) }
            #else
            _ = line
            #endif
        }
    }

    func keyboardViewDidCancelSwipe(_ view: KeyboardView) {}

    func keyboardView(_ view: KeyboardView, didChangeGeometry geometry: KeyboardGeometry) {
        guard view.layoutModel.page == .letters else { return }
        let centers = geometry.letterCenters
        guard !centers.letters.isEmpty else { return }
        // первый раз грузит движок, при смене языка - словарь, иначе только центры клавиш
        let keyScale = SIMD2(Float(geometry.lettersArea.width / geometry.unit), Float(geometry.lettersArea.height / geometry.unit))
        swipeService.configure(language: view.layoutModel.language, letters: centers.letters, x: centers.x, y: centers.y,
                               keyScale: keyScale)
    }

    func keyboardView(_ view: KeyboardView, didSwipeSpace direction: Int) {
        // клавиши просто перерисовываются на другом языке, без анимации сдвига;
        // со страниц знаков («123», «#+=») смена языка возвращает буквы, как и нажатие на пробел
        language = language.switched(direction)
        keyboardView.layoutModel = layout(for: .letters)
    }

    // в поиске смайликов клавиши набирают запрос: курсор поля и голос не включаются

    func keyboardViewDidBeginCursorMode(_ view: KeyboardView) {
        guard !emoji.isSearching else { return }
        // вибрация - по настройке «Виброотклик клавиш» и её силе, как у окошка долгого нажатия;
        // без полного доступа её нет (KeyFeedback.apply)
        feedback.keyHeld()
        input.beginCursorMode(lineWidth: max(120, view.bounds.width - CursorMover.fieldInset))
    }

    func keyboardView(_ view: KeyboardView, didMoveCursorColumns columns: Int, lines: Int) {
        guard !emoji.isSearching else { return }
        input.moveCursor(columns: columns, lines: lines)
    }

    func keyboardViewDidEndCursorMode(_ view: KeyboardView) {
        guard !emoji.isSearching else { return }
        input.endCursorMode()
    }

    func keyboardViewDidTouchMic(_ view: KeyboardView) {
        guard !emoji.isSearching else { return }
        voice.micTouched()
    }

    func keyboardViewDidBeginVoiceHold(_ view: KeyboardView) {
        guard !emoji.isSearching else { return }
        voice.holdBegan()
    }

    func keyboardViewDidEndVoiceHold(_ view: KeyboardView, cancelled: Bool) {
        guard !emoji.isSearching else { return }
        voice.holdEnded(cancelled: cancelled)
    }

    func keyboardView(_ view: KeyboardView, didChooseGlobeMenu item: GlobeMenuItem) {
        switch item {
        case .settings: openSettingsApp()
        case .hideKeyboard: dismissKeyboard()
        case .nextKeyboard: advanceToNextInputMode()
        }
    }
}

// MARK: - Меню глобуса: настройки

extension KeyboardViewController {
    /// Адрес приложения-контейнера: схема прописана в Keyboard/Info.plist.
    private static let settingsURL = URL(string: "net.sit30.keytnos://settings")!

    /// «Настройки» в меню глобуса открывают приложение Keytnos. UIApplication.shared расширению
    /// недоступен, поэтому приложение берётся из цепочки ответчиков: так советует Apple (DTS на форуме
    /// разработчиков, тема 812091, январь 2026). С iOS 26 iOS выполняет это, только если у клавиатуры
    /// полный доступ (там же). Перед уходом личная база записывается, чтобы приложение показало свежую.
    private func openSettingsApp() {
        personal.save()
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(Self.settingsURL, options: [:]) { [weak self] opened in
                    if !opened { self?.settingsDidNotOpen() }
                }
                return
            }
            responder = current.next
        }
        settingsDidNotOpen()
    }

    private func settingsDidNotOpen() {
        suggestionBar.showNote(hasFullAccess ? "Настройки не открылись" : "Для настроек нужен полный доступ")
    }
}

// MARK: - Голос

extension KeyboardViewController: VoiceHost {
    var voiceProxy: UITextDocumentProxy { textDocumentProxy }
    var voiceHasFullAccess: Bool { hasFullAccess }
    var voiceLanguage: KeyboardLanguage { language }

    /// Язык записи и клавиатуры меняются вместе: после голоса клавиши уже на нужном языке.
    func voiceSwitchLanguage() {
        language = language.switched(1)
        keyboardView.layoutModel = layout(for: .letters)
    }

    func voiceShowKeys(_ visible: Bool) {
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.keyboardView.alpha = visible ? 1 : 0
        }
    }

    func voiceDidEditText() {
        input.contextDidChange()
    }

    /// Варианты к слову из панели: как подсказки к слову, набранному нажатиями, по центрам его букв.
    func voiceAlternatives(for word: String, completion: @escaping ([String]) -> Void) {
        let geometry = keyboardView.geometry
        let centers = geometry?.letterCenters ?? (letters: "", x: [], y: [])
        let keys = Array(centers.letters)
        var points: [CGPoint] = []
        for character in word {
            guard let i = Self.keyIndex(of: character, in: keys) else {
                points = []  // слово не на языке клавиш: только словарь
                break
            }
            points.append(CGPoint(x: CGFloat(centers.x[i]), y: CGFloat(centers.y[i])))
        }
        let path = TypingSuggester.gesture(through: points, area: geometry?.lettersArea.size ?? CGSize(width: 396, height: 162))
        let touches = points.map { SIMD2(Float($0.x), Float($0.y)) }
        voiceRequestId -= 1
        swipeService.suggest(TypingRequest(id: voiceRequestId, text: word, touches: touches,
                                           x: path.x, y: path.y, t: path.t)) { result in
            completion(result.options)
        }
    }

    func voiceHaptic() {
        feedback.keyHeld()  // по настройке «Виброотклик клавиш», как режим курсора
    }
}

// MARK: - Смайлики

extension KeyboardViewController: EmojiHost {
    var emojiLanguage: KeyboardLanguage { language }

    func emojiInsert(_ emoji: String) {
        input.insertEmoji(emoji)
    }

    func emojiDeleteBackward() {
        input.handleTap(Key(action: .backspace, width: 1), text: nil)
    }

    /// Панель - на месте строки подсказок и клавиш; поиск - клавиши видны, строку подсказок заменяют поле
    /// и ряд найденного, нижняя полоска строки клавишам не нужна. Закрыли панель - буквы.
    func emojiModeDidChange(_ mode: EmojiMode) {
        suggestionBar.isHidden = mode != .closed
        keyboardView.isHidden = mode == .panel
        keyboardView.suggestionBar = mode == .closed ? suggestionBar : nil
        if mode != .panel { keyboardView.layoutModel = layout(for: .letters) }
        keyboardView.shiftState = mode == .search ? .off : input.shift
        keyboardView.returnKeyTitle = returnKeyTitle
        view.setNeedsLayout()
    }

    /// Поиск смайликов: буквы, знаки, пробел и «стереть» правят запрос, ввод возвращает к панели.
    /// Остальные клавиши (страницы знаков, глобус) работают как обычно.
    fileprivate func searchTap(_ key: Key, text: String?) -> Bool {
        switch key.action {
        case .letter, .symbol:
            if let text { emoji.type(text) }
        case .space:
            emoji.type(" ")
            if keyboardView.layoutModel.page != .letters { keyboardView.layoutModel = layout(for: .letters) }
        case .backspace:
            emoji.deleteBackward()
        case .returnKey:
            emoji.endSearch()
        case .shift:
            break
        default:
            return false
        }
        return true
    }
}

// MARK: - Звук и виброотклик

extension KeyboardViewController {
    /// Палец коснулся клавиши (repeated - повтор «стереть» по удержанию): звук и вибрация, если они включены
    /// в приложении. Звук - как у клавиатуры iOS: свой у букв и знаков, у «стереть» и у служебных клавиш.
    fileprivate func playKeyFeedback(_ key: Key, repeated: Bool) {
        let sound: KeyFeedback.Sound
        switch key.action {
        case .letter, .symbol: sound = .input
        case .backspace: sound = .delete
        default: sound = .modifier
        }
        feedback.keyDown(sound, repeated: repeated)
    }
}
