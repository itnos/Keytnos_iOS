import Foundation

/// Правила текста голосового ввода: слова tinyasr со знаками, словарное написание, заглавные по месту.
/// Без UIKit: проверяется отдельно от клавиатуры.
enum VoiceTextRules {
    /// Слово tinyasr со знаками вокруг: «(привет,» -> «(», «привет», «,». Дефис и апостроф внутри слова - часть слова.
    static func split(_ word: String) -> (lead: String, core: String, trail: String) {
        let chars = Array(word)
        guard let first = chars.firstIndex(where: isWordCharacter),
              let last = chars.lastIndex(where: isWordCharacter) else { return (word, "", "") }
        return (String(chars[..<first]), String(chars[first...last]), String(chars[(last + 1)...]))
    }

    static func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber }

    /// Словарное написание слова при сохранённом регистре tinyasr: «еще» -> «ещё», «москва» -> «Москва»,
    /// «Еще» в начале предложения -> «Ещё», «ЕЩЕ» -> «ЁЩЁ» не трогаем (только е/ё и регистр, буквы те же).
    /// knownLower - словарь знает слово строчным: в середине предложения его можно писать с маленькой.
    static func respell(_ word: String, dictionary: (String) -> String?) -> (word: String, knownLower: Bool) {
        let parts = split(word)
        guard !parts.core.isEmpty, parts.core.contains(where: { $0.isLetter }),
              let spelled = dictionary(parts.core) else { return (word, false) }
        guard normalized(spelled) == normalized(parts.core) else { return (word, false) }
        let knownLower = spelled.first.map { !$0.isUppercase } ?? false
        var core = spelled
        if isAllCaps(parts.core) {
            core = spelled.uppercased()
        } else if parts.core.first?.isUppercase == true, spelled.first?.isUppercase == false {
            core = capitalizedFirst(spelled)
        }
        return (parts.lead + core + parts.trail, knownLower)
    }

    /// Для сравнения со словарём: строчные, «ё» как «е».
    static func normalized(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    static func isAllCaps(_ s: String) -> Bool {
        s.count > 1 && s == s.uppercased() && s != s.lowercased()
    }

    /// Первая буква слова (после открывающих знаков) заглавная.
    static func capitalizedFirst(_ word: String) -> String {
        guard let i = word.firstIndex(where: { $0.isLetter }) else { return word }
        return String(word[..<i]) + word[i].uppercased() + String(word[word.index(after: i)...])
    }

    /// Первая буква слова строчная; аббревиатуры («МГУ») не трогаем.
    static func lowercasedFirst(_ word: String) -> String {
        let core = split(word).core
        guard !isAllCaps(core), let i = word.firstIndex(where: { $0.isLetter }) else { return word }
        return String(word[..<i]) + word[i].lowercased() + String(word[word.index(after: i)...])
    }

    /// Слово заканчивает предложение: точка, вопрос, восклицание, многоточие (закрывающие кавычки и скобки не мешают).
    static func endsSentence(_ word: String) -> Bool {
        let trimmed = word.reversed().drop { "\"»”')]".contains($0) }
        guard let last = trimmed.first else { return false }
        return ".!?…".contains(last)
    }

    /// tinyasr ставит «...» на слово, на котором предложение оборвалось (говорящий ещё не договорил):
    /// в тексте многоточие не нужно, конец фразы доводит клавиатура.
    static func strippingCutOff(_ words: [String]) -> [String] {
        guard var last = words.last, last.hasSuffix("...") else { return words }
        last.removeLast(3)
        var result = Array(words.dropLast())
        if !last.isEmpty { result.append(last) }
        return result
    }

    /// Конец надиктованного при «Готово»: запятая, точка с запятой, двоеточие уходят, точка встаёт,
    /// если предложение не закончено.
    static func finished(_ word: String) -> String {
        var w = word
        while let last = w.last, ",;:".contains(last) { w.removeLast() }
        if w.isEmpty { return word }
        return endsSentence(w) ? w : w + "."
    }

    /// Нужен ли пробел перед надиктованным: не нужен в начале поля, после пробела, перевода строки,
    /// открывающих скобок и кавычек.
    static func needsSpace(after text: String) -> Bool {
        guard let last = text.last else { return false }
        if last.isWhitespace { return false }
        return !"([{«„“\"'/-".contains(last)
    }

    /// Начало предложения по тексту перед курсором (правило поля: предложения, слова, всё, ничего).
    static func startsSentence(after text: String, rule: Capitalization) -> Bool {
        switch rule {
        case .none: return false
        case .all, .words: return text.last.map { $0.isWhitespace || "([{«„“\"".contains($0) } ?? true
        case .sentences:
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            guard let last = trimmed.last else { return true }
            if last.isNewline || text.last?.isNewline == true { return true }
            return ".!?…".contains(last)
        }
    }

    enum Capitalization { case none, words, sentences, all }
}

