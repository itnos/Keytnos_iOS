import AVFAudio
import UIKit
import os

/// Что голосовому вводу нужно от контроллера клавиатуры.
protocol VoiceHost: AnyObject {
    var voiceProxy: UITextDocumentProxy { get }
    var voiceHasFullAccess: Bool { get }
    var voiceLanguage: KeyboardLanguage { get }
    /// Средняя кнопка панели: язык клавиатуры и записи меняются вместе.
    func voiceSwitchLanguage()
    /// Клавиши уходят под панель голоса или возвращаются.
    func voiceShowKeys(_ visible: Bool)
    /// Голос поменял текст поля: TextInput сверяет своё (Shift, слово у курсора).
    func voiceDidEditText()
    /// Варианты замены слова из словаря клавиатуры: похожие слова, другие окончания.
    func voiceAlternatives(for word: String, completion: @escaping ([String]) -> Void)
    /// Лёгкий отклик при начале записи.
    func voiceHaptic()
}

/// Голосовой ввод прямо на клавиатуре:
/// удержание значка микрофона справа на пробеле включает запись, клавиши уступают место панели с живым текстом.
/// Короткое удержание - запись без рук до «Готово», удержание дольше 1,2 с - как рация (отпустил - конец).
/// «Пауза» дослушивает ещё секунду и закрывает фразу; в паузе микрофон слушает, но звук в текст не идёт.
/// «Готово» и отпущенный палец ждут конца слова (до секунды). Готовая фраза сразу встаёт в поле, туда, где курсор;
/// слова в панели можно заменить вариантом или стереть, крестик стирает надиктованное (5 с можно вернуть).
/// Движок tinyasr качается при первом включении, запись при этом уже идёт и потом догоняется.
/// Пока голос открыт (от начала записи до возврата клавиш), экран сам не гаснет: ScreenAwake.
final class VoiceController: NSObject {
    enum Phase { case idle, recording, tail, paused, keys, finishing }

    private weak var host: VoiceHost?
    private let engine = VoiceEngine()
    private var capture: VoiceCapture?
    private var downloader: VoiceModelDownloader?
    private let panel = VoicePanelView()
    private let strip = VoiceStripView()
    private let screenAwake = ScreenAwake()
    private weak var bar: UIView?
    private weak var rootView: UIView?
    private var displayLink: CADisplayLink?
    private let log = Logger(subsystem: "net.sit30.keytnos", category: "voice")

    private(set) var phase: Phase = .idle
    private var ptt = false
    private var holdStarted: TimeInterval = 0
    /// Дослушивание: true - после него конец записи («Готово»), false - пауза.
    private var finishAfterTail = false
    private var tailStarted: TimeInterval = 0
    private var tailUntil: TimeInterval = 0
    private var pausedAt: TimeInterval = 0
    private var recorded: TimeInterval = 0
    private var lastFrame: TimeInterval = 0
    private var lastSpeech: TimeInterval = 0
    /// Последнее касание панели (слово, вариант, «Стереть», крестик, «Вернуть»): пока человек правит текст,
    /// запись без рук по тишине не кончается, и клавиши не возвращаются у него под пальцем.
    private var lastTouch: TimeInterval = 0
    private var level: Float = 0
    private var speaking = false
    private var language: KeyboardLanguage = .russian
    private var downloading = false
    private var downloadText = ""
    private var downloadProgress = 0.0
    /// После «Готово» ждём последние слова tinyasr: они ещё встанут в поле.
    private var awaitingFinal = false

    /// Надиктованное в этой записи по местам поля (курсор переставили - новое место).
    private var regions: [VoiceRegion] = []
    /// Открытое предложение: уточнённые слова и быстрый живой проход.
    private var draft: (open: [String], tail: [String]) = ([], [])
    /// Крестик: слова закрытого им предложения идут не в поле, а в «Вернуть».
    private var discarding = false
    private struct Undo {
        var region: Int?
        var phrases: [VoicePhrase]
        var discarded: [String]
    }
    private var undo: Undo?
    private var undoTimer: Timer?
    private struct WordRef: Equatable {
        let region: Int
        let phrase: Int
        let word: Int
    }
    private var selection: WordRef?
    private var selectionOptions: [String] = []
    private var selectionTimer: Timer?
    private var unloadTimer: Timer?
    private var messageTimer: Timer?
    #if DEBUG
    private var testSource: VoiceFileSource?
    #endif

