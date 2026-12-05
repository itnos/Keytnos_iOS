import Foundation

/// Разделы панели смайликов - как во вкладках системной клавиатуры iOS:
/// смайлы и люди, животные, еда, спорт, транспорт, предметы, символы, флаги.
/// Номер раздела - второе поле emoji.tsv (tools/build_emoji.py).
enum EmojiSection: Int, CaseIterable {
    case smileys, animals, food, activity, travel, objects, symbols, flags

    /// Значки вкладок внизу панели (SF Symbols): лицо, мишка, стакан с трубочкой,
    /// мяч, машина, лампочка, фигуры, флаг. Фигуры (xmark.triangle.circle.square) есть только с iOS 18,
    /// в iOS 17 вместо них нота. Лицо панель рисует сама (EmojiIcon): face.smiling в iOS 26 залитый.
    var symbols: [String] {
        switch self {
        case .smileys: return ["face.smiling"]
        case .animals: return ["teddybear", "pawprint"]
        case .food: return ["takeoutbag.and.cup.and.straw"]
        case .activity: return ["basketball"]
        case .travel: return ["car"]
        case .objects: return ["lightbulb"]
        case .symbols: return ["xmark.triangle.circle.square", "music.note"]
        case .flags: return ["flag"]
        }
    }

    var title: String {
        switch self {
        case .smileys: return "Смайлы и люди"
        case .animals: return "Животные и природа"
        case .food: return "Еда и напитки"
        case .activity: return "Спорт и занятия"
        case .travel: return "Путешествия и места"
        case .objects: return "Предметы"
        case .symbols: return "Символы"
        case .flags: return "Флаги"
        }
    }
}

/// Все смайлики панели из emoji.tsv (делает tools/build_emoji.py из данных Unicode в ThirdParty/UnicodeEmoji):
/// порядок CLDR, разделы, версия Emoji и слова для поиска на русском и английском.
/// Смайлики новее шрифта этой iOS не показываются: iOS нарисовала бы их двумя-тремя значками.
final class EmojiCatalog {
    /// Смайлики по разделам, в порядке панели.
    let sections: [[String]]
    /// Слова названия и ключевые слова каждого смайлика (строки emoji.tsv), для поиска.
    private let entries: [(emoji: String, name: Substring, keywords: Substring)]
    /// Порядковый номер смайлика в каталоге: при равных очках поиска раньше тот, что раньше в панели.
    private var order: [String: Int] = [:]
    private var index: SearchIndex?

    /// Каталог читается при первом открытии панели и живёт, пока жива клавиатура (около 300 КБ).
    static func load() -> EmojiCatalog? {
        guard let url = Bundle.main.url(forResource: "emoji", withExtension: "tsv"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return EmojiCatalog(tsv: text)
    }

    init(tsv: String) {
        var sections = [[String]](repeating: [], count: EmojiSection.allCases.count)
        var entries: [(String, Substring, Substring)] = []
        let maxVersion = Self.supportedVersion
        for line in tsv.split(separator: "\n") where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 5, let section = Int(fields[1]), sections.indices.contains(section),
                  let version = Double(fields[2]), version <= maxVersion else { continue }
            let emoji = String(fields[0])
            sections[section].append(emoji)
            entries.append((emoji, fields[3], fields[4]))
        }
        self.sections = sections
        self.entries = entries
        for (i, entry) in entries.enumerated() { order[entry.0] = i }
    }