/// Одна фраза: то, что tinyasr отдал одним «commit».
struct VoicePhrase: Equatable {
    var words: [String]
    /// Первая фраза нового сеанса tinyasr (начало записи, «Дальше», смена языка): заглавная у неё может быть
    /// только началом предложения для tinyasr, а в поле это середина предложения.
    var sessionStart: Bool
    /// Словарь знает первое слово строчным: в середине предложения его можно писать с маленькой.
    var firstCanLower: Bool
}

/// Надиктованное в одном месте поля, подряд. Поле правится только через это: клавиатура помнит, что записала
/// (written), и перед любой правкой сверяет хвост поля перед курсором. Если там уже другое (курсор переставили,
/// человек печатал), место «отцепляется»: старое больше не правится, новое пишется туда, где курсор.
struct VoiceRegion {
    /// Пробел перед надиктованным поставили мы.
    let leadingSpace: Bool
    /// Перед местом вставки - начало предложения: первая буква заглавная.
    let startsSentence: Bool
    var phrases: [VoicePhrase] = []
    /// Что клавиатура записала в поле от этого места.
    var written = ""
    var detached = false

    /// Слова фраз с заглавной по месту: в начале предложения заглавная, первая фраза нового сеанса посреди
    /// предложения - со строчной (если словарь знает слово строчным).
    var displayWords: [[String]] {
        var result: [[String]] = []
        var previous: String?
        for phrase in phrases {
            var words = phrase.words
            if !words.isEmpty {
                let start = previous.map(VoiceTextRules.endsSentence) ?? startsSentence
                if start {
                    words[0] = VoiceTextRules.capitalizedFirst(words[0])
                } else if phrase.sessionStart, phrase.firstCanLower {
                    words[0] = VoiceTextRules.lowercasedFirst(words[0])
                }
                previous = words.last
            }
            result.append(words)
        }
        return result
    }

    /// Как надиктованное должно стоять в поле.
    var text: String {
        let words = displayWords.flatMap { $0 }
        guard !words.isEmpty else { return "" }
        return (leadingSpace ? " " : "") + words.joined(separator: " ")
    }

    var isEmpty: Bool { phrases.allSatisfy { $0.words.isEmpty } }

    /// Поле перед курсором согласуется с записанным: одно из двух - хвост другого (поле может отдавать
    /// не весь текст до курсора).
    func matches(context: String) -> Bool {
        context.hasSuffix(written) || (!context.isEmpty && written.hasSuffix(context))
    }

    /// Правка поля: сколько стереть с конца и что вписать, чтобы из written получилось new.
    /// nil - стирать придётся то, чего в поле перед курсором не видно или что там уже другое.
    static func edit(from old: String, to new: String, context: String) -> (delete: Int, insert: String)? {
        let a = Array(old), b = Array(new)
        var common = 0
        while common < a.count, common < b.count, a[common] == b[common] { common += 1 }
        let removed = String(a[common...])
        guard removed.isEmpty || context.hasSuffix(removed) else { return nil }
        return (a.count - common, String(b[common...]))
    }
}
