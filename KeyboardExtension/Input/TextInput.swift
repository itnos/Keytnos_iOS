import UIKit

/// Одно место в строке подсказок.
struct Suggestion: Equatable {
    let text: String
    /// Набранное как есть, без исправления: показывается в кавычках.
    var quoted = false
    /// Слово уже стоит в тексте (слово свайпа): выделено, нажатие на него ничего не делает.
    var isCurrent = false
}

/// Слово, набранное нажатиями, для подсказок: текст как в поле и точки нажатий (0..1, как у свайпа).
/// nil вместо точки - буква стояла в поле раньше, контроллер подставит центр её клавиши.
struct TypedWordRequest {
    let id: Int
    let text: String
    let points: [CGPoint?]
}

/// Всё, что клавиатура делает с текстом поля: порядок действий, пробелы вокруг слов свайпа,
/// заглавные буквы, замена слова вариантом, стирание слова свайпа одним нажатием и подсказки
/// к слову, набранному нажатиями.
///
/// Порядок. Слово свайпа приходит с очереди движка через миллисекунды после отпускания пальца.
/// Нажатия, сделанные за это время, и следующие свайпы встают в очередь и применяются строго
/// после него, поэтому слова не переставляются при быстром наборе.
///
/// Режим курсора (палец держит пробел): сдвиги курсора тоже идут через очередь, курсор ведёт CursorMover.
/// Когда курсор переставили (в режиме курсора или тапом в текст) и слово сейчас не набирается, строка
/// подсказок показывает варианты к слову у курсора, выбор заменяет это слово целиком.
final class TextInput {
    private let proxy: UITextDocumentProxy

    var onShiftChange: ((ShiftState) -> Void)?
    /// Строка подсказок: три места (слева, в середине, справа); пустой массив - убрать подсказки.
    var onSuggestionsChange: (([Suggestion?]) -> Void)?
    /// Слово, набранное нажатиями, изменилось: нужны подсказки к нему (ответ - typedSuggestionsArrived).
    var onTypedWordChange: ((TypedWordRequest) -> Void)?
    /// Слово закончено (пробел, знак, ввод, следующее слово, выбор варианта, поле очищено после отправки):
    /// его учит личная база (PersonalDictionary). Стёртое сразу после свайпа не учится.
    var onWordCommitted: ((CommittedWord) -> Void)?
    /// «Стереть» сразу после конца слова вернуло это слово под курсор: выученное отменить.
    var onWordReverted: ((CommittedWord) -> Void)?

    private(set) var shift: ShiftState = .off {
        didSet { if shift != oldValue { onShiftChange?(shift) } }
    }
    /// Shift включён самой клавиатурой (начало предложения), а не человеком.
    private var shiftIsAuto = false
    private var lastShiftTap: TimeInterval = 0
    private var lastSpaceTap: TimeInterval = 0

    /// Последнее слово свайпа, которое ещё можно заменить вариантом или стереть целиком.
    private struct SwipedWord {
        var text: String          // как вставлено, с учётом заглавной
        let leadingSpace: Bool    // пробел перед словом поставили мы
        let capitalized: Bool
        let allCaps: Bool
        let autoCapitalized: Bool // заглавная из-за начала предложения (Shift включила клавиатура)
        let options: [String]     // варианты в порядке движка
    }
    private var swiped: SwipedWord?

    /// Слово перед курсором, которое набирается нажатиями: подсказки к нему просит контроллер.
    private struct TypedWord {
        var text: String
        var points: [CGPoint?]
        var autoCapitalized = false  // первая буква набрана с Shift, который включила клавиатура
        var id = 0
    }
    private var typed: TypedWord?
    private var nextTypedId = 1
    /// Последнее законченное слово: если «стереть» вернёт его под курсор, выученное отменяется.
    private var lastCommitted: CommittedWord?

    private enum Pending {
        case key(Key, String?, CGPoint?)
        /// Смайлик из панели смайликов.
        case emoji(String)
        case swipe(id: Int, options: [String]?)
        /// Сдвиг курсора в режиме курсора: ждёт слова свайпа, начатого раньше.
        case cursor(columns: Int, lines: Int)
        case cursorEnd
    }
    private var pending: [Pending] = []

