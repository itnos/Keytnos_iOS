import Foundation

/// Файл «Переноса данных» (приложение → «Перенос и очистка данных»): всё, что накопилось в клавиатуре, или его часть -
/// свои слова, выученные слова, история смайликов, настройки. JSON, чтобы файл можно было прочитать глазами.
/// Время слов и смайликов - секунды от 1 января 2001 (Date.timeIntervalSinceReferenceDate), счёт - на это время.
///
/// Приложение не пишет базу клавиатуры напрямую (у каждого файла один писатель, Shared/UserWords.swift):
/// загруженное ложится в файлы загрузки `ru.import`, `en.import`, `emoji.import`, клавиатура вносит их при
/// следующем открытии. Счёт при этом берётся больший из двух, поэтому повторная загрузка ничего не удваивает.
struct UserDataBackup: Codable, Equatable {
    static let formatName = "keytnos-backup"
    static let currentVersion = 1

    var format = UserDataBackup.formatName
    var version = UserDataBackup.currentVersion
    var created = Date()
    /// Версия приложения, которое выгрузило файл.
    var app: String?
    var ownWords: [Word]?
    var learnedWords: [Word]?
    var emoji: [Emoji]?
    var settings: Settings?

    struct Word: Codable, Equatable {
        /// ru или en: база, в которой слово лежит.
        var language: String
        /// Написание.
        var word: String
        var count: Double
        var time: TimeInterval
        /// Добавлено в приложении («Мои слова»).
        var manual: Bool?
        /// Добавлено из строки подсказок клавиатуры.
        var confirmed: Bool?
    }

    struct Emoji: Codable, Equatable {
        var emoji: String
        var count: Double
        var time: TimeInterval
    }

    struct Settings: Codable, Equatable {
        /// «Учиться на моих словах».
        var learning: Bool
        /// «Нецензурные слова»; nil - в файле нет (выгружен до 05.12.2026 вечера): при загрузке не трогать.
        var profanity: Bool?
        /// «Ряд цифр над буквами»; nil - в файле нет (выгружен до 06.12.2026): при загрузке не трогать.
        var numberRow: Bool?
        /// «Дополнительные символы»; nil - в файле нет (выгружен до 06.12.2026, вечер): при загрузке не трогать.
        var extraSymbols: Bool?
        /// «Звуки»; nil - в файле нет (выгружен до 06.12.2026, вечер): при загрузке не трогать.
        var sound: Bool?
        /// «Виброотклик клавиш»; nil - в файле нет: при загрузке не трогать.
        var haptics: Bool?
        /// «Сила виброотклика», 0...1; nil - в файле нет: при загрузке не трогать.
        var hapticStrength: Double?

        init(learning: Bool, profanity: Bool? = nil, numberRow: Bool? = nil, extraSymbols: Bool? = nil,
             sound: Bool? = nil, haptics: Bool? = nil, hapticStrength: Double? = nil) {
            self.learning = learning
            self.profanity = profanity
            self.numberRow = numberRow
            self.extraSymbols = extraSymbols
            self.sound = sound
            self.haptics = haptics
            self.hapticStrength = hapticStrength
        }

        /// Чего нет в файле - включено (learning) или не трогать (profanity, numberRow, extraSymbols, звук и вибрация):
        /// как в файле `settings`.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            learning = try c.decodeIfPresent(Bool.self, forKey: .learning) ?? true
            profanity = try c.decodeIfPresent(Bool.self, forKey: .profanity)
            numberRow = try c.decodeIfPresent(Bool.self, forKey: .numberRow)
            extraSymbols = try c.decodeIfPresent(Bool.self, forKey: .extraSymbols)
            sound = try c.decodeIfPresent(Bool.self, forKey: .sound)
            haptics = try c.decodeIfPresent(Bool.self, forKey: .haptics)
            hapticStrength = try c.decodeIfPresent(Double.self, forKey: .hapticStrength).map { min(max($0, 0), 1) }
        }

