import Foundation

/// Личная база слов: слова, которые человек набирает сам,
/// со счётчиком употреблений. Клавиатура учит базу и поднимает эти слова в подсказках и свайпе,
/// приложение показывает список и даёт добавлять и удалять слова. Файл общий для обеих целей.
///
/// В базу попадают только правильные слова: сами учатся слова из общего словаря
/// клавиатуры, в его написании; новое слово (имя, сленг) - только когда человек сам его добавил: в строке
/// подсказок («+ … в мои слова») или в приложении. Опечатка после пробела в базу не попадает.
///
/// Два списка: «Мои слова» - добавленные человеком (`UserWord.isOwn`): фамилии,
/// названия, email; они подставляются первыми и не забываются сами. «Выученные» - всё, что клавиатура собрала
/// сама: личная словарная база, поднимает частые слова человека.
///
/// Где лежит. Общая папка клавиатуры и приложения (App Group `group.net.sit30.keytnos`). Писать туда
/// клавиатура может только с полным доступом: без него iOS даёт ей общую папку лишь читать. Тогда
/// выученное копится в собственной папке клавиатуры (отложенные правки) и переезжает в общую базу,
/// как только доступ включат.
///
/// Кто что пишет. У каждого файла один писатель, поэтому блокировки не нужны:
/// - `ru.words`, `en.words` - база; пишет только клавиатура;
/// - `ru.edits`, `en.edits` - правки человека в приложении (добавить, удалить, очистить); пишет только
///   приложение, клавиатура вносит их в базу при следующем открытии и отмечает в базе, до какого времени внесла;
///   загрузку из файла и правки клавиатура вносит по порядку времени (UserWordList.applyPending);
/// - `settings` - выключатели «Учиться на моих словах», «Нецензурные слова», «Ряд цифр над буквами», звук
///   и виброотклик клавиш (UserWordsSettings); пишет только приложение и после записи шлёт сигнал Darwin (UserWordsFiles.settingsChanged);
/// - `ru.import`, `en.import`, `emoji.import` - загрузка из файла («Перенос и очистка данных»,
///   Shared/UserDataBackup.swift); пишет только приложение, клавиатура вносит её при следующем открытии и отмечает,
///   до какого времени внесла (у слов - строка import в базе, у смайликов - в копии `emoji`); очистка истории
///   смайликов - такая же загрузка с пометкой «заменить»;
/// - `emoji` - копия истории смайликов для выгрузки в файл; пишет только клавиатура (нужен полный доступ).
/// Файлы пишутся целиком через переименование: читатель не видит половину файла.
enum UserWords {
    static let appGroup = "group.net.sit30.keytnos"
    static let languages = ["ru", "en"]

    /// Счётчик слова уменьшается вдвое за это время без употребления: база идёт за привычками человека.
    static let halfLife: TimeInterval = 30 * 24 * 3600
    /// Выученных слов в базе одного языка; лишние - самые редкие (свои слова не вытесняются).
    static let capacity = 10_000
    /// Счётчик ниже этого - слово забыто (одно употребление - примерно через четыре месяца).
    static let forgetBelow = 0.05

    /// Частота 0..255 в шкале словаря AOSP по счётчику: 100 + 40·log2(1 + счётчик).
    /// Один раз - 140 (выше книжных «приводит» 139 и «привело» 138), три раза - 180, пятнадцать - 255.
    /// Свои слова (добавленные человеком) - всегда 255: они первые и в свайпе.
    static func frequency(count: Double, own: Bool) -> Int {
        if own { return 255 }
        return min(255, Int((100 + 40 * log2(1 + max(count, 0))).rounded()))
    }

    /// Запись для «Моих слов» (добавляет человек): слово, фраза, название, email. От 2 до 64 знаков, хотя бы
    /// одна буква; кроме букв и цифр можно @ . _ - + ' ’ & и пробел между частями фразы («добрый вечер»:
    /// не в начале, не в конце, не два подряд). Буквы - только русские или только латинские
    /// (UserWords.language), иначе запись не на чем набрать.
    static func isEntry(_ text: String) -> Bool {
        guard (2...64).contains(text.count), text.contains(where: \.isLetter), language(of: text) != nil,
              text.first != " ", text.last != " ", !text.contains("  ") else { return false }
        return text.allSatisfy { $0.isLetter || $0.isNumber || $0 == " " || "@._-+'’&".contains($0) }
    }

