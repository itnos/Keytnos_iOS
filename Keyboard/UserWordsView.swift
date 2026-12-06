import SwiftUI
import UIKit

/// Личная база клавиатуры в приложении, два экрана:
/// - «Мои слова» - что человек добавил сам (имена, названия, фразы, email): подставляются первыми;
/// - «Выученные слова» - что клавиатура собрала сама из набранного (выключатели обучения и нецензурных слов -
///   в разделе «Персонализация», SettingsSections.swift).
/// Базу пишет клавиатура (если у неё полный доступ); правки отсюда идут в свой файл и вносятся
/// клавиатурой при следующем её открытии, а списки здесь показывают их сразу (Shared/UserWords.swift).

/// «Мои слова»: добавить, найти, изменить (нажатием на слово), удалить (смахнуть влево, после вопроса).
struct OwnWordsView: View {
    @StateObject private var model = UserWordsModel()
    @State private var newWord = ""
    @State private var query = ""
    @State private var editing: UserWordsModel.Row?
    @State private var deleting: UserWordsModel.Row?
    @State private var askDelete = false
    @Environment(\.scenePhase) private var scenePhase
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("Слово, фраза или email", text: $newWord)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(add)
                        .onChange(of: newWord) { model.error = nil }
                    Button("Добавить", action: add)
                        .disabled(UserWords.normalizedEntry(newWord).isEmpty)
                }
                if editing == nil, let error = model.error {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            } footer: {
                Text("Пишите так, как должно стоять в тексте: «ВКонтакте», «iPhone», «добрый вечер», email. В клавиатуре слово добавляется так: нажмите его в кавычках в строке подсказок, затем «+ … в мои слова».")
            }

            Section {
                let rows = filtered(model.ownRows)
                if rows.isEmpty {
                    Text(query.isEmpty ? "Пока пусто" : "Ничего не найдено").foregroundStyle(.secondary)
                }
                ForEach(rows) { row in
                    Button {
                        model.error = nil
                        editing = row
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.surface).foregroundStyle(Color.primary)
                            Text(row.details).font(.caption).foregroundStyle(Color.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .deleteSwipe {
                        deleting = row
                        askDelete = true
                    }
                }
            } header: {
                Text("Мои слова: \(model.ownRows.count)")
            } footer: {
                Text("Эти слова подставляются первыми: наберите начало - и слово уже в подсказках, раньше словарных. Сами они не забываются; изменить - нажмите на слово, удалить - смахните влево.")
            }
        }
        .searchable(text: $query, prompt: "Найти")
        .navigationTitle("Мои слова")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { row in EditWordSheet(row: row, model: model) }
        .deleteWordAlert(deleting, isPresented: $askDelete,
                         message: "Слово уйдёт из «Моих слов», клавиатура перестанет подставлять его первым. Это нельзя отменить.") { row in
            model.remove([row])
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

    private func add() {
        if model.add(newWord) { newWord = "" }
    }
}

/// «Изменить слово»: поле с прежним написанием, «Отмена» вверху, «Сохранить» внизу, как в окнах переноса.
private struct EditWordSheet: View {
    let row: UserWordsModel.Row
    @ObservedObject var model: UserWordsModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Слово, фраза или email", text: $text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focused)
                        .onSubmit(save)
                        .onChange(of: text) { model.error = nil }
                } footer: {
                    if let error = model.error {
                        Text(error).foregroundStyle(.red)
                    } else {
                        Text("Пишите так, как должно стоять в тексте: «ВКонтакте», «iPhone», «добрый вечер», email.")
                    }
                }
            }
            .navigationTitle("Изменить слово")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") {
                        model.error = nil
                        dismiss()
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                BottomButton(title: "Сохранить", enabled: !UserWords.normalizedEntry(text).isEmpty, action: save)
            }
        }
        .onAppear {
            text = row.surface
            focused = true
        }
    }

    private func save() {
        if model.edit(row, to: text) { dismiss() }
    }
}