    /// Сколько ждать тишины в записи без рук до конца записи, и сколько можно стоять на паузе.
    private static let silenceLimit: TimeInterval = 15
    private static let pauseLimit: TimeInterval = 120
    /// Сколько держать движок в памяти после записи.
    private static let unloadDelay: TimeInterval = 30

    init(host: VoiceHost, swipe: SwipeService) {
        self.host = host
        super.init()
        engine.spelling = { [weak swipe] word, language in
            swipe?.dictionarySpelling(of: word, language: language.rawValue)
        }
        engine.onEvents = { [weak self] events in self?.handle(events) }
        engine.onLevel = { [weak self] level, speaking in self?.levelChanged(level, speaking: speaking) }
        engine.onModelState = { [weak self] state in self?.modelStateChanged(state) }
    }

    /// Панель встаёт на место клавиш, строка - на место подсказок; обе спрятаны, пока голос не включён.
    func install(in root: UIView, bar: UIView, keys: UIView) {
        rootView = root
        self.bar = bar
        screenAwake.attach(to: root)
        for view in [panel, strip] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.isHidden = true
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: bar.topAnchor),
            strip.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            strip.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            panel.topAnchor.constraint(equalTo: keys.topAnchor),
            panel.leadingAnchor.constraint(equalTo: keys.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: keys.trailingAnchor),
            panel.bottomAnchor.constraint(equalTo: keys.bottomAnchor),
        ])
        panel.pauseButton.addTarget(self, action: #selector(pauseTapped), for: .touchUpInside)
        panel.middleButton.addTarget(self, action: #selector(middleTapped), for: .touchUpInside)
        panel.doneButton.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
        panel.text.onTap = { [weak self] key in self?.wordTapped(key) }
        strip.onClear = { [weak self] in self?.clearAll() }
        strip.onUndo = { [weak self] in self?.undoClear() }
        strip.onResume = { [weak self] in self?.resume() }
        strip.onDone = { [weak self] in self?.finishNow() }
        strip.onOption = { [weak self] i in self?.replaceSelection(with: i) }
        strip.onDelete = { [weak self] in self?.deleteSelection() }
    }

    func setTheme(dark: Bool) {
        let theme = VoiceTheme.make(dark: dark)
        panel.theme = theme
        strip.theme = theme
    }

    func setCompact(_ compact: Bool) {
        panel.setCompact(compact)
    }

    var isActive: Bool { phase != .idle }

    // MARK: - Пробел

    /// Палец опустился на значок микрофона: окно WebKit готовится заранее, к концу удержания оно уже загружено.
    func micTouched() {
        guard phase == .idle, host?.voiceHasFullAccess == true,
              AVAudioApplication.shared.recordPermission == .granted else { return }
        _ = ensureCapture()
    }

    /// Значок микрофона держали 0,38 с: запись (в паузе с клавишами - продолжить запись).
    func holdBegan() {
        if phase == .keys { return resume() }
        guard phase == .idle, let host else { return }
        guard host.voiceHasFullAccess else {
            return showMessage("Для голоса включите полный доступ: Настройки → Основные → Клавиатура → Клавиатуры → Keytnos")
        }
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            break
        case .denied:
            return showMessage("Микрофон выключен: Настройки → Приложения → Keytnos → Микрофон")
        default:
            return showMessage("Разрешите микрофон в приложении Keytnos, раздел «Жесты и голос»")
        }
        begin()
    }

    /// Палец, включивший запись, поднят. Держал дольше 1,2 с - рация: конец записи (с дослушиванием слова).
    /// Короче - запись продолжается без рук до «Готово».
    func holdEnded(cancelled: Bool) {
        guard ptt else { return }
        ptt = false
        if !cancelled, phase == .recording, now - holdStarted > 1.2 {
            doneTapped()
        } else {
            render()
        }
    }

    // MARK: - Жизнь клавиатуры

    /// Поле изменилось (текст или курсор). Если перед курсором уже не то, что записал голос, место «отцепляется»:
    /// старое больше не правится, новое встанет туда, где курсор.
    func fieldDidChange() {
        guard phase != .idle || awaitingFinal, let r = regions.indices.last, !regions[r].detached else { return }
        let context = host?.voiceProxy.documentContextBeforeInput ?? ""
        guard !regions[r].matches(context: context) else { return }
        regions[r].detached = true
        if selection?.region == r { dropSelection() }
        render()
    }

    /// Клавиатура уходит: запись заканчивается (последние слова ещё встанут в поле), микрофон и движок освобождаются.
    func keyboardWillDisappear() {
        if phase != .idle { finishNow() }
        screenAwake.release()  // и если панель ещё ждёт загрузку движка
        downloader?.cancel()
        capture?.tearDown()
        capture = nil
        unloadTimer?.invalidate()
        engine.unload()
    }

    func memoryWarning() {
        guard phase == .idle else { return }
        engine.unload()
    }

    // MARK: - Запись

    private var now: TimeInterval { CACurrentMediaTime() }

    private func begin() {
        guard let host else { return }
        language = host.voiceLanguage
        ptt = true
        holdStarted = now
        recorded = 0
        lastSpeech = now
        lastFrame = now
        regions = []
        draft = ([], [])
        discarding = false
        awaitingFinal = false
        undo = nil
        selection = nil
        unloadTimer?.invalidate()
        phase = .recording
        log.info("voice: запись, \(self.language.rawValue, privacy: .public)")
        host.voiceHaptic()
        prepareEngine()
        engine.start(language: language)
        startCapture()
        panel.wave.reset()  // новая запись начинается с ровной строки точек
        showUI(true)
        screenAwake.hold()
        startDisplayLink()
        updateStripMode()
        render()
    }

    /// Движок в памяти, грузится или качается: звук до его готовности копится.
    private func prepareEngine() {
        switch engine.modelState {
        case .ready, .loading:
            break
        case .unloaded, .failed:
            if VoiceModel.isInstalled {
                engine.load()
            } else if !downloading {
                startDownload()
            }
        }
    }

    @objc private func pauseTapped() {
        switch phase {
        case .recording: startTail(finish: false)
        case .paused: resume()
        default: break
        }
    }

    /// Средняя кнопка: во время записи - язык, в паузе - «Клавиши».
    @objc private func middleTapped() {
        switch phase {
        case .recording, .tail:
            host?.voiceSwitchLanguage()
            language = host?.voiceLanguage ?? language
            engine.finish(restart: phase == .recording || !finishAfterTail ? language : nil)
            render()
        case .paused:
            phase = .keys
            dropSelection()
            panel.isHidden = true
            host?.voiceShowKeys(true)
            updateStripMode()
            render()
        default:
            break
        }
    }

    /// «Готово»: если человек ещё говорит - дослушать конец слова (до секунды), в тишине - сразу.
    @objc private func doneTapped() {
        switch phase {
        case .recording:
            if now - lastSpeech < 0.25 { startTail(finish: true) } else { finishNow() }
        case .tail:
            finishAfterTail = true
        case .paused, .keys:
            finishNow()
        default:
            break
        }
    }

    private func startTail(finish: Bool) {
        ptt = false
        finishAfterTail = finish
        tailStarted = now
        tailUntil = now + 1
        phase = .tail
        if !finish { panel.pauseButton.runFill(duration: 1) }
        render()
    }

    private func endTail() {
        panel.pauseButton.runFill(duration: nil)
        if finishAfterTail { return finishNow() }
        // пауза: tinyasr закрывает фразу, дальше звук в текст не идёт, микрофон слушает (не съест первое слово)
        engine.finish { [weak self] in self?.clearDraft() }
        phase = .paused
        pausedAt = now
        render()
    }

    private func resume() {
        guard phase == .paused || phase == .keys else { return }
        if phase == .keys {
            host?.voiceShowKeys(false)
            panel.isHidden = false
        }
        phase = .recording
        lastSpeech = now
        engine.start(language: language)
        updateStripMode()
        render()
    }

    /// Конец записи: микрофон выключается, tinyasr доразбирает последнее, конец текста доводится («.»).
    /// Пока движок качается, панель ждёт: сказанное разберётся после загрузки.
    private func finishNow() {
        guard phase != .idle, phase != .finishing else { return }
        stopCapture()
        panel.pauseButton.runFill(duration: nil)
        awaitingFinal = true
        engine.finish { [weak self] in self?.finalWordsArrived() }
        if downloading || engine.modelState == .loading {
            phase = .finishing
            dropSelection()
            render()
        } else {
            close()
        }
    }

    private func finalWordsArrived() {
        clearDraft()
        if awaitingFinal {
            awaitingFinal = false
            tidyEnd()
        }
        if phase == .finishing { close() }
        scheduleUnload()
    }

    /// Клавиши возвращаются.
    private func close() {
        phase = .idle
        ptt = false
        stopDisplayLink()
        dropSelection()
        undoTimer?.invalidate()
        undo = nil
        showUI(false)
        screenAwake.release()
        host?.voiceDidEditText()
    }

    // MARK: - Звук

    private func ensureCapture() -> VoiceCapture {
        if let capture { return capture }
        let capture = VoiceCapture()
        capture.onStarted = { [weak self] rate in self?.engine.setInputRate(rate) }
        capture.onAudio = { [weak self] base64 in self?.engine.push(base64: base64) }
        capture.onFailure = { [weak self] failure in self?.captureFailed(failure) }
        if let rootView { capture.attach(to: rootView) }
        self.capture = capture
        return capture
    }

    private func startCapture() {
        #if DEBUG
        if let url = VoiceFileSource.testFile(), let source = VoiceFileSource(url: url, sink: { [weak self] samples in
            self?.engine.push(samples: samples)
        }) {
            log.info("voice: отладка, звук из \(url.lastPathComponent, privacy: .public)")
            testSource = source
            source.start()
            return
        }
        #endif
        ensureCapture().start()
    }

    private func stopCapture() {
        capture?.stop()
        #if DEBUG
        testSource?.stop()
        testSource = nil
        #endif
    }

    private func captureFailed(_ failure: VoiceCapture.Failure) {
        guard phase != .idle, phase != .finishing else { return }
        let text: String
        switch failure {
        case .denied: text = "Нет доступа к микрофону: разрешите его в приложении Keytnos"
        case .unavailable(let reason): text = "Запись недоступна (\(reason)). Возможно, включён режим блокировки"
        case .interrupted: text = "Запись прервалась"
        }
        finishNow()
        showMessage(text)
    }

    private func levelChanged(_ level: Float, speaking: Bool) {
        self.level = level
        self.speaking = speaking
        if speaking, phase == .recording || phase == .tail { lastSpeech = now }
    }

    // MARK: - Движок

    private func startDownload() {
        if downloader == nil {
            let downloader = VoiceModelDownloader()
            downloader.onProgress = { [weak self] progress in self?.downloadProgressed(progress) }
            downloader.onFinish = { [weak self] result in self?.downloadFinished(result) }
            self.downloader = downloader
        }
        downloading = true
        downloadProgress = 0
        downloadText = "Загрузка 0 из \(Self.megabytes(VoiceModel.downloadSize)) МБ"
        downloader?.start()
    }

    private func downloadProgressed(_ progress: VoiceModelDownloader.Progress) {
        downloadProgress = Double(progress.received) / Double(max(1, progress.total))
        if progress.installing {
            downloadText = "Готовлю движок…"
        } else {
            var text = "Загрузка \(Self.megabytes(progress.received)) из \(Self.megabytes(progress.total)) МБ"
            if let left = progress.secondsLeft { text += " · ещё \(max(1, Int(left.rounded(.up)))) с" }
            downloadText = text
        }
        render()
    }

    private func downloadFinished(_ result: Result<Void, Error>) {
        downloading = false
        switch result {
        case .success:
            engine.load()
        case .failure(let error):
            engine.fail(error.localizedDescription)
            if let failure = error as? VoiceModel.Failure, case .cancelled = failure { break }
            if phase != .idle {
                awaitingFinal = false
                close()
                showMessage("Движок не скачался: \(error.localizedDescription)")
            }
        }
        render()
    }

    private func modelStateChanged(_ state: VoiceEngine.ModelState) {
        if case .failed(let reason) = state, phase != .idle, !downloading {
            awaitingFinal = false
            stopCapture()
            close()
            showMessage("Движок не загрузился: \(reason)")
        }
        render()
    }

    private func scheduleUnload() {
        unloadTimer?.invalidate()
        unloadTimer = Timer.scheduledTimer(withTimeInterval: Self.unloadDelay, repeats: false) { [weak self] _ in
            guard let self, self.phase == .idle else { return }
            self.engine.unload()
            self.capture?.tearDown()
            self.capture = nil
        }
    }

    private static func megabytes(_ bytes: Int64) -> Int {
        Int((Double(bytes) / 1_048_576).rounded())
    }

    // MARK: - Слова tinyasr

    private func handle(_ events: [VoiceEvent]) {
        guard phase != .idle || awaitingFinal else { return }
        var flash = Set<Int>()
        for event in events {
            switch event {
            case .partial(let open, let tail):
                guard !discarding else { continue }
                let old = draft.open + draft.tail
                draft = (open, tail)
                let new = open + tail
                if !new.isEmpty { lastSpeech = now }
                let base = nextPhraseRef
                for i in new.indices where i < old.count && old[i] != new[i] {
                    flash.insert(Self.key(WordRef(region: base.region, phrase: base.phrase, word: i)))
                }
            case .commit(let words, let firstCanLower, let sessionStart):
                if discarding {
                    undo?.discarded += words
                    continue
                }
                let old = draft.open + draft.tail
                draft = ([], [])
                guard let ref = commit(VoicePhrase(words: words, sessionStart: sessionStart, firstCanLower: firstCanLower))
                else { continue }
                lastSpeech = now
                let shown = regions[ref.region].displayWords[ref.phrase]
                for i in shown.indices where i < old.count && old[i] != shown[i] {
                    flash.insert(Self.key(WordRef(region: ref.region, phrase: ref.phrase, word: i)))
                }
            }
        }
        render(flash: flash)
    }

    /// Готовая фраза - в поле, к своему месту. Если место потеряно (курсор переставили), новое место у курсора.
    private func commit(_ phrase: VoicePhrase) -> WordRef? {
        guard !phrase.words.isEmpty else { return nil }
        var r = regionForAppending()
        regions[r].phrases.append(phrase)
        if !write(region: r) {
            regions[r].phrases.removeLast()
            r = newRegion()
            regions[r].phrases.append(phrase)
            guard write(region: r) else {
                log.error("voice: фраза не встала в поле")
                return nil
            }
        }
        return WordRef(region: r, phrase: regions[r].phrases.count - 1, word: 0)
    }

    private func regionForAppending() -> Int {
        if let r = regions.indices.last, !regions[r].detached {
            let context = host?.voiceProxy.documentContextBeforeInput ?? ""
            if regions[r].matches(context: context) { return r }
            regions[r].detached = true
        }
        return newRegion()
    }

    private func newRegion() -> Int {
        let proxy = host?.voiceProxy
        let context = proxy?.documentContextBeforeInput ?? ""
        let rule: VoiceTextRules.Capitalization
        switch proxy?.autocapitalizationType ?? .sentences {
        case .none: rule = .none
        case .words: rule = .words
        case .allCharacters: rule = .all
        default: rule = .sentences
        }
        regions.append(VoiceRegion(leadingSpace: VoiceTextRules.needsSpace(after: context),
                                   startsSentence: VoiceTextRules.startsSentence(after: context, rule: rule)))
        return regions.count - 1
    }

    /// Поле догоняет место r: стирается расходящийся хвост, вписывается новый. false - поле перед курсором
    /// уже не то, место отцеплено.
    @discardableResult
    private func write(region r: Int) -> Bool {
        guard let proxy = host?.voiceProxy, regions.indices.contains(r) else { return false }
        let target = regions[r].text
        let context = proxy.documentContextBeforeInput ?? ""
        guard !regions[r].detached, regions[r].matches(context: context),
              let edit = VoiceRegion.edit(from: regions[r].written, to: target, context: context) else {
            regions[r].detached = true
            return false
        }
        for _ in 0..<edit.delete { proxy.deleteBackward() }
        if !edit.insert.isEmpty { proxy.insertText(edit.insert) }
        regions[r].written = target
        host?.voiceDidEditText()
        return true
    }

    /// Конец записи: последнее слово без запятой и с точкой, если предложение не закончено.
    private func tidyEnd() {
        guard let r = regions.indices.last, !regions[r].detached,
              let p = regions[r].phrases.indices.last, let w = regions[r].phrases[p].words.indices.last else { return }
        let word = regions[r].phrases[p].words[w]
        let finished = VoiceTextRules.finished(word)
        guard finished != word else { return }
        regions[r].phrases[p].words[w] = finished
        if !write(region: r) { regions[r].phrases[p].words[w] = word }
    }

    private func clearDraft() {
        guard !draft.open.isEmpty || !draft.tail.isEmpty else { return }
        draft = ([], [])
        render()
    }

    // MARK: - Правка слов

    /// Куда встанет следующая фраза: в текущее место или в новое.
    private var nextPhraseRef: (region: Int, phrase: Int) {
        if let r = regions.indices.last, !regions[r].detached { return (r, regions[r].phrases.count) }
        return (regions.count, 0)
    }

    private static func key(_ ref: WordRef) -> Int { ref.region * 1_000_000 + ref.phrase * 1_000 + ref.word }

    private static func ref(_ key: Int) -> WordRef {
        WordRef(region: key / 1_000_000, phrase: key / 1_000 % 1_000, word: key % 1_000)
    }

    private func displayedWord(at ref: WordRef) -> String? {
        guard regions.indices.contains(ref.region) else { return nil }
        let words = regions[ref.region].displayWords
        guard words.indices.contains(ref.phrase), words[ref.phrase].indices.contains(ref.word) else { return nil }
        return words[ref.phrase][ref.word]
    }

    /// Нажали на законченное слово: сверху варианты из словаря клавиатуры и «Стереть» (6 с или до нового нажатия).
    private func wordTapped(_ key: Int) {
        lastTouch = now  // и повторное нажатие, снимающее выделение, продлевает запись
        let ref = Self.ref(key)
        if selection == ref { return dropSelection() }
        guard let word = displayedWord(at: ref), !regions[ref.region].detached else { return }
        selection = ref
        selectionOptions = []
        let parts = VoiceTextRules.split(word)
        // «Стереть» сразу на своём месте, варианты подъедут, когда их найдёт словарь
        strip.showOptions(parts.core.isEmpty ? [] : nil)
        selectionTimer?.invalidate()
        selectionTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in self?.dropSelection() }
        render()
        guard !parts.core.isEmpty else { return }
        host?.voiceAlternatives(for: parts.core.lowercased()) { [weak self] options in
            guard let self, self.selection == ref else { return }
            var seen = Set([VoiceTextRules.normalized(parts.core)])
            var list: [String] = []
            for option in options where list.count < 2 && seen.insert(VoiceTextRules.normalized(option)).inserted {
                list.append(parts.lead + Self.cased(option, like: parts.core) + parts.trail)
            }
            self.selectionOptions = list
            self.strip.showOptions(list)
        }
    }

    private static func cased(_ option: String, like word: String) -> String {
        if VoiceTextRules.isAllCaps(word) { return option.uppercased() }
        if word.first?.isUppercase == true { return VoiceTextRules.capitalizedFirst(option) }
        return option
    }

    private func replaceSelection(with index: Int) {
        lastTouch = now
        guard let ref = selection, selectionOptions.indices.contains(index), displayedWord(at: ref) != nil else { return dropSelection() }
        let old = regions[ref.region].phrases[ref.phrase].words[ref.word]
        regions[ref.region].phrases[ref.phrase].words[ref.word] = selectionOptions[index]
        dropSelection()
        if !write(region: ref.region) {
            regions[ref.region].phrases[ref.phrase].words[ref.word] = old
            showNote("Не вышло: текст в поле уже другой")
        }
        render(flash: [Self.key(ref)])
    }

    private func deleteSelection() {
        lastTouch = now
        guard let ref = selection, displayedWord(at: ref) != nil else { return dropSelection() }
        let saved = regions[ref.region].phrases
        regions[ref.region].phrases[ref.phrase].words.remove(at: ref.word)
        if regions[ref.region].phrases[ref.phrase].words.isEmpty { regions[ref.region].phrases.remove(at: ref.phrase) }
        dropSelection()
        if !write(region: ref.region) {
            regions[ref.region].phrases = saved
            showNote("Не вышло: текст в поле уже другой")
        }
        render()
    }

    private func dropSelection() {
        selectionTimer?.invalidate()
        guard selection != nil else { return }
        selection = nil
        selectionOptions = []
        updateStripMode()
        render()
    }

    /// Крестик: надиктованное в этой записи стирается из поля и панели, 5 с его можно вернуть.
    /// Открытое предложение tinyasr закрывает, его слова тоже уходят в «Вернуть».
    private func clearAll() {
        lastTouch = now
        let hasDraft = !draft.open.isEmpty || !draft.tail.isEmpty
        let r = regions.indices.last.flatMap { regions[$0].detached ? nil : $0 }
        let hasText = r.map { !regions[$0].isEmpty } ?? false
        guard hasText || hasDraft else { return }
        if hasDraft, phase == .recording || phase == .tail {
            discarding = true
            engine.finish(restart: phase == .recording || !finishAfterTail ? language : nil) { [weak self] in
                self?.discarding = false
            }
        }
        undo = Undo(region: r, phrases: r.map { regions[$0].phrases } ?? [], discarded: [])
        if let r {
            let saved = regions[r].phrases
            regions[r].phrases = []
            if !write(region: r) {
                regions[r].phrases = saved
                undo = nil
                showNote("Не вышло: текст в поле уже другой")
            }
        }
        draft = ([], [])
        dropSelection()
        if undo != nil {
            undoTimer?.invalidate()
            undoTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
                self?.undo = nil
                self?.updateStripMode()
            }
        }
        updateStripMode()
        render()
    }

    private func undoClear() {
        lastTouch = now
        guard let saved = undo else { return }
        undo = nil
        undoTimer?.invalidate()
        var phrases = saved.phrases
        if !saved.discarded.isEmpty {
            phrases.append(VoicePhrase(words: saved.discarded, sessionStart: false, firstCanLower: false))
        }
        if !phrases.isEmpty {
            let r: Int
            if let i = saved.region, regions.indices.contains(i), !regions[i].detached {
                r = i
            } else {
                r = regionForAppending()
            }
            let current = regions[r].phrases
            regions[r].phrases = phrases + current
            if !write(region: r) {
                regions[r].phrases = current
                showNote("Не вышло: текст в поле уже другой")
            }
        }
        updateStripMode()
        render()
    }

    // MARK: - Вид

    private func showUI(_ visible: Bool) {
        messageTimer?.invalidate()
        if visible {
            strip.showLiveLayer()
            strip.isHidden = false
            bar?.isHidden = true
            panel.isHidden = false
            panel.alpha = 0
            host?.voiceShowKeys(false)
            UIView.animate(withDuration: 0.3) { self.panel.alpha = 1 }
        } else {
            strip.isHidden = true
            bar?.isHidden = false
            host?.voiceShowKeys(true)
            UIView.animate(withDuration: 0.25, animations: { self.panel.alpha = 0 }) { _ in
                if self.phase == .idle { self.panel.isHidden = true }
            }
        }
    }

    /// Сообщение на месте подсказок, когда голос не включился (нет доступа, нет сети...), на 4 с.
    private func showMessage(_ text: String) {
        log.info("voice: \(text, privacy: .public)")
        messageTimer?.invalidate()
        strip.showMessage(text)
        strip.isHidden = false
        bar?.isHidden = true
        messageTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
            guard let self, self.phase == .idle else { return }
            self.strip.isHidden = true
            self.bar?.isHidden = false
            self.strip.showLiveLayer()
        }
    }

    /// Короткая заметка во время записи: на месте строки записи на 2 с.
    private func showNote(_ text: String) {
        strip.showMessage(text)
        messageTimer?.invalidate()
        messageTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
            self?.updateStripMode()
        }
    }

    private func updateStripMode() {
        guard phase != .idle else { return }
        if selection != nil { return }  // варианты слова показывает wordTapped
        if undo != nil { return strip.showUndo() }
        if phase == .keys { return strip.showKeys() }
        strip.showLiveLayer()
    }

    private func render(flash: Set<Int> = []) {
        guard phase != .idle else { return }
        // слова: законченные по местам, потом открытое предложение
        var items: [VoiceTextView.Item] = []
        for (r, region) in regions.enumerated() {
            for (p, words) in region.displayWords.enumerated() {
                for (w, word) in words.enumerated() {
                    let ref = WordRef(region: r, phrase: p, word: w)
                    let style: VoiceTextView.Style = region.detached ? .fixed : (selection == ref ? .selected : .done)
                    items.append(VoiceTextView.Item(key: Self.key(ref), text: word, style: style))
                }
            }
        }
        let next = nextPhraseRef
        for (i, word) in (draft.open + draft.tail).enumerated() {
            let ref = WordRef(region: next.region, phrase: next.phrase, word: i)
            items.append(VoiceTextView.Item(key: Self.key(ref), text: word, style: i < draft.open.count ? .open : .tail))
        }
        panel.text.set(items, flash: flash)
        let waiting = downloading || engine.modelState == .loading
        panel.text.hint = waiting ? "Говори, текст появится после загрузки" : (phase == .paused ? "Пауза" : "Говори")
        // кнопки
        let paused = phase == .paused
        panel.pauseButton.set(title: paused ? "Дальше" : "Пауза", symbol: paused ? "play.fill" : "pause.fill")
        panel.middleIsLanguage = !paused
        panel.middleButton.set(title: paused ? "Клавиши" : language.displayName, symbol: paused ? "keyboard" : nil)
        let enabled = phase != .finishing
        for button in [panel.pauseButton, panel.middleButton, panel.doneButton] { button.isEnabled = enabled }
        renderStrip()
    }

    private func renderStrip() {
        let hasText = regions.last.map { !$0.detached && !$0.isEmpty } ?? false
        let canClear = hasText || !draft.open.isEmpty || !draft.tail.isEmpty
        if downloading {
            strip.showLive(stat: downloadText, dot: .loading, timer: nil, clearEnabled: nil)
            strip.setProgress(downloadProgress)
            return
        }
        strip.setProgress(nil)
        let stat: String
        var dot = VoiceStripView.Dot.recording
        switch phase {
        case .tail: stat = finishAfterTail ? "Дописываю…" : "Дослушиваю…"
        case .paused, .keys:
            stat = "Пауза, не слушаю"
            dot = .paused
        case .finishing: stat = "Дописываю…"
        default: stat = ptt ? "Говори, в конце отпусти палец" : "Слушаю"
        }
        let seconds = Int(recorded)
        strip.showLive(stat: stat, dot: dot, timer: String(format: "%d:%02d", seconds / 60, seconds % 60),
                       clearEnabled: phase == .finishing ? nil : canClear)
    }

    // MARK: - Кадры

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        lastFrame = now
        let link = CADisplayLink(target: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    fileprivate func tick() {
        let t = now
        let dt = min(0.1, max(0, t - lastFrame))
        lastFrame = t
        let live = phase == .recording || (phase == .tail && t < tailUntil)
        if live { recorded += dt }
        if phase == .tail {
            // «Готово» в середине слова: конец, когда 0,2 с тишины или прошла секунда; «Пауза» - всегда секунда
            let quiet = finishAfterTail && t - lastSpeech >= 0.2
            if t >= tailUntil || quiet { endTail() }
        }
        if phase == .recording, !ptt, !downloading, engine.modelState == .ready,
           t - max(lastSpeech, lastTouch) > Self.silenceLimit {
            log.info("voice: 15 с тишины, конец записи")
            finishNow()
        }
        if phase == .paused || phase == .keys, t - pausedAt > Self.pauseLimit {
            log.info("voice: долгая пауза, конец записи")
            finishNow()
        }
        // волна: шум ниже порога «слышен голос» - точки, голос - волны; в паузе и после «Готово» стоит
        panel.wave.update(level: speaking ? CGFloat(level) : 0, live: live, time: t,
                          still: UIAccessibility.isReduceMotionEnabled)
        panel.wave.alpha = phase == .paused || phase == .finishing ? 0.35 : 1
        if phase != .idle { renderStrip() }
    }
}