    /// Запись, как её ввёл человек, в виде для базы: края обрезаны, любая серия пробельных знаков - один пробел.
    static func normalizedEntry(_ raw: String) -> String {
        raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Слово для базы: буквы, внутри слова дефис или апостроф («кто-то», «don't»), от 2 до 48 знаков.
    static func isWord(_ text: String) -> Bool {
        guard (2...48).contains(text.count), text.first?.isLetter == true, text.last?.isLetter == true else { return false }
        return text.allSatisfy { $0.isLetter || $0 == "-" || $0 == "'" || $0 == "’" }
    }

    /// Первая буква строчная: заглавная была только из-за начала предложения («Привет» → «привет»).
    /// Слово целиком заглавными («ООО») не трогается.
    static func lowercasedFirst(_ text: String) -> String {
        guard let first = text.first, text.dropFirst().contains(where: { $0.isLowercase }) || text.count == 1 else { return text }
        return first.lowercased() + text.dropFirst()
    }

    /// Язык слова по буквам: «ru» - все буквы русские, «en» - все латинские (с надстрочными знаками: café),
    /// nil - смесь или другие буквы (такое слово на раскладках клавиатуры не набрать).
    static func language(of text: String) -> String? {
        let letters = text.lowercased().filter(\.isLetter)
        guard !letters.isEmpty else { return nil }
        if letters.allSatisfy({ russianLetters.contains($0) }) { return "ru" }
        let latin = letters.allSatisfy { c in
            String(c).folding(options: .diacriticInsensitive, locale: nil).allSatisfy { ("a"..."z").contains($0) }
        }
        return latin ? "en" : nil
    }

    private static let russianLetters = Set("абвгдеёжзийклмнопрстуфхцчшщъыьэюя")

    /// Сейчас, в целых секундах: в файлах время хранится целым, и сравнения совпадают после чтения.
    static var now: TimeInterval { Date().timeIntervalSinceReferenceDate.rounded(.down) }
}

/// Слово базы.
struct UserWord: Equatable {
    /// Написание: строчными, если заглавная была только из-за начала предложения.
    var surface: String
    /// Употреблений на момент time, с затуханием (UserWords.halfLife).
    var count: Double
    /// Последнее употребление или правка, секунды от 1 января 2001 (Date.timeIntervalSinceReferenceDate).
    var time: TimeInterval
    /// Добавлено человеком в приложении.
    var manual = false
    /// Новое слово (его нет в общем словаре), которое человек добавил из строки подсказок клавиатуры.
    var confirmed = false
    /// Только в отложенных правках клавиатуры: человек велел забыть слово в это время;
    /// всё, что было в базе раньше, отбрасывается.
    var forgotten: TimeInterval = 0

    func count(at now: TimeInterval) -> Double {
        guard now > time else { return count }
        return count * pow(0.5, (now - time) / UserWords.halfLife)
    }

    /// Своё слово - из «Моих слов» (добавлено в приложении или в клавиатуре): подставляется первым, не забывается само.
    var isOwn: Bool { manual || confirmed }

    func frequency(at now: TimeInterval) -> Int {
        UserWords.frequency(count: count(at: now), own: isOwn)
    }
}

/// Правка человека в приложении.
struct UserWordEdit: Equatable {
    enum Kind: String {
        case add, remove, clear
    }
    let kind: Kind
    /// Слово как написано (у clear - пусто).
    let word: String
    let time: TimeInterval
    /// Только у add после правки своего слова: счёт прежнего написания, он переходит к новому.
    var count: Double? = nil
}

/// База одного языка: слова по ключу (слово строчными).
struct UserWordList: Equatable {
    var words: [String: UserWord] = [:]
    /// Правки приложения до этого времени уже внесены в базу.
    var appliedEdits: TimeInterval = 0
    /// Когда клавиатура записала базу (0 - ещё ни разу).
    var saved: TimeInterval = 0
    /// В базе: загрузки из файла до этого времени уже внесены. В файле загрузки (`*.import`) - время самой загрузки.
    var appliedImport: TimeInterval = 0

    init() {}

    /// Человек закончил слово: счётчик +1. surface - написание для базы (словарное или подтверждённое человеком).
    mutating func learn(key: String, surface: String, confirmed: Bool, at now: TimeInterval) {
        var word = words[key] ?? UserWord(surface: surface, count: 0, time: now)
        word.count = word.count(at: now) + 1
        word.time = max(word.time, now)
        word.surface = surface
        word.confirmed = word.confirmed || confirmed
        words[key] = word
    }

    /// Слить слова из загрузки («Перенос данных»). В отличие от merge счётчики не складываются, берётся больший:
    /// повторная загрузка того же файла ничего не удваивает. Свои слова остаются своими.
    mutating func mergeImported(_ other: UserWordList) {
        for (key, w) in other.words where w.count > 0 || w.isOwn {
            var fresh = w
            fresh.forgotten = 0
            guard var b = words[key] else {
                words[key] = fresh
                continue
            }
            let t = max(b.time, w.time)
            b.count = max(b.count(at: t), w.count(at: t))
            if w.time > b.time { b.surface = w.surface }
            b.time = t
            b.manual = b.manual || w.manual
            b.confirmed = b.confirmed || w.confirmed
            b.forgotten = 0
            words[key] = b
        }
    }

    /// Внести загрузку из файла (если её ещё не вносили) и правки приложения по порядку времени: правки, сделанные
    /// до загрузки, вносятся раньше неё, остальные - после. Так «очистил, потом загрузил» оставляет загруженное,
    /// а «загрузил, потом удалил» удаляет. Внесённая загрузка отмечается в appliedImport.
    mutating func applyPending(import imported: UserWordList?, edits: [UserWordEdit], addsWords: Bool = true) {
        guard let imported, imported.appliedImport > appliedImport else {
            apply(edits, addsWords: addsWords)
            return
        }
        apply(edits.filter { $0.time < imported.appliedImport }, addsWords: addsWords)
        mergeImported(imported)
        appliedImport = imported.appliedImport
        apply(edits.filter { $0.time >= imported.appliedImport }, addsWords: addsWords)
    }

    /// Забыть слово. В отложенных правках остаётся отметка: при слиянии с базой слово уйдёт и оттуда.
    mutating func forget(key: String, at now: TimeInterval, keepMark: Bool) {
        words[key] = keepMark ? UserWord(surface: key, count: 0, time: now, forgotten: now) : nil
    }

    /// Правки приложения новее appliedEdits. addsWords - добавлять ли слова: в отложенные правки клавиатуры
    /// не добавляются (слово добавится в базу), удаления и очистка применяются к обоим.
    mutating func apply(_ edits: [UserWordEdit], addsWords: Bool) {
        // по времени, при равном - в порядке файла (добавил и сразу удалил в ту же секунду)
        let ordered = edits.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element)
        for edit in ordered where edit.time > appliedEdits {
            let key = edit.word.lowercased()
            switch edit.kind {
            case .add:
                guard addsWords, !key.isEmpty else { continue }
                var word = words[key] ?? UserWord(surface: edit.word, count: 0, time: edit.time)
                if word.forgotten > 0, word.count == 0 { word = UserWord(surface: edit.word, count: 0, time: edit.time) }
                word.surface = edit.word
                word.manual = true
                word.confirmed = true
                if edit.time > word.time {
                    word.count = word.count(at: edit.time)
                    word.time = edit.time
                }
                if let carried = edit.count, carried > word.count(at: edit.time) {
                    word.count = carried
                    word.time = max(word.time, edit.time)
                }
                words[key] = word
            case .remove:
                if let word = words[key], word.time <= edit.time { words[key] = nil }
            case .clear:
                // «Очистить» убирает выученные; свои слова удаляются по одному
                words = words.filter { $0.value.isOwn || $0.value.time > edit.time }
            }
        }
    }

    /// Слить отложенные правки клавиатуры (delta) в базу: счётчики складываются, написание - более новое.
    mutating func merge(_ delta: UserWordList) {
        for (key, d) in delta.words {
            var base = words[key]
            if d.forgotten > 0, let b = base, b.time <= d.forgotten { base = nil }
            if d.count <= 0 {
                words[key] = base  // только отметка «забыть»
                continue
            }
            guard var b = base else {
                var fresh = d
                fresh.forgotten = 0
                words[key] = fresh
                continue
            }
            let t = max(b.time, d.time)
            b.count = b.count(at: t) + d.count(at: t)
            if d.time >= b.time { b.surface = d.surface }
            b.time = t
            b.manual = b.manual || d.manual
            b.confirmed = b.confirmed || d.confirmed
            words[key] = b
        }
    }

    /// Убрать давно забытые слова и лишние сверх UserWords.capacity (самые редкие); свои слова остаются.
    mutating func prune(at now: TimeInterval) {
        words = words.filter { $0.value.isOwn || ($0.value.count > 0 && $0.value.count(at: now) >= UserWords.forgetBelow) }
        let extra = words.count - UserWords.capacity
        guard extra > 0 else { return }
        let rarest = words.filter { !$0.value.isOwn }
            .sorted { $0.value.count(at: now) < $1.value.count(at: now) }
            .prefix(extra)
            .map(\.key)
        for key in rarest { words[key] = nil }
    }

    // MARK: - Текстовый формат

    /// #KBWORDS 1, строки «saved», «edits», «import» (если была загрузка), затем по слову: w, ключ, написание, счётчик, время, флаги (m - добавлено
    /// вручную, c - выбрано человеком, «-» - нет), время «забыть» (0 - нет). Поля через табуляцию.
    init(text: String) {
        for line in text.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            switch f.first {
            case "saved": saved = f.count > 1 ? TimeInterval(f[1]) ?? 0 : 0
            case "edits": appliedEdits = f.count > 1 ? TimeInterval(f[1]) ?? 0 : 0
            case "import": appliedImport = f.count > 1 ? TimeInterval(f[1]) ?? 0 : 0
            case "w":
                guard f.count >= 6, !f[1].isEmpty, let count = Double(f[3]), let time = TimeInterval(f[4]) else { continue }
                var word = UserWord(surface: f[2].isEmpty ? f[1] : f[2], count: count, time: time)
                word.manual = f[5].contains("m")
                word.confirmed = f[5].contains("c")
                word.forgotten = f.count > 6 ? TimeInterval(f[6]) ?? 0 : 0
                words[f[1]] = word
            default:
                continue
            }
        }
    }