/// «Выученные слова»: что клавиатура собрала сама, по языкам; удалить, очистить.
struct LearnedWordsView: View {
    @StateObject private var model = UserWordsModel()
    @State private var query = ""
    @State private var confirmClear = false
    @State private var deleting: UserWordsModel.Row?
    @State private var askDelete = false
    @Environment(\.scenePhase) private var scenePhase
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        List {
            Section {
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
                    .deleteSwipe {
                        deleting = row
                        askDelete = true
                    }
                }
            } header: {
                Text("Слова: \(model.learnedRows.count)")
            } footer: {
                Text("Слова из словаря клавиатуры, которые вы набираете, в словарном написании: опечатки сюда не попадают. Частые поднимаются в подсказках и свайпе, сверху - самые частые. Слово, которым долго не пользуются, теряет вес вдвое за месяц и через несколько месяцев забывается. Удалить - смахнуть влево.")
            }

            if !model.learnedRows.isEmpty {
                Section {
                    Button("Очистить выученные слова", role: .destructive) { confirmClear = true }
                } footer: {
                    Text("Удаляет слова этого языка, собранные клавиатурой. «Мои слова» остаются.")
                }
            }
        }
        .searchable(text: $query, prompt: "Найти")
        .navigationTitle("Выученные слова")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Удалить слова этого языка, собранные клавиатурой?", isPresented: $confirmClear,
                            titleVisibility: .visible) {
            Button("Очистить", role: .destructive) { model.clear() }
        }
        .deleteWordAlert(deleting, isPresented: $askDelete,
                         message: "Клавиатура забудет, сколько раз вы его набирали. Это нельзя отменить.") { row in
            model.remove([row])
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

private extension View {
    /// Смахнуть строку влево, в том числе до края: слово не удаляется сразу, сначала вопрос (deleteWordAlert).
    func deleteSwipe(_ ask: @escaping () -> Void) -> some View {
        swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button("Удалить", action: ask).tint(.red)
        }
    }

    /// Вопрос перед удалением слова: «Удалить «…»?», пояснение, красная «Удалить» и «Отмена».
    func deleteWordAlert(_ row: UserWordsModel.Row?, isPresented: Binding<Bool>, message: String,
                         delete: @escaping (UserWordsModel.Row) -> Void) -> some View {
        let title = "Удалить «\(row?.surface ?? "")»?"
        return alert(title, isPresented: isPresented, presenting: row) { row in
            Button("Удалить", role: .destructive) { delete(row) }
            Button("Отмена", role: .cancel) {}
        } message: { _ in
            Text(message)
        }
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
        /// Счёт на сейчас: при правке слова переходит к новому написанию.
        let count: Double
    }

    /// Язык списка «Выученных слов».
    @Published var language = "ru" {
        didSet { if language != oldValue { rebuild() } }
    }
    @Published var learning = true {
        didSet { if learning != oldValue, !reading { saveSettings() } }
    }
    /// «Нецензурные слова»: клавиатура отдаёт их движку, пока включено (по умолчанию включено).
    @Published var profanity = true {
        didSet { if profanity != oldValue, !reading { saveSettings() } }
    }
    /// «Мои слова» обоих языков, по алфавиту.
    @Published private(set) var ownRows: [Row] = []
    /// Выученные слова выбранного языка, частые первыми.
    @Published private(set) var learnedRows: [Row] = []
    @Published private(set) var status = ""
    /// Клавиатура хоть раз записала базу в общую папку или открылась с полным доступом (KeyboardSetup):
    /// тогда кнопка «Открыть настройки» не нужна.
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
        let settings = UserWordsFiles.readSettings(folder)
        learning = settings.learning
        profanity = settings.profanity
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

    static let entryError = "Нужно от 2 до 64 знаков: буквы (только русские или только латинские), цифры, пробел, @ . _ - + ' &."

    /// Добавить в «Мои слова» (в базу того языка, чьи у записи буквы). false - запись не подходит, причина в error.
    @discardableResult
    func add(_ raw: String) -> Bool {
        let text = UserWords.normalizedEntry(raw)
        guard UserWords.isEntry(text), let wordLanguage = UserWords.language(of: text) else {
            error = Self.entryError
            return false
        }
        if ownRows.contains(where: { $0.key == text.lowercased() && $0.surface == text }) {
            error = "«\(text)» уже в моих словах."
            return false
        }
        error = nil
        write([(kind: .add, word: text, count: nil)], language: wordLanguage)
        return true
    }

    /// Изменить своё слово: прежнее удаляется, новое добавляется (язык может смениться), счёт переходит к новому.
    /// false - запись не подходит или такое слово уже есть, причина в error.
    @discardableResult
    func edit(_ row: Row, to raw: String) -> Bool {
        let text = UserWords.normalizedEntry(raw)
        guard UserWords.isEntry(text), let newLanguage = UserWords.language(of: text) else {
            error = Self.entryError
            return false
        }
        let key = text.lowercased()
        let sameKey = key == row.key && newLanguage == row.language
        if sameKey, text == row.surface {
            error = nil
            return true
        }
        if !sameKey, ownRows.contains(where: { $0.key == key && $0.language == newLanguage }) {
            error = "«\(text)» уже в моих словах."
            return false
        }
        error = nil
        if sameKey {
            write([(kind: .add, word: text, count: nil)], language: newLanguage)  // другое написание того же слова
        } else {
            let carried = row.count > 0 ? row.count : nil
            if newLanguage == row.language {
                write([(kind: .remove, word: row.key, count: nil), (kind: .add, word: text, count: carried)], language: newLanguage)
            } else {
                write([(kind: .remove, word: row.key, count: nil)], language: row.language)
                write([(kind: .add, word: text, count: carried)], language: newLanguage)
            }
        }
        return true
    }

    func remove(_ rows: [Row]) {
        for language in UserWords.languages {
            let keys = rows.filter { $0.language == language }.map(\.key)
            if !keys.isEmpty { write(keys.map { (kind: .remove, word: $0, count: nil) }, language: language) }
        }
    }

    /// Очистить выученные слова выбранного языка («Мои слова» остаются).
    func clear() {
        write([(kind: .clear, word: "", count: nil)], language: language)
    }

    // MARK: - Файлы

    /// Дописать правки в файл правок языка (UserWordsFiles.appendEdits).
    private func write(_ new: [(kind: UserWordEdit.Kind, word: String, count: Double?)], language: String) {
        guard let folder else {
            error = "Общая папка недоступна: правка не сохранится."
            return
        }
        do {
            edits[language] = try UserWordsFiles.appendEdits(new, language: language, folder: folder)
            dates = currentDates()
            rebuild()
        } catch {
            self.error = "Не удалось сохранить: \(error.localizedDescription)"
        }
    }

    private func saveSettings() {
        guard let folder else { return }
        do {
            var settings = UserWordsFiles.readSettings(folder)  // ряд цифр над буквами - как был
            settings.learning = learning
            settings.profanity = profanity
            try UserWordsFiles.writeSettings(settings, folder)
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
            list.applyPending(import: imports[language], edits: edits[language] ?? [])
            for (key, word) in list.words where word.isOwn {
                own.append(Row(key: key, language: language, surface: word.surface, details: Self.details(word), count: word.count(at: now)))
            }
            guard language == self.language else { continue }
            let learned = list.words.filter { !$0.value.isOwn && $0.value.count > 0 }
                .sorted { a, b in
                    let fa = a.value.frequency(at: now), fb = b.value.frequency(at: now)
                    return fa != fb ? fa > fb : a.key < b.key
                }
            learnedRows = learned.map { Row(key: $0.key, language: language, surface: $0.value.surface, details: Self.details($0.value), count: $0.value.count(at: now)) }
        }
        ownRows = own.sorted { $0.surface.localizedCaseInsensitiveCompare($1.surface) == .orderedAscending }
        let saved = lists.values.map(\.saved).max() ?? 0
        let fullAccess = KeyboardSetup.hadFullAccess
        connected = saved > 0 || fullAccess
        status = Self.status(saved: saved, fullAccess: fullAccess, learning: learning)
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

    private static func status(saved: TimeInterval, fullAccess: Bool, learning: Bool) -> String {
        var parts: [String] = []
        if saved > 0 {
            let date = Date(timeIntervalSinceReferenceDate: saved).formatted(.relative(presentation: .named))
            parts.append("Клавиатура обновила список \(date): она записывает выученное, когда закрывается.")
        } else if fullAccess {
            // полный доступ у клавиатуры есть, она просто ещё не запомнила ни одного слова
            parts.append("Выученных слов пока нет: клавиатура запоминает набранные слова и записывает их сюда, когда закрывается.")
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