    /// Режим курсора: палец держит пробел. Курсор ведёт CursorMover, он появляется при первом сдвиге.
    private var inCursorMode = false
    private var cursorMover: CursorMover?
    private var cursorLineWidth: CGFloat = 246

    /// Слово у курсора, когда курсор переставили (режим курсора, тап в текст): подсказки к нему, выбор заменяет его целиком.
    private struct CursorWord {
        var before: String  // буквы слова до курсора
        var after: String   // буквы слова после курсора
        let id: Int
        var text: String { before + after }
    }
    private var cursorWord: CursorWord?
    private var cursorWordUpdate: DispatchWorkItem?
    /// Подсказки к слову у курсора просятся, когда курсор постоял столько (во время движения строка не мелькает).
    private static let cursorWordDelay: TimeInterval = 0.15
    /// Поле сообщает о сдвигах курсора с опозданием: слово у курсора по тексту поля берётся, когда оно затихло.
    private static let cursorWordFieldDelay: TimeInterval = 0.3

    init(proxy: UITextDocumentProxy) {
        self.proxy = proxy
    }

    // MARK: - Входящие действия

    /// point - где было нажатие (0..1, как точки свайпа): по нему движок исправляет опечатки.
    func handleTap(_ key: Key, text: String?, point: CGPoint? = nil) {
        if key.action == .shift {  // Shift меняет только состояние, ждать слов свайпа ему незачем
            toggleShift()
            return
        }
        if pending.isEmpty {
            apply(key, text: text, point: point)
        } else {
            pending.append(.key(key, text, point))
        }
    }

    /// Смайлик из панели: встаёт в очередь, как нажатие (после слов свайпа, которые ещё распознаются).
    func insertEmoji(_ emoji: String) {
        if pending.isEmpty {
            applyEmoji(emoji)
        } else {
            pending.append(.emoji(emoji))
        }
    }

    /// Жест отправлен в движок: место для его слова в очереди.
    func swipeSubmitted(id: Int) {
        pending.append(.swipe(id: id, options: nil))
    }

    /// Пришли варианты для жеста id (пустой список - ничего не распознано).
    /// Возвращает true, если слово этого жеста вставлено прямо сейчас.
    @discardableResult
    func swipeRecognized(id: Int, options: [String]) -> Bool {
        guard let index = pending.firstIndex(where: {
            if case .swipe(let swipeId, _) = $0 { return swipeId == id }
            return false
        }) else { return false }
        pending[index] = .swipe(id: id, options: options)
        return drain(until: id)
    }

    /// Варианты для подсказок из кандидатов движка: сначала все написания лучшего слова («все», «всё»),
    /// потом остальные кандидаты, без повторов.
    static func options(from candidates: [SwipeCandidate]) -> [String] {
        var out: [String] = []
        for (i, candidate) in candidates.enumerated() {
            for surface in (i == 0 ? candidate.surfaces : [candidate.word]) where !out.contains(surface) {
                out.append(surface)
            }
        }
        return out
    }

    /// Пришли варианты к набранному слову id (лучший первым, в написании словаря; регистр подгоняется здесь).
    /// Строка: если лучший вариант не совпал с набранным - слева набранное в кавычках, в середине лучший,
    /// справа следующий; если совпал - он в середине, по бокам следующие.
    func typedSuggestionsArrived(id: Int, options: [String]) {
        if let word = cursorWord, word.id == id {
            showCursorSuggestions(for: word, options: options)
            return
        }
        guard let word = typed, word.id == id, context.hasSuffix(word.text) else { return }
        let list = casedOptions(options, like: word.text)
        guard let best = list.first else {
            onSuggestionsChange?([])
            return
        }
        let rest = list.dropFirst().filter { $0 != word.text }.map { Suggestion(text: $0) }
        if best == word.text {
            onSuggestionsChange?([rest.first, Suggestion(text: best), rest.dropFirst().first])
        } else {
            onSuggestionsChange?([Suggestion(text: word.text, quoted: true), Suggestion(text: best), rest.first])
        }
    }