    var text: String {
        var out = "#KBWORDS 1\nsaved\t\(Int(saved))\nedits\t\(Int(appliedEdits))\n"
        if appliedImport > 0 { out += "import\t\(Int(appliedImport))\n" }
        for key in words.keys.sorted() {
            guard let w = words[key] else { continue }
            let flags = (w.manual ? "m" : "") + (w.confirmed ? "c" : "")
            out += "w\t\(key)\t\(w.surface)\t\(String(format: "%.3f", w.count))\t\(Int(w.time))\t\(flags.isEmpty ? "-" : flags)\t\(Int(w.forgotten))\n"
        }
        return out
    }
}

extension UserWordEdit {
    /// #KBEDITS 1, затем по правке: вид (add, remove, clear), слово, время; у add может быть ещё счёт.
    static func parse(_ text: String) -> [UserWordEdit] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 3, let kind = Kind(rawValue: f[0]), let time = TimeInterval(f[2]) else { return nil }
            let count = f.count > 3 ? Double(f[3]).flatMap { $0.isFinite && $0 > 0 ? $0 : nil } : nil
            return UserWordEdit(kind: kind, word: f[1], time: time, count: count)
        }
    }

    /// #KBEDITS 1, затем по правке: вид, слово, время и у add после правки слова - перенесённый счёт.
    static func text(_ edits: [UserWordEdit]) -> String {
        "#KBEDITS 1\n" + edits.map { edit in
            let count = edit.count.map { "\t" + String(format: "%.3f", $0) } ?? ""
            return "\(edit.kind.rawValue)\t\(edit.word)\t\(Int(edit.time))\(count)\n"
        }.joined()
    }
}

