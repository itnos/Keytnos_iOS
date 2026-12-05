import Foundation
import os

/// Нецензурные слова (ru_profanity.txt, тот же файл у Android): формы слов с частотами в шкале словаря AOSP (0..255).
/// В общем словаре клавиатуры их почти нет. Пока включён переключатель «Нецензурные слова» (приложение →
/// «Персонализация», по умолчанию включён), PersonalDictionary отдаёт их движку вместе с личной базой: они
/// распознаются свайпом, подсказываются и учатся, как обычные слова. Выключен - не подсказываются, и выученные из них тоже.
enum ProfanityWords {
    /// Язык списка: только русский.
    static let language = "ru"

    struct Entry {
        /// Написание.
        let surface: String
        /// Частота 0..255 в шкале словаря.
        let frequency: Int
    }

    /// Весь список: слово строчными -> запись. Читается из ресурса один раз, при первом обращении.
    static let all: [String: Entry] = load()

    static func entry(_ key: String) -> Entry? { all[key] }

    /// Строки «слово<TAB>частота», строки с # - пояснения.
    private static func load() -> [String: Entry] {
        guard let url = Bundle.main.url(forResource: "ru_profanity", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            Logger(subsystem: "net.sit30.keytnos", category: "userwords").error("не прочитан ru_profanity.txt")
            return [:]
        }
        var words: [String: Entry] = [:]
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let f = line.split(separator: "\t", maxSplits: 1)
            guard f.count == 2, let frequency = Int(f[1].trimmingCharacters(in: .whitespaces)) else { continue }
            let surface = String(f[0])
            let key = surface.lowercased()
            let value = min(255, max(0, frequency))
            if let have = words[key], have.frequency >= value { continue }
            words[key] = Entry(surface: surface, frequency: value)
        }
        return words
    }
}