    /// Человек выбрал вариант в строке подсказок.
    func choose(_ option: String) {
        if let word = cursorWord {
            // пока палец ведёт курсор, вариант не выбирается: слово под курсором ещё меняется
            if !inCursorMode, pending.isEmpty { replaceCursorWord(word, with: option) }
            return
        }
        if let word = typed, pending.isEmpty, context.hasSuffix(word.text) {
            // слово, набранное нажатиями: заменить выбранным и поставить пробел, как системная клавиатура
            if option != word.text {
                deleteCharacters(word.text.count)
                proxy.insertText(option)
            }
            // после email и в полях почты и адресов пробел не нужен
            if !Self.keepsCase(option), proxy.keyboardType != .emailAddress, proxy.keyboardType != .URL {
                proxy.insertText(" ")
            }
            // выбрал своё написание в кавычках - это слово человека, оно сразу идёт в подсказки
            commit(option, autoCapitalized: word.autoCapitalized, confirmed: option == word.text)
            clearTyped()
            updateAutoShift()
            return
        }
        guard pending.isEmpty, var word = swiped, context.hasSuffix(word.text) else {
            clearSwipe()
            return
        }
        deleteCharacters(word.text.count)
        let text = cased(option, capitalized: word.capitalized, allCaps: word.allCaps)
        proxy.insertText(text)
        word.text = text
        swiped = word
        publishSuggestions()
    }

    /// Текст поля изменился не нами (курсор переставили, приложение поменяло текст).
    func contextDidChange() {
        // режим курсора: курсор, который ждал у края известного текста, идёт дальше, когда поле дало текст
        if let mover = cursorMover, mover.fieldDidChange() {
            scheduleCursorWordUpdate(after: Self.cursorWordDelay)
        }
        let ctx = context
        if let word = swiped, !ctx.hasSuffix(word.text) {
            clearSwipe()  // слово свайпа осталось в тексте: учится
        }
        if let word = typed, !ctx.hasSuffix(word.text) {
            // поле очистилось - сообщение отправлено, последнее слово закончено; курсор ушёл - слово не дописано
            if ctx.isEmpty, (proxy.documentContextAfterInput ?? "").isEmpty {
                commit(word.text, autoCapitalized: word.autoCapitalized)
            }
            clearTyped()
        }
        updateAutoShift()
        // курсор переставили (тапом в текст или после режима курсора), а слово сейчас не набирается:
        // подсказки к слову у курсора, как у системной клавиатуры
        if typed == nil, swiped == nil, !inCursorMode, cursorMover == nil, pending.isEmpty {
            scheduleCursorWordUpdate(after: Self.cursorWordFieldDelay)
        }
    }

    // MARK: - Режим курсора

    /// Палец держит пробел: клавиатура стала тачпадом. lineWidth - ширина поля для ходьбы по строкам.
    func beginCursorMode(lineWidth: CGFloat) {
        inCursorMode = true
        cursorLineWidth = lineWidth
    }

    /// Палец в режиме курсора сдвинулся: columns знаков вбок (плюс - вправо), lines строк (плюс - вниз).
    func moveCursor(columns: Int, lines: Int) {
        guard columns != 0 || lines != 0 else { return }
        if pending.isEmpty {
            applyCursorMove(columns: columns, lines: lines)
        } else if case .cursor(let queuedColumns, let queuedLines)? = pending.last {
            pending[pending.count - 1] = .cursor(columns: queuedColumns + columns, lines: queuedLines + lines)
        } else {
            pending.append(.cursor(columns: columns, lines: lines))
        }
    }

    /// Палец поднят: режим курсора кончился, курсор остаётся, где стоит.
    func endCursorMode() {
        inCursorMode = false
        if pending.isEmpty {
            finishCursorMode()
        } else {
            pending.append(.cursorEnd)
        }
    }

    private func applyCursorMove(columns: Int, lines: Int) {
        if cursorMover == nil {
            // первый сдвиг: слово свайпа остаётся в тексте и учится, недописанное нажатиями - нет
            clearSwipe()
            clearTyped()
            clearCursorWord()
            cursorMover = CursorMover(proxy: proxy, lineWidth: cursorLineWidth)
        }
        guard cursorMover?.move(columns: columns, lines: lines) == true else { return }
        scheduleCursorWordUpdate(after: Self.cursorWordDelay)
    }