/// Выключатели в приложении, файл `settings`: «Учиться на моих словах» и «Нецензурные слова» («Персонализация»),
/// «Ряд цифр над буквами» (главный экран). Нет файла или строки - как по умолчанию.
struct UserWordsSettings: Equatable {
    /// «Учиться на моих словах», по умолчанию включено.
    var learning = true
    /// «Нецензурные слова» (KeyboardExtension/Swipe/ProfanityWords.swift), по умолчанию включено.
    var profanity = true
    /// «Ряд цифр над буквами» (KeyboardLayout.letters), по умолчанию выключено.
    var numberRow = false
    /// «Дополнительные символы»: знаки мелко над буквами, долгое нажатие ставит знак (KeyboardLayout.letters),
    /// по умолчанию выключено.
    var extraSymbols = false
    /// «Звуки»: звук нажатия клавиш (Shared/KeyFeedback.swift), по умолчанию выключено.
    var sound = false
    /// «Виброотклик клавиш», по умолчанию включено.
    var haptics = true
    /// «Сила виброотклика», 0...1, по умолчанию посередине.
    var hapticStrength = 0.5
}

/// Файлы базы. Чтение и запись целиком; запись через переименование (atomic).
enum UserWordsFiles {
    /// Общая папка клавиатуры и приложения; nil - у сборки нет права на группу.
    static var sharedFolder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: UserWords.appGroup)?
            .appendingPathComponent("Library/Application Support/UserWords", isDirectory: true)
    }

    /// Собственная папка программы (у клавиатуры - для отложенных правок без полного доступа).
    static var privateFolder: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("UserWords", isDirectory: true)
    }

    static func words(_ folder: URL, _ language: String) -> URL { folder.appendingPathComponent("\(language).words") }
    static func edits(_ folder: URL, _ language: String) -> URL { folder.appendingPathComponent("\(language).edits") }
    static func delta(_ folder: URL, _ language: String) -> URL { folder.appendingPathComponent("\(language).delta") }
    static func settings(_ folder: URL) -> URL { folder.appendingPathComponent("settings") }
    static func importFile(_ folder: URL, _ language: String) -> URL { folder.appendingPathComponent("\(language).import") }
    static func emoji(_ folder: URL) -> URL { folder.appendingPathComponent("emoji") }
    static func emojiImport(_ folder: URL) -> URL { folder.appendingPathComponent("emoji.import") }

    static func read(_ url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    static func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// Выключатели приложения. #KBSETTINGS 1, затем строки «имя<TAB>0 или 1»: learning, profanity, numberRow,
    /// extraSymbols, sound, haptics; hapticStrength - число 0...1 с точкой. Нет файла или строки - по умолчанию:
    /// learning, profanity и haptics включены, numberRow, extraSymbols и sound выключены, hapticStrength 0.5.
    static func readSettings(_ folder: URL) -> UserWordsSettings {
        var result = UserWordsSettings()
        guard let text = read(settings(folder)) else { return result }
        for line in text.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: "\t").map(String.init)
            guard f.count == 2 else { continue }
            switch f[0] {
            case "learning": result.learning = f[1] != "0"
            case "profanity": result.profanity = f[1] != "0"
            case "numberRow": result.numberRow = f[1] != "0"
            case "extraSymbols": result.extraSymbols = f[1] != "0"
            case "sound": result.sound = f[1] != "0"
            case "haptics": result.haptics = f[1] != "0"
            case "hapticStrength":
                if let value = Double(f[1]), value.isFinite { result.hapticStrength = min(max(value, 0), 1) }
            default: continue
            }
        }
        return result
    }

    static func writeSettings(_ value: UserWordsSettings, _ folder: URL) throws {
        try write("#KBSETTINGS 1\nlearning\t\(value.learning ? 1 : 0)\nprofanity\t\(value.profanity ? 1 : 0)\n"
                  + "numberRow\t\(value.numberRow ? 1 : 0)\nextraSymbols\t\(value.extraSymbols ? 1 : 0)\n"
                  + "sound\t\(value.sound ? 1 : 0)\nhaptics\t\(value.haptics ? 1 : 0)\n"
                  + "hapticStrength\t\(String(format: "%.2f", value.hapticStrength))\n", to: settings(folder))
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(settingsChanged as CFString), nil, nil, true)
    }

    /// Сигнал Darwin «настройки записаны»: открытая клавиатура (например, в поле самого приложения)
    /// перечитывает выключатели сразу, а не при следующем открытии.
    static let settingsChanged = "net.sit30.keytnos.settings"

    /// Ещё не внесённые клавиатурой правки приложения и загрузка из файла для базы одного языка.
    static func pending(_ folder: URL, _ language: String) -> (base: UserWordList, edits: [UserWordEdit], imported: UserWordList?) {
        let base = read(words(folder, language)).map(UserWordList.init(text:)) ?? UserWordList()
        let edits = (read(edits(folder, language)).map(UserWordEdit.parse) ?? []).filter { $0.time > base.appliedEdits }
        let imported = read(importFile(folder, language)).map(UserWordList.init(text:))
        return (base, edits, imported.flatMap { $0.appliedImport > base.appliedImport ? $0 : nil })
    }

    /// Дописать правки человека в файл правок языка. Время у каждой правки строго больше прежних (клавиатура вносит
    /// только правки новее уже внесённых) и не меньше времени ещё не внесённой загрузки: правка после загрузки
    /// вносится после неё. Внесённые клавиатурой правки из файла убираются. Возвращает правки, что теперь в файле.
    @discardableResult
    static func appendEdits(_ new: [(kind: UserWordEdit.Kind, word: String, count: Double?)], language: String, folder: URL) throws -> [UserWordEdit] {
        let (base, pendingEdits, imported) = pending(folder, language)
        var list = pendingEdits
        var time = max(UserWords.now, base.appliedEdits + 1, (list.map(\.time).max() ?? 0) + 1, imported?.appliedImport ?? 0)
        for edit in new {
            list.append(UserWordEdit(kind: edit.kind, word: edit.word, time: time, count: edit.count))
            time += 1
        }
        try write(UserWordEdit.text(list), to: edits(folder, language))
        return list
    }
}