        /// «обучение включено, нецензурные слова включены, ряд цифр выключен» - для окон переноса.
        var text: String {
            var text = learning ? "обучение включено" : "обучение выключено"
            if let profanity { text += profanity ? ", нецензурные слова включены" : ", нецензурные слова выключены" }
            if let numberRow { text += numberRow ? ", ряд цифр включён" : ", ряд цифр выключен" }
            if let extraSymbols { text += extraSymbols ? ", знаки над буквами включены" : ", знаки над буквами выключены" }
            if let sound { text += sound ? ", звуки включены" : ", звуки выключены" }
            if let haptics { text += haptics ? ", виброотклик включён" : ", виброотклик выключен" }
            if let hapticStrength { text += ", сила виброотклика \(Int((hapticStrength * 100).rounded()))%" }
            return text
        }
    }

    enum ReadError: LocalizedError {
        case notBackup
        case newerVersion(Int)

        var errorDescription: String? {
            switch self {
            case .notBackup: return "Это не файл с данными Keytnos."
            case .newerVersion: return "Файл выгружен более новой версией Keytnos: сначала обновите приложение."
            }
        }
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    /// Прочитать файл и отбросить записи, которые клавиатура всё равно не приняла бы.
    static func decode(_ data: Data) throws -> UserDataBackup {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var backup = try? decoder.decode(UserDataBackup.self, from: data), backup.format == formatName else {
            throw ReadError.notBackup
        }
        guard backup.version <= currentVersion else { throw ReadError.newerVersion(backup.version) }
        backup.ownWords = backup.ownWords?.filter { w in
            UserWords.isEntry(w.word) && UserWords.language(of: w.word) == w.language && w.count.isFinite && w.time.isFinite
        }
        backup.learnedWords = backup.learnedWords?.filter { w in
            UserWords.languages.contains(w.language) && UserWords.isWord(w.word) && w.count.isFinite && w.count > 0 && w.time.isFinite
        }
        backup.emoji = backup.emoji?.filter { !$0.emoji.isEmpty && $0.emoji.count <= 4 && $0.count.isFinite && $0.count > 0 && $0.time.isFinite }
        return backup
    }

    /// Слова файла (свои, выученные или те и другие) как загрузка для базы одного языка.
    static func wordList(_ words: [Word], language: String) -> UserWordList {
        var list = UserWordList()
        for w in words where w.language == language {
            var add = UserWordList()
            var word = UserWord(surface: w.word, count: max(w.count, 0), time: w.time)
            word.manual = w.manual ?? false
            word.confirmed = w.confirmed ?? false
            add.words[w.word.lowercased()] = word
            list.mergeImported(add)
        }
        return list
    }
}

/// История смайликов в общей папке: копия для выгрузки (`emoji`, пишет клавиатура) и загрузка из файла
/// (`emoji.import`, пишет приложение). #KBEMOJI 1; строка import - у загрузки время загрузки, у копии время
/// последней внесённой загрузки; строка replace - только у загрузки: историю клавиатуры заменить ею, а не слить
/// (очистка - пустая замена); затем по смайлику: e, смайлик, счёт, время. Поля через табуляцию.
struct EmojiHistoryFile: Equatable {
    struct Item: Equatable {
        var count: Double
        var time: TimeInterval
    }

    var items: [String: Item] = [:]
    var importTime: TimeInterval = 0
    /// Загрузка заменяет историю клавиатуры (после очистки), а не сливается с ней.
    var replaces = false

    init() {}

    init(text: String) {
        for line in text.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            switch f.first {
            case "import":
                importTime = f.count > 1 ? TimeInterval(f[1]) ?? 0 : 0
            case "replace":
                replaces = f.count > 1 && f[1] == "1"
            case "e":
                guard f.count >= 4, !f[1].isEmpty, let count = Double(f[2]), let time = TimeInterval(f[3]) else { continue }
                items[f[1]] = Item(count: count, time: time)
            default:
                continue
            }
        }
    }

    var text: String {
        var out = "#KBEMOJI 1\n"
        if importTime > 0 { out += "import\t\(Int(importTime))\n" }
        if replaces { out += "replace\t1\n" }
        for emoji in items.keys.sorted() {
            guard let item = items[emoji] else { continue }
            out += "e\t\(emoji)\t\(String(format: "%.3f", item.count))\t\(Int(item.time))\n"
        }
        return out
    }

    /// Слить другую историю: счёт - больший на общее время (затухание вдвое за UserWords.halfLife).
    mutating func merge(_ other: EmojiHistoryFile) {
        for (emoji, o) in other.items where o.count > 0 {
            guard let mine = items[emoji] else {
                items[emoji] = o
                continue
            }
            let t = max(mine.time, o.time)
            items[emoji] = Item(count: max(Self.decayed(mine, to: t), Self.decayed(o, to: t)), time: t)
        }
    }

    static func decayed(_ item: Item, to now: TimeInterval) -> Double {
        guard now > item.time else { return item.count }
        return item.count * pow(0.5, (now - item.time) / UserWords.halfLife)
    }
}