    private func finishCursorMode() {
        guard let mover = cursorMover else { return }
        cursorWordUpdate?.cancel()
        updateCursorWord()  // где курсор, точно знает снимок: поле может ещё не догнать
        cursorMover = nil
        updateAutoShift(before: mover.textBeforeCursor)
    }

    private func scheduleCursorWordUpdate(after delay: TimeInterval) {
        cursorWordUpdate?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.updateCursorWord() }
        cursorWordUpdate = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Слово у курсора: в режиме курсора - по снимку, после него - по тексту поля. Новое слово - запрос
    /// подсказок (ответ приходит в typedSuggestionsArrived), курсор не у слова - строка пустеет.
    private func updateCursorWord() {
        cursorWordUpdate = nil
        let around = cursorMover?.wordAroundCursor ?? fieldWordAroundCursor()
        let text = around.before + around.after
        guard !text.isEmpty else {
            clearCursorWord()
            return
        }
        if var word = cursorWord, word.text == text {
            // курсор сдвинулся внутри того же слова: подсказки те же, меняется только место курсора в нём
            word.before = around.before
            word.after = around.after
            cursorWord = word
            return
        }
        let word = CursorWord(before: around.before, after: around.after, id: nextTypedId)
        nextTypedId += 1
        cursorWord = word
        onTypedWordChange?(TypedWordRequest(id: word.id, text: text, points: [CGPoint?](repeating: nil, count: text.count)))
    }

    /// Буквы слова у курсора по тексту поля. Выделенное поле не отдаёт ни до, ни после курсора: если выделено
    /// одно слово целиком (так iOS выделяет слово с опечаткой по тапу), оно и есть слово у курсора; часть слова,
    /// несколько слов или знаки - слова у курсора нет.
    private func fieldWordAroundCursor() -> (before: String, after: String) {
        let before = Self.trailingWord(context)
        let after = Self.leadingWord(proxy.documentContextAfterInput ?? "")
        guard let selected = proxy.selectedText, !selected.isEmpty else { return (before, after) }
        guard selected.allSatisfy(\.isLetter), before.isEmpty, after.isEmpty else { return ("", "") }
        return (selected, "")
    }

    private func clearCursorWord() {
        cursorWordUpdate?.cancel()
        cursorWordUpdate = nil
        guard cursorWord != nil else { return }
        cursorWord = nil
        onSuggestionsChange?([])
    }

    /// Строка для слова у курсора: само слово выделено (оно уже в тексте), по бокам варианты замены.
    /// Если лучший вариант другой (похоже на опечатку), слово слева в кавычках, вариант в середине.
    private func showCursorSuggestions(for word: CursorWord, options: [String]) {
        let list = casedOptions(options, like: word.text)
        guard let best = list.first else {
            onSuggestionsChange?([])
            return
        }
        let rest = list.dropFirst().filter { $0 != word.text }.map { Suggestion(text: $0) }
        if best == word.text {
            onSuggestionsChange?([rest.first, Suggestion(text: word.text, isCurrent: true), rest.dropFirst().first])
        } else {
            onSuggestionsChange?([Suggestion(text: word.text, quoted: true, isCurrent: true), Suggestion(text: best), rest.first])
        }
    }

    /// Выбран вариант к слову у курсора: слово заменяется целиком, курсор встаёт за ним.
    private func replaceCursorWord(_ word: CursorWord, with option: String) {
        clearCursorWord()
        // в поле у курсора должно стоять то же слово, что в строке подсказок
        let around = fieldWordAroundCursor()
        guard option != word.text, around.before == word.before, around.after == word.after else { return }
        // выделенное слово заменяет сама вставка: «стереть» при выделенном слове убрало в симуляторе
        // и пробел рядом (05.12)
        let hasSelection = !(proxy.selectedText ?? "").isEmpty
        let textBeforeWord = hasSelection ? context : String(context.dropLast(word.before.count))
        if !hasSelection {
            if !word.after.isEmpty { proxy.adjustTextPosition(byCharacterOffset: word.after.utf16.count) }
            deleteCharacters(word.text.count)
        }
        proxy.insertText(option)
        commit(option, autoCapitalized: isAutoCapitalized(option, in: textBeforeWord + option))
    }

    // MARK: - Применение

