import SwiftUI
import UIKit

/// Личная база клавиатуры в приложении, два экрана:
/// - «Мои слова» - что человек добавил сам (фамилии, названия, email): подставляются первыми;
/// - «Персонализация» - что клавиатура собрала сама из набранного, выключатель обучения.
/// Базу пишет клавиатура (если у неё полный доступ); правки отсюда идут в свой файл и вносятся
/// клавиатурой при следующем её открытии, а списки здесь показывают их сразу (Shared/UserWords.swift).

/// «Мои слова»: добавить, найти, удалить.
struct OwnWordsView: View {
    @StateObject private var model = UserWordsModel()
    @State private var newWord = ""
    @State private var query = ""
    @Environment(\.scenePhase) private var scenePhase
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("Слово, фамилия или email", text: $newWord)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(add)
                    Button("Добавить", action: add)
                        .disabled(newWord.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let error = model.error {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            } footer: {
                Text("Пишите так, как должно стоять в тексте: «ВКонтакте», «iPhone», email. В клавиатуре слово добавляется так: нажмите его в кавычках в строке подсказок, затем «+ … в мои слова».")
            }

            Section {
                let rows = filtered(model.ownRows)
                if rows.isEmpty {
                    Text(query.isEmpty ? "Пока пусто" : "Ничего не найдено").foregroundStyle(.secondary)
                }
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.surface)
                        Text(row.details).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onDelete { offsets in model.remove(offsets.map { rows[$0] }) }
            } header: {
                Text("Мои слова: \(model.ownRows.count)")
            } footer: {
                Text("Эти слова подставляются первыми: наберите начало - и слово уже в подсказках, раньше словарных. Сами они не забываются; удалить - смахнуть влево. Клавиатура подхватывает изменения, когда открывается снова.")
            }
        }
        .searchable(text: $query, prompt: "Найти")
        .navigationTitle("Мои слова")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.reload() }
        .onReceive(timer) { _ in model.reloadIfChanged() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.reloadIfChanged() }
        }
    }

    private func filtered(_ rows: [UserWordsModel.Row]) -> [UserWordsModel.Row] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? rows : rows.filter { $0.key.contains(q) }
    }

    private func add() {
        if model.add(newWord) { newWord = "" }
    }
}

/// «Персонализация»: что клавиатура собрала сама, по языкам; выключатель обучения, удалить, очистить.
struct PersonalizationView: View {
    @StateObject private var model = UserWordsModel()
    @State private var query = ""
    @State private var confirmClear = false
    @Environment(\.scenePhase) private var scenePhase
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        List {
            Section {
                Toggle("Учиться на моих словах", isOn: $model.learning)
                Text(model.status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if !model.connected {
                    Button("Открыть настройки") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                }
            }

            Section {
                Picker("Язык", selection: $model.language) {
                    Text("Русский").tag("ru")
                    Text("English").tag("en")
                }
                .pickerStyle(.segmented)
                let rows = filtered(model.learnedRows)
                if rows.isEmpty {
                    Text(query.isEmpty ? "Пока пусто" : "Ничего не найдено").foregroundStyle(.secondary)
                }
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.surface)
                        Text(row.details).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onDelete { offsets in model.remove(offsets.map { rows[$0] }) }
            } header: {
                Text("Слова: \(model.learnedRows.count)")
            } footer: {
                Text("Слова из словаря клавиатуры, которые вы набираете, в словарном написании: опечатки сюда не попадают. Частые поднимаются в подсказках и свайпе, сверху - самые частые. Слово, которым долго не пользуются, теряет вес вдвое за месяц и через несколько месяцев забывается. Удалить - смахнуть влево.")
            }

            if !model.learnedRows.isEmpty {
                Section {
                    Button("Очистить персонализацию", role: .destructive) { confirmClear = true }
                } footer: {
                    Text("Удаляет слова этого языка, собранные клавиатурой. «Мои слова» остаются.")
                }
            }
        }
        .searchable(text: $query, prompt: "Найти")
        .navigationTitle("Персонализация")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Удалить слова этого языка, собранные клавиатурой?", isPresented: $confirmClear,
                            titleVisibility: .visible) {
            Button("Очистить", role: .destructive) { model.clear() }
        }
        .onAppear { model.reload() }
        .onReceive(timer) { _ in model.reloadIfChanged() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.reloadIfChanged() }
        }
    }

    private func filtered(_ rows: [UserWordsModel.Row]) -> [UserWordsModel.Row] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? rows : rows.filter { $0.key.contains(q) }
    }
}