/// CADisplayLink держит цель крепко: посредник со слабой ссылкой.
private final class DisplayLinkProxy: NSObject {
    weak var target: VoiceController?
    init(_ target: VoiceController) { self.target = target }
    @objc func tick() { target?.tick() }
}

#if DEBUG
/// Отладка без микрофона (симулятор): если в App Group лежит Library/Caches/voice_test.wav (16 кГц, моно, 16 бит),
/// запись берёт звук из него в темпе живого звука, после конца файла - тишина.
final class VoiceFileSource {
    static func testFile() -> URL? {
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: UserWords.appGroup)?
            .appendingPathComponent("Library/Caches/voice_test.wav"),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    private let samples: [Float]
    private var position = 0
    private var timer: Timer?
    private let sink: ([Float]) -> Void

    init?(url: URL, sink: @escaping ([Float]) -> Void) {
        guard let data = try? Data(contentsOf: url), let samples = Self.parse(data) else { return nil }
        self.samples = samples
        self.sink = sink
    }

    func start() {
        let chunk = 1024  // 64 мс
        timer = Timer.scheduledTimer(withTimeInterval: Double(chunk) / 16_000, repeats: true) { [weak self] _ in
            guard let self else { return }
            let end = min(self.samples.count, self.position + chunk)
            var piece = self.position < end ? Array(self.samples[self.position..<end]) : []
            if piece.count < chunk { piece += [Float](repeating: 0, count: chunk - piece.count) }
            self.position = end
            self.sink(piece)
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// WAV PCM 16 бит, моно, 16 кГц.
    private static func parse(_ data: Data) -> [Float]? {
        let bytes = [UInt8](data)
        func u32(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 | Int(bytes[i + 2]) << 16 | Int(bytes[i + 3]) << 24 }
        func u16(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
        guard bytes.count > 12, String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF",
              String(bytes: bytes[8..<12], encoding: .ascii) == "WAVE" else { return nil }
        var i = 12
        var format: (channels: Int, rate: Int, bits: Int)?
        while i + 8 <= bytes.count {
            let id = String(bytes: bytes[i..<(i + 4)], encoding: .ascii) ?? ""
            let size = u32(i + 4)
            let body = i + 8
            if id == "fmt ", body + 16 <= bytes.count {
                format = (u16(body + 2), u32(body + 4), u16(body + 14))
            } else if id == "data", let format, format.channels == 1, format.rate == 16_000, format.bits == 16 {
                let end = min(bytes.count, body + size)
                var out: [Float] = []
                out.reserveCapacity((end - body) / 2)
                var j = body
                while j + 1 < end {
                    out.append(Float(Int16(bitPattern: UInt16(u16(j)))) / 32_768)
                    j += 2
                }
                return out
            }
            i = body + size + (size & 1)
        }
        return nil
    }
}
#endif