    @discardableResult
    private func drain(until id: Int) -> Bool {
        var applied = false
        while let first = pending.first {
            switch first {
            case .key(let key, let text, let point):
                pending.removeFirst()
                apply(key, text: text, point: point)
            case .emoji(let emoji):
                pending.removeFirst()
                applyEmoji(emoji)
            case .swipe(let swipeId, let options):
                guard let options else { return applied }  // ждём слово этого жеста
                pending.removeFirst()
                insertSwipe(options)
                if swipeId == id { applied = true }
            case .cursor(let columns, let lines):
                pending.removeFirst()
                applyCursorMove(columns: columns, lines: lines)
            case .cursorEnd:
                pending.removeFirst()
                finishCursorMode()
            }
        }
        return applied
    }

    private func apply(_ key: Key, text: String?, point: CGPoint?) {
        clearCursorWord()  // клавиша: подсказки к слову у курсора больше не нужны
        switch key.action {
        case .letter, .symbol:
            guard var text else { return }
            if case .letter = key.action, shift != .off { text = text.uppercased() }
            // знак препинания заканчивает слово, набранное нажатиями; дефис, апостроф и цифра - нет:
            // слово может продолжаться («кто-то»), такое в личную базу не идёт
            if text.first.map(Self.endsWord) == true { commitTyped() }
            // буква или цифра сразу после слова свайпа - это новое слово: ставим пробел
            if let word = swiped, context.hasSuffix(word.text), text.first.map(Self.isWordCharacter) == true {
                text = " " + text
            }
            proxy.insertText(text)
            clearSwipe()
            if shift == .on { shift = .off; shiftIsAuto = false }
            if text.last?.isLetter == true {
                typedLetterAdded(point: point)
            } else {
                clearTyped()  // цифра или знак закончили слово
            }
        case .space:
            commitTyped()
            let now = ProcessInfo.processInfo.systemUptime
            let ctx = context
            // двойной пробел после слова - точка и пробел, как в системной клавиатуре
            if now - lastSpaceTap < 0.45, ctx.hasSuffix(" "), let beforeSpace = ctx.dropLast().last,
               Self.isWordCharacter(beforeSpace) {
                proxy.deleteBackward()
                proxy.insertText(". ")
                lastSpaceTap = 0
            } else {
                proxy.insertText(" ")
                lastSpaceTap = now
            }
            clearSwipe()
            clearTyped()
        case .returnKey:
            commitTyped()
            proxy.insertText("\n")
            clearSwipe()
            clearTyped()
        case .backspace:
            if let word = swiped, context.hasSuffix(word.text) {
                // первое «стереть» после свайпа убирает слово целиком вместе с нашим пробелом; такое не учится
                var count = word.text.count
                if word.leadingSpace, context.dropLast(count).hasSuffix(" ") { count += 1 }
                deleteCharacters(count)
                clearSwipe(learn: false)
            } else {
                proxy.deleteBackward()
            }
            revertIfUnfinished()
            typedLetterRemoved()
        case .shift, .globe, .page:
            break
        }
        updateAutoShift()
    }

    /// Смайлик заканчивает слово, набранное нажатиями (оно учится, как перед знаком). Сразу после слова свайпа
    /// смайлик идёт через пробел, как следующее слово свайпа: пробелы между словами свайпа ставит клавиатура.
    private func applyEmoji(_ emoji: String) {
        clearCursorWord()
        commitTyped()
        var text = emoji
        if let word = swiped, context.hasSuffix(word.text) { text = " " + text }
        proxy.insertText(text)
        clearSwipe()
        clearTyped()
        updateAutoShift()
    }

    private func insertSwipe(_ options: [String]) {
        guard let best = options.first else { return }
        clearCursorWord()
        commitTyped()  // слово, набранное нажатиями прямо перед свайпом, закончено
        typed = nil    // слово свайпа начинает новое слово; строку займут его подсказки
        if let previous = swiped {  // свайп за свайпом: прежнее слово осталось в тексте
            swiped = nil
            commit(previous.text, autoCapitalized: previous.autoCapitalized)
        }
        let before = context
        let needsSpace = Self.needsSpace(after: before)
        let allCaps = shift == .locked
        let capitalized = shift == .on
        let text = cased(best, capitalized: capitalized, allCaps: allCaps)
        proxy.insertText((needsSpace ? " " : "") + text)
        swiped = SwipedWord(text: text, leadingSpace: needsSpace, capitalized: capitalized, allCaps: allCaps,
                            autoCapitalized: capitalized && shiftIsAuto, options: options)
        if shift == .on { shift = .off; shiftIsAuto = false }
        updateAutoShift()
        publishSuggestions()
    }

