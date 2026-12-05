import Foundation

/// История смайликов: панель открывается на ней, и чем чаще смайлик выбирают,
/// тем ближе он к левому верхнему углу - сетка заполняется по столбцам сверху вниз.
/// Счёт у смайлика тот же, что у слов персонализации (UserWords): каждый выбор +1, без выборов счёт
/// затухает вдвое за месяц. Поэтому смайлик, который выбирали много раз давно, со временем уступает
/// сегодняшним, а только что выбранный встаёт впереди давних одиночных.
///
/// Лежит в настройках самой клавиатуры (как язык), полный доступ не нужен; видна в самой панели.
/// С полным доступом копия истории лежит и в общей папке (`emoji`): оттуда её выгружает приложение
/// («Перенос и очистка данных»), а загрузку из файла и очистку приложение кладёт рядом (`emoji.import`), см. syncShared.
final class EmojiHistory {
    /// Сколько смайликов в разделе истории: шесть столбцов по пять.
    static let shown = 30
    /// Сколько смайликов помнить: лишние - с самым маленьким счётом.
    static let capacity = 120
    static let halfLife: TimeInterval = 30 * 24 * 3600

    private static let key = "emoji.history"
    /// Время последней внесённой загрузки из файла: каждая загрузка вносится один раз.
    private static let importKey = "emoji.importApplied"
    private let defaults: UserDefaults
    /// Смайлик -> счёт на момент time и само время (секунды от 1 января 2001).
    private var items: [String: (count: Double, time: TimeInterval)] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.dictionary(forKey: Self.key) as? [String: [Double]] ?? [:]
        for (emoji, pair) in stored where pair.count == 2 {
            items[emoji] = (pair[0], pair[1])
        }
    }

    var isEmpty: Bool { items.isEmpty }

    /// Смайлик выбран: счёт на сейчас плюс один.
    func record(_ emoji: String, now: TimeInterval = Date().timeIntervalSinceReferenceDate) {
        let count = items[emoji].map { Self.decayed($0.count, from: $0.time, to: now) } ?? 0
        items[emoji] = (count + 1, now)
        trim(keeping: emoji, now: now)
        save()
    }

    /// Клавиатура открылась: внести историю из загрузки (`emoji.import` в общей папке, её пишет приложение)
    /// и положить в общую папку копию истории (`emoji`), чтобы приложение могло выгрузить её в файл.
    /// Без полного доступа общая папка только читается: загрузка вносится, копия не пишется.
    func syncShared() {
        guard let folder = UserWordsFiles.sharedFolder else { return }
        if let text = UserWordsFiles.read(UserWordsFiles.emojiImport(folder)) {
            let incoming = EmojiHistoryFile(text: text)
            if incoming.importTime > defaults.double(forKey: Self.importKey) {
                // после очистки в приложении история заменяется загрузкой (пустой - просто очищается)
                var file = incoming.replaces ? EmojiHistoryFile() : snapshot
                file.merge(incoming)
                items = file.items.mapValues { ($0.count, $0.time) }
                trim(keeping: nil, now: Date().timeIntervalSinceReferenceDate)
                defaults.set(incoming.importTime, forKey: Self.importKey)
                save()
                return
            }
        }
        writeShared()
    }

    /// Лишние сверх capacity - с самым маленьким счётом (только что выбранный остаётся).
    private func trim(keeping emoji: String?, now: TimeInterval) {
        guard items.count > Self.capacity else { return }
        let extra = items.count - Self.capacity
        let rarest = items.filter { $0.key != emoji }
            .map { ($0.key, Self.decayed($0.value.count, from: $0.value.time, to: now)) }
            .sorted { $0.1 < $1.1 }
            .prefix(extra)
        for (old, _) in rarest { items[old] = nil }
    }

    private var snapshot: EmojiHistoryFile {
        var file = EmojiHistoryFile()
        file.items = items.mapValues { EmojiHistoryFile.Item(count: $0.count, time: $0.time) }
        return file
    }

    /// Копия для приложения, с временем последней внесённой загрузки: по нему приложение видит, внесена ли его
    /// загрузка. Без полного доступа запись не проходит - это нормально.
    private func writeShared() {
        guard let folder = UserWordsFiles.sharedFolder else { return }
        var file = snapshot
        file.importTime = defaults.double(forKey: Self.importKey)
        try? UserWordsFiles.write(file.text, to: UserWordsFiles.emoji(folder))
    }

    /// Самые частые смайлики, первым - самый частый; при равном счёте - выбранный позже.
    func top(_ limit: Int = EmojiHistory.shown, now: TimeInterval = Date().timeIntervalSinceReferenceDate) -> [String] {
        items.map { (emoji: $0.key, count: Self.decayed($0.value.count, from: $0.value.time, to: now), time: $0.value.time) }
            .sorted { a, b in a.count != b.count ? a.count > b.count : a.time > b.time }
            .prefix(limit)
            .map(\.emoji)
    }

    /// Счёт смайлика на сейчас (0 - не выбирали): поиск ставит частые выше.
    func score(of emoji: String, now: TimeInterval = Date().timeIntervalSinceReferenceDate) -> Double {
        guard let item = items[emoji] else { return 0 }
        return Self.decayed(item.count, from: item.time, to: now)
    }

    private static func decayed(_ count: Double, from time: TimeInterval, to now: TimeInterval) -> Double {
        guard now > time else { return count }
        return count * pow(0.5, (now - time) / halfLife)
    }

    private func save() {
        defaults.set(items.mapValues { [$0.count, $0.time] }, forKey: Self.key)
        writeShared()
    }
}