    /// Последняя версия Emoji в шрифте этой iOS: 15.1 - iOS 17.4, 16.0 - iOS 18.4, 17.0 - iOS 26.4
    /// (Emojipedia, changelog iOS 26.4). Новую версию данных (ThirdParty/UnicodeEmoji/fetch.sh) добавлять сюда же.
    static let supportedVersion: Double = {
        let info = ProcessInfo.processInfo
        func atLeast(_ major: Int, _ minor: Int) -> Bool {
            info.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0))
        }
        if atLeast(26, 4) { return 17.0 }
        if atLeast(18, 4) { return 16.0 }
        if atLeast(17, 4) { return 15.1 }
        return 15.0
    }()

    /// Есть ли смайлик в панели (история могла остаться от старой версии данных).
    func contains(_ emoji: String) -> Bool { order[emoji] != nil }

    // MARK: - Поиск

    /// Смайлики по запросу: каждое слово запроса - начало слова названия или ключевого слова (на русском
    /// или английском, «ё» как «е»). Выше - совпадения с названием и целые слова. При равных очках:
    /// чаще выбираемые человеком (usage), потом самые частые в мире, потом, если совпало название, более
    /// короткое (на «огонь» 🔥 «огонь» раньше 🎇 «бенгальский огонь»), потом порядок панели.
    func search(_ query: String, limit: Int = 80, usage: (String) -> Double) -> [String] {
        let tokens = Self.words(query)
        guard !tokens.isEmpty else { return [] }
        let index = self.index ?? SearchIndex(entries: entries)
        self.index = index
        var total: [Int32: SearchIndex.Match] = [:]
        for (n, token) in tokens.enumerated() {
            let matches = index.scores(prefix: token)
            if n == 0 {
                total = matches
            } else {
                var next: [Int32: SearchIndex.Match] = [:]
                for (entry, match) in total {
                    if let add = matches[entry] {
                        next[entry] = SearchIndex.Match(score: match.score + add.score, inName: match.inName && add.inName)
                    }
                }
                total = next
            }
            if total.isEmpty { return [] }
        }
        let ranked = total.map { item -> (entry: Int, score: Double, usage: Double, popular: Int, length: Int) in
            let entry = Int(item.key)
            let emoji = entries[entry].emoji
            return (entry, item.value.score, usage(emoji), Self.popular.firstIndex(of: emoji) ?? Self.popular.count,
                    item.value.inName ? index.nameLengths[entry] : Int.max)
        }
        .sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.usage != b.usage { return a.usage > b.usage }
            if a.popular != b.popular { return a.popular < b.popular }
            if a.length != b.length { return a.length < b.length }
            return a.entry < b.entry
        }
        return ranked.prefix(limit).map { entries[$0.entry].emoji }
    }

    /// Десять самых частых смайликов в мире по данным Unicode за 2021 год (блог Unicode, «Our most frequently
    /// used emoji», 02.12.2021): при равных очках поиска на «сердце» первым ❤️, а не 💖.
    private static let popular = ["😂", "❤️", "🤣", "👍", "😭", "🙏", "😘", "🥰", "😍", "😊"]

    /// Индекс поиска занимает около 2 МБ: строится при первом поиске, при нехватке памяти отпускается.
    func releaseSearchIndex() {
        index = nil
    }

    /// Слова запроса так же, как слова в emoji.tsv: строчные, «ё» как «е», только буквы и цифры.
    static func words(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "ё", with: "е")
            .split { !($0.isLetter || $0.isNumber) }
            .map { String($0).precomposedStringWithCanonicalMapping }
    }

    /// Все слова каталога по порядку байтов UTF-8 (слова с общим началом идут подряд) и для каждого -
    /// смайлики, у которых оно есть: номер смайлика * 2 + 1, если слово из названия.
    private struct SearchIndex {
        /// Очки смайлика за слово запроса и совпало ли оно с названием.
        struct Match {
            var score: Double
            var inName: Bool
        }

        let words: [String]
        let postings: [[Int32]]
        /// Сколько слов в названии каждого смайлика (русском и английском вместе).
        let nameLengths: [Int]

        init(entries: [(emoji: String, name: Substring, keywords: Substring)]) {
            var table: [String: [Int32]] = [:]
            var lengths: [Int] = []
            for (i, entry) in entries.enumerated() {
                let name = entry.name.split(separator: " ")
                lengths.append(name.count)
                for word in name {
                    table[String(word), default: []].append(Int32(i * 2 + 1))
                }
                for word in entry.keywords.split(separator: " ") {
                    table[String(word), default: []].append(Int32(i * 2))
                }
            }
            let sorted = table.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
            words = sorted
            postings = sorted.map { table[$0] ?? [] }
            nameLengths = lengths
        }

        /// Очки смайликов за одно слово запроса: слово названия целиком 4, ключевое слово целиком 3;
        /// начало слова названия - от 2 до 3, ключевого - от 1 до 2, тем больше, чем больше слова уже набрано:
        /// на «серд» выше «сердце» (❤️), чем «сердечками» (🥰).
        func scores(prefix: String) -> [Int32: Match] {
            let key = Array(prefix.utf8)
            var low = 0, high = words.count
            while low < high {
                let mid = (low + high) / 2
                if words[mid].utf8.lexicographicallyPrecedes(key) { low = mid + 1 } else { high = mid }
            }
            var result: [Int32: Match] = [:]
            var i = low
            while i < words.count, words[i].utf8.starts(with: key) {
                let length = words[i].utf8.count
                let typed = Double(key.count) / Double(length)
                for posting in postings[i] {
                    let isName = posting & 1 == 1
                    let score = length == key.count ? (isName ? 4 : 3) : (isName ? 2 : 1) + typed
                    let entry = posting >> 1
                    if score > result[entry]?.score ?? 0 { result[entry] = Match(score: score, inName: isName) }
                }
                i += 1
            }
            return result
        }
    }
}