    /// Слово свайпа больше не заменить вариантом. learn - оно осталось в тексте (не стёрто сразу) и учится.
    private func clearSwipe(learn: Bool = true) {
        guard let word = swiped else { return }
        swiped = nil
        if learn { commit(word.text, autoCapitalized: word.autoCapitalized) }
        onSuggestionsChange?([])
    }

    // MARK: - Личная база

    private func commit(_ text: String, autoCapitalized: Bool, confirmed: Bool = false) {
        let word = CommittedWord(text: text, explicitCase: !autoCapitalized, confirmed: confirmed)
        lastCommitted = word
        onWordCommitted?(word)
    }

    /// Слово, набранное нажатиями, закончено (вызывать до вставки пробела или знака).
    private func commitTyped() {
        guard let word = typed, context.hasSuffix(word.text) else { return }
        commit(word.text, autoCapitalized: word.autoCapitalized)
    }

    /// После «стереть»: если под курсор вернулось последнее законченное слово, оно снова не дописано.
    private func revertIfUnfinished() {
        guard let word = lastCommitted, Self.trailingWord(context) == word.text else { return }
        lastCommitted = nil
        onWordReverted?(word)
    }

    /// Заглавная первая буква слова в конце text объяснима началом предложения (её поставил бы
    /// автоматический Shift): тогда в личную базу слово идёт строчными.
    private func isAutoCapitalized(_ word: String, in text: String) -> Bool {
        guard word.first?.isUppercase == true, text.hasSuffix(word) else { return false }
        return shouldCapitalize(before: String(text.dropLast(word.count)))
    }

    /// Строка после свайпа: слово в середине, по бокам варианты в его регистре (с заглавной в начале
    /// предложения, все заглавные при Caps Lock), без повторов и без самого слова.
    private func publishSuggestions() {
        guard let word = swiped else {
            onSuggestionsChange?([])
            return
        }
        var alternatives: [Suggestion] = []
        var seen: Set<String> = [word.text]
        for option in word.options {
            let text = cased(option, capitalized: word.capitalized, allCaps: word.allCaps)
            if seen.insert(text).inserted { alternatives.append(Suggestion(text: text)) }
        }
        onSuggestionsChange?([alternatives.first, Suggestion(text: word.text, isCurrent: true), alternatives.dropFirst().first])
    }

    // MARK: - Слово, набранное нажатиями

    /// После буквы: слово перед курсором выросло на неё или началось новое - нужны подсказки.
    private func typedLetterAdded(point: CGPoint?) {
        let word = Self.trailingWord(context)
        guard !word.isEmpty else {
            clearTyped()
            return
        }
        if var current = typed, word.count == current.text.count + 1, word.hasPrefix(current.text) {
            current.text = word
            current.points.append(point)
            typed = current
        } else {
            typed = TypedWord(text: word, points: [CGPoint?](repeating: nil, count: word.count - 1) + [point],
                              autoCapitalized: isAutoCapitalized(word, in: context))
        }
        requestTypedSuggestions()
    }

    /// После «стереть»: слово перед курсором укоротилось или курсор вернулся к концу прежнего слова.
    private func typedLetterRemoved() {
        let word = Self.trailingWord(context)
        guard !word.isEmpty else {
            clearTyped()
            return
        }
        if var current = typed, current.text.count == word.count + 1, current.text.hasPrefix(word) {
            current.text = word
            current.points.removeLast()
            typed = current
        } else if typed?.text != word {
            typed = TypedWord(text: word, points: [CGPoint?](repeating: nil, count: word.count),
                              autoCapitalized: isAutoCapitalized(word, in: context))
        }
        requestTypedSuggestions()
    }

    private func requestTypedSuggestions() {
        guard var word = typed else { return }
        word.id = nextTypedId
        nextTypedId += 1
        typed = word
        onTypedWordChange?(TypedWordRequest(id: word.id, text: word.text, points: word.points))
    }