/// Данные экранов: базы из общей папки и правки приложения поверх них.
@MainActor
final class UserWordsModel: ObservableObject {
    struct Row: Identifiable {
        var id: String { language + ":" + key }
        let key: String       // слово строчными
        let language: String  // база, где оно лежит: ru или en
        let surface: String
        let details: String
    }

    /// Язык списка «Персонализации».
    @Published var language = "ru" {
        didSet { if language != oldValue { rebuild() } }
    }
    @Published var learning = true {
        didSet { if learning != oldValue, !reading { saveLearning() } }
    }
    /// «Мои слова» обоих языков, по алфавиту.
    @Published private(set) var ownRows: [Row] = []
    /// Персонализация выбранного языка, частые первыми.
    @Published private(set) var learnedRows: [Row] = []
    @Published private(set) var status = ""
    /// Клавиатура хоть раз записала базу в общую папку (значит, полный доступ у неё был).
    @Published private(set) var connected = false
    @Published var error: String?

    private var lists: [String: UserWordList] = [:]   // базы, как их записала клавиатура
    private var edits: [String: [UserWordEdit]] = [:]  // правки отсюда, ещё не внесённые клавиатурой
    private var imports: [String: UserWordList] = [:]  // загрузки из файла («Перенос данных»), ещё не внесённые
    private var dates: [String: Date] = [:]
    private var reading = false

    private var folder: URL? { UserWordsFiles.sharedFolder }

    func reload() {
        guard let folder else {
            ownRows = []
            learnedRows = []
            status = "Общая папка клавиатуры и приложения недоступна: у сборки нет нужного права (App Group)."
            return
        }
        reading = true
        learning = UserWordsFiles.readLearning(folder)
        reading = false
        for language in UserWords.languages {
            lists[language] = UserWordsFiles.read(UserWordsFiles.words(folder, language)).map(UserWordList.init(text:)) ?? UserWordList()
            edits[language] = UserWordsFiles.read(UserWordsFiles.edits(folder, language)).map(UserWordEdit.parse) ?? []
            imports[language] = UserWordsFiles.read(UserWordsFiles.importFile(folder, language)).map(UserWordList.init(text:)) ?? UserWordList()
        }
        dates = currentDates()
        rebuild()
    }

    func reloadIfChanged() {
        if currentDates() != dates { reload() }
    }

    /// Добавить в «Мои слова» (в базу того языка, чьи у записи буквы). false - запись не подходит, причина в error.
    @discardableResult
    func add(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard UserWords.isEntry(text), let wordLanguage = UserWords.language(of: text) else {
            error = text.contains(where: \.isWhitespace)
                ? "Нужно одно слово без пробелов."
                : "Нужно от 2 до 64 знаков: буквы (только русские или только латинские), цифры, @ . _ - + ' &."
            return false
        }
        if ownRows.contains(where: { $0.key == text.lowercased() && $0.surface == text }) {
            error = "«\(text)» уже в моих словах."
            return false
        }
        error = nil
        write([UserWordEdit.Kind.add], words: [text], language: wordLanguage)
        return true
    }

    func remove(_ rows: [Row]) {
        for language in UserWords.languages {
            let keys = rows.filter { $0.language == language }.map(\.key)
            if !keys.isEmpty { write(Array(repeating: .remove, count: keys.count), words: keys, language: language) }
        }
    }

    /// Очистить персонализацию выбранного языка («Мои слова» остаются).
    func clear() {
        write([.clear], words: [""], language: language)
    }

    // MARK: - Файлы

    /// Дописать правки в файл правок языка. Время у каждой правки строго больше прежних:
    /// клавиатура вносит только правки новее уже внесённых.
    private func write(_ kinds: [UserWordEdit.Kind], words: [String], language: String) {
        guard let folder else {
            error = "Общая папка недоступна: правка не сохранится."
            return
        }
        let applied = lists[language]?.appliedEdits ?? 0
        var list = (edits[language] ?? []).filter { $0.time > applied }  // внесённые клавиатурой больше не нужны
        var time = max(UserWords.now, applied + 1, (list.map(\.time).max() ?? 0) + 1)
        for (kind, word) in zip(kinds, words) {
            list.append(UserWordEdit(kind: kind, word: word, time: time))
            time += 1
        }
        do {
            try UserWordsFiles.write(UserWordEdit.text(list), to: UserWordsFiles.edits(folder, language))
            edits[language] = list
            dates = currentDates()
            rebuild()
        } catch {
            self.error = "Не удалось сохранить: \(error.localizedDescription)"
        }
    }