    private func clearTyped() {
        guard typed != nil else { return }
        typed = nil
        onSuggestionsChange?([])
    }

    // MARK: - Shift

    private func toggleShift() {
        let now = ProcessInfo.processInfo.systemUptime
        defer { lastShiftTap = now }
        if now - lastShiftTap < 0.3, shift == .on {
            shift = .locked
        } else if shift == .off {
            shift = .on
        } else {
            shift = .off
        }
        shiftIsAuto = false
    }

    /// before - текст перед курсором, если поле его ещё не показывает (после режима курсора).
    private func updateAutoShift(before: String? = nil) {
        guard shift != .locked else { return }
        let should = before.map { shouldCapitalize(before: $0) } ?? shouldCapitalize()
        if should, shift == .off {
            shift = .on
            shiftIsAuto = true
        } else if !should, shift == .on, shiftIsAuto {
            shift = .off
            shiftIsAuto = false
        }
    }

    private func shouldCapitalize() -> Bool {
        shouldCapitalize(before: context)
    }

    /// Нужна ли заглавная у слова, перед которым стоит before (правило поля: предложения, слова, всё, ничего).
    private func shouldCapitalize(before: String) -> Bool {
        switch proxy.autocapitalizationType ?? .sentences {
        case .none:
            return false
        case .allCharacters:
            return true
        case .words:
            return before.last.map { $0.isWhitespace } ?? true
        case .sentences:
            guard let last = before.last else { return true }
            if last.isNewline { return true }
            guard last == " " else { return false }
            let trimmed = before.trimmingCharacters(in: .whitespaces)
            guard let end = trimmed.last else { return true }
            return ".!?…".contains(end) || end.isNewline
        @unknown default:
            return false
        }
    }

    // MARK: - Помощники

    private var context: String { proxy.documentContextBeforeInput ?? "" }

    private func deleteCharacters(_ count: Int) {
        for _ in 0..<count { proxy.deleteBackward() }
    }

    /// Варианты в регистре слова text (с заглавной, все заглавные), без повторов. email и подобное
    /// из «Моих слов» - как записано, регистр набранного не переносится.
    private func casedOptions(_ options: [String], like text: String) -> [String] {
        let allCaps = text.count > 1 && text == text.uppercased() && text != text.lowercased()
        let capitalized = !allCaps && (text.first?.isUppercase ?? false)
        var list: [String] = []
        for option in options {
            let variant = cased(option, capitalized: capitalized, allCaps: allCaps)
            if !list.contains(variant) { list.append(variant) }
        }
        return list
    }

    /// Слово в регистре: все заглавные или первая заглавная. email и подобное - как записано.
    private func cased(_ word: String, capitalized: Bool, allCaps: Bool) -> String {
        if Self.keepsCase(word) { return word }
        if allCaps { return word.uppercased() }
        if capitalized, let first = word.first { return first.uppercased() + word.dropFirst() }
        return word
    }

    /// Нужен ли пробел перед словом свайпа: не нужен в начале поля, после пробела и открывающих скобок, кавычек, дефиса.
    static func needsSpace(after text: String) -> Bool {
        guard let last = text.last else { return false }
        if last.isWhitespace { return false }
        return !"([{«„“\"'/-".contains(last)
    }

    static func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber }

    /// Запись вроде email («Мои слова»): ставится как записана, без смены регистра и без пробела после.
    static func keepsCase(_ option: String) -> Bool { option.contains("@") }

    /// Знак, после которого слово закончено: точка, запятая, скобка, кавычка и т. п.
    /// Дефис, апостроф, цифры, @ и подчёркивание слово не заканчивают.
    static func endsWord(_ c: Character) -> Bool { ".,!?;:…)]}»“”\"/".contains(c) }

    /// Буквы прямо перед курсором - слово, которое сейчас набирается.
    static func trailingWord(_ text: String) -> String {
        String(text.reversed().prefix { $0.isLetter }.reversed())
    }

    /// Буквы прямо после курсора - продолжение слова, в котором стоит курсор.
    static func leadingWord(_ text: String) -> String {
        String(text.prefix { $0.isLetter })
    }
}