    private func saveLearning() {
        guard let folder else { return }
        do {
            try UserWordsFiles.writeLearning(learning, folder)
        } catch {
            self.error = "Не удалось сохранить: \(error.localizedDescription)"
        }
        rebuild()
    }

    private func currentDates() -> [String: Date] {
        guard let folder else { return [:] }
        var out: [String: Date] = [:]
        for language in UserWords.languages {
            out["\(language).words"] = UserWordsFiles.modified(UserWordsFiles.words(folder, language))
            out["\(language).edits"] = UserWordsFiles.modified(UserWordsFiles.edits(folder, language))
            out["\(language).import"] = UserWordsFiles.modified(UserWordsFiles.importFile(folder, language))
        }
        out["settings"] = UserWordsFiles.modified(UserWordsFiles.settings(folder))
        return out
    }

    // MARK: - Списки

    private func rebuild() {
        let now = UserWords.now
        var own: [Row] = []
        for language in UserWords.languages {
            var list = lists[language] ?? UserWordList()
            if let imported = imports[language], imported.appliedImport > list.appliedImport { list.mergeImported(imported) }
            list.apply(edits[language] ?? [], addsWords: true)
            for (key, word) in list.words where word.isOwn {
                own.append(Row(key: key, language: language, surface: word.surface, details: Self.details(word)))
            }
            guard language == self.language else { continue }
            let learned = list.words.filter { !$0.value.isOwn && $0.value.count > 0 }
                .sorted { a, b in
                    let fa = a.value.frequency(at: now), fb = b.value.frequency(at: now)
                    return fa != fb ? fa > fb : a.key < b.key
                }
            learnedRows = learned.map { Row(key: $0.key, language: language, surface: $0.value.surface, details: Self.details($0.value)) }
        }
        ownRows = own.sorted { $0.surface.localizedCaseInsensitiveCompare($1.surface) == .orderedAscending }
        let saved = lists.values.map(\.saved).max() ?? 0
        connected = saved > 0
        status = Self.status(saved: saved, learning: learning)
    }

    private static func details(_ word: UserWord) -> String {
        var parts: [String] = []
        if word.manual {
            parts.append("добавлено здесь")
        } else if word.confirmed {
            parts.append("добавлено в клавиатуре")
        }
        if word.count >= 0.5 {
            parts.append("набрано \(times(Int(word.count.rounded())))")
        }
        if word.count > 0 {
            parts.append(Date(timeIntervalSinceReferenceDate: word.time).formatted(.relative(presentation: .named)))
        }
        return parts.joined(separator: " · ")
    }

    private static func status(saved: TimeInterval, learning: Bool) -> String {
        var parts: [String] = []
        if saved > 0 {
            let date = Date(timeIntervalSinceReferenceDate: saved).formatted(.relative(presentation: .named))
            parts.append("Клавиатура обновила список \(date): она записывает выученное, когда закрывается.")
        } else {
            parts.append("Клавиатура ещё не передавала сюда выученные слова. Для этого ей нужен полный доступ: Настройки → Основные → Клавиатура → Клавиатуры → Keytnos → Разрешить полный доступ. Без него клавиатура тоже учится, но этот список не обновляется.")
        }
        if !learning {
            parts.append("Обучение выключено: новые слова не запоминаются, выученные по-прежнему подсказываются.")
        }
        parts.append("Слова хранятся только на этом телефоне и никуда не отправляются.")
        return parts.joined(separator: " ")
    }

    /// «1 раз», «2 раза», «5 раз».
    private static func times(_ n: Int) -> String {
        let n10 = n % 10, n100 = n % 100
        if (2...4).contains(n10), !(12...14).contains(n100) { return "\(n) раза" }
        return "\(n) раз"
    }
}

#Preview {
    NavigationStack { OwnWordsView() }
}
