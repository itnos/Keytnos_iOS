import SwiftUI
import UniformTypeIdentifiers

/// «Перенос и очистка данных»: выгрузить в файл то, что накопилось в клавиатуре, загрузить из файла и очистить -
/// всё сразу или по частям (свои слова, выученные слова, история смайликов, настройки). Каждое действие идёт
/// в своём окне по шагам: галочками выбрать, что взять, нажать кнопку внизу, в конце окно говорит, что сделано.
/// Формат файла и правила загрузки - Shared/UserDataBackup.swift.
struct BackupView: View {
    @StateObject private var model = BackupModel()
    @State private var exporting = false
    @State private var clearing = false
    @State private var choosingFile = false
    @State private var picked: PickedBackup?
    @State private var readError: String?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        List {
            Section {
                ActionRow(title: "Выгрузить в файл", subtitle: "Сохранить слова, историю смайликов и настройки в файл",
                          systemImage: "square.and.arrow.up") { exporting = true }
                ActionRow(title: "Загрузить из файла", subtitle: "Вернуть данные из файла, например на новом телефоне",
                          systemImage: "square.and.arrow.down") { choosingFile = true }
            } footer: {
                Text("Чтобы перенести данные на другой телефон или в новую версию приложения, выгрузите их здесь в файл, а потом загрузите этот файл в Keytnos там.")
            }

            Section {
                ActionRow(title: "Очистить данные", subtitle: "Удалить свои или выученные слова, историю смайликов",
                          systemImage: "trash", role: .destructive) { clearing = true }
            }

            if let problem = model.problem {
                Section {
                    Text(problem).font(.footnote).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("Перенос и очистка данных")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $exporting) { ExportSheet(model: model) }
        .sheet(isPresented: $clearing) { ClearSheet(model: model) }
        .sheet(item: $picked) { ImportSheet(model: model, file: $0) }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url):
                do {
                    picked = PickedBackup(name: url.lastPathComponent, backup: try BackupModel.read(url))
                } catch {
                    readError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            case .failure(let failure):
                if (failure as? CocoaError)?.code != .userCancelled { readError = failure.localizedDescription }
            }
        }
        .alert("Файл не открылся", isPresented: Binding(get: { readError != nil }, set: { if !$0 { readError = nil } })) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text(readError ?? "")
        }
        .onAppear { model.reload() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.reload() }
        }
    }
}

/// Файл, выбранный для загрузки.
struct PickedBackup: Identifiable {
    let id = UUID()
    let name: String
    let backup: UserDataBackup
}

// MARK: - Окна

/// Выгрузка: галочки → «Сохранить в файл» (окно «Файлов») → «Файл сохранён».
private struct ExportSheet: View {
    @ObservedObject var model: BackupModel
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<BackupModel.Part> = []
    @State private var document: BackupDocument?
    @State private var fileName = "Keytnos"
    @State private var showSaver = false
    @State private var savedName: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if let savedName {
                    DoneView(title: "Файл сохранён", lines: [
                        "«\(savedName)»",
                        "Чтобы вернуть данные, на этом или другом телефоне откройте Keytnos → «Перенос и очистка данных» → «Загрузить из файла».",
                    ])
                } else {
                    List {
                        PartsChecklist(header: "Что выгрузить", footer: exportFooter, parts: BackupModel.Part.allCases,
                                       detail: { BackupModel.detail(of: $0, in: model.current) }, selection: $selection)
                        if let error {
                            Section { Text(error).foregroundStyle(.red) }
                        }
                    }
                }
            }
            .navigationTitle("Выгрузка")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if savedName == nil {
                    ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if savedName == nil {
                    BottomButton(title: "Сохранить в файл", enabled: !selection.isEmpty) { save() }
                } else {
                    BottomButton(title: "Готово") { dismiss() }
                }
            }
        }
        .fileExporter(isPresented: $showSaver, document: document, contentType: .json, defaultFilename: fileName) { result in
            switch result {
            case .success(let url):
                savedName = url.lastPathComponent
            case .failure(let failure):
                if (failure as? CocoaError)?.code != .userCancelled { error = failure.localizedDescription }
            }
        }
        .onAppear {
            model.reload()
            selection = Set(BackupModel.Part.allCases.filter { BackupModel.detail(of: $0, in: model.current) != nil })
        }
    }

    private var exportFooter: String {
        var text = "Файл можно сохранить в «Файлах», например в папку «На iPhone», или сразу отправить себе."
        if !model.emojiShared {
            text += " История смайликов появится здесь, когда клавиатура откроется с полным доступом."
        }
        return text
    }

    private func save() {
        do {
            let file = try model.exportDocument(selection)
            document = file.document
            fileName = file.name
            error = nil
            showSaver = true
        } catch {
            self.error = "Не удалось собрать файл: \(error.localizedDescription)"
        }
    }
}

/// Загрузка: файл уже выбран; что в нём - галочками → «Загрузить» → «Данные загружены».
private struct ImportSheet: View {
    @ObservedObject var model: BackupModel
    let file: PickedBackup
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<BackupModel.Part> = []
    @State private var done: [String]?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if let done {
                    DoneView(title: "Данные загружены",
                             lines: done + ["Клавиатура подхватит их, когда откроется в следующий раз."])
                } else {
                    List {
                        Section {
                            LabeledContent("Файл", value: file.name)
                            LabeledContent("Выгружен", value: file.backup.created.formatted(date: .long, time: .shortened))
                        }
                        PartsChecklist(header: "Что загрузить",
                                       footer: "Слова из файла добавятся к тем, что уже есть. Если загрузить тот же файл ещё раз, ничего не удвоится.",
                                       parts: BackupModel.Part.allCases,
                                       detail: { BackupModel.detail(of: $0, in: file.backup) }, selection: $selection)
                        if let error {
                            Section { Text(error).foregroundStyle(.red) }
                        }
                    }
                }
            }
            .navigationTitle("Загрузка")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if done == nil {
                    ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if done == nil {
                    BottomButton(title: "Загрузить", enabled: !selection.isEmpty) {
                        do {
                            done = try model.load(selection, from: file.backup)
                        } catch {
                            self.error = "Не удалось загрузить: \(error.localizedDescription)"
                        }
                    }
                } else {
                    BottomButton(title: "Готово") { dismiss() }
                }
            }
        }
        .onAppear {
            selection = Set(BackupModel.Part.allCases.filter { BackupModel.detail(of: $0, in: file.backup) != nil })
        }
    }
}

/// Очистка: галочки (сначала ни одной) → «Удалить» → подтверждение → «Данные удалены».
private struct ClearSheet: View {
    @ObservedObject var model: BackupModel
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<BackupModel.Part> = []
    @State private var confirming = false
    @State private var done: [String]?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if let done {
                    DoneView(title: "Данные удалены",
                             lines: done + ["Клавиатура забудет их, когда откроется в следующий раз."])
                } else {
                    List {
                        PartsChecklist(header: "Что удалить",
                                       footer: "Удалённое не вернуть. Чтобы данные остались у вас, сначала выгрузите их в файл.",
                                       parts: BackupModel.Part.clearable,
                                       detail: { BackupModel.detail(of: $0, in: model.current) }, selection: $selection)
                        if let error {
                            Section { Text(error).foregroundStyle(.red) }
                        }
                    }
                }
            }
            .navigationTitle("Очистка")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if done == nil {
                    ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if done == nil {
                    BottomButton(title: "Удалить", role: .destructive, enabled: !selection.isEmpty) { confirming = true }
                        .confirmationDialog("Удалить выбранные данные? Это нельзя отменить.", isPresented: $confirming,
                                            titleVisibility: .visible) {
                            Button("Удалить", role: .destructive) {
                                do {
                                    done = try model.clear(selection)
                                } catch {
                                    self.error = "Не удалось удалить: \(error.localizedDescription)"
                                }
                            }
                        }
                } else {
                    BottomButton(title: "Готово") { dismiss() }
                }
            }
        }
        .onAppear { model.reload() }
    }
}

// MARK: - Части окон

/// Строка-действие: значок, название и пояснение мелко.
private struct ActionRow: View {
    let title: String
    let subtitle: String
    let systemImage: String
    var role: ButtonRole?
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            HStack(spacing: 14) {
                Image(systemName: systemImage)
                    .font(.title3)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(Color.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

/// Галочки «что взять»: строка «Все данные» и по строке на часть. Части без данных серые, их не выбрать.
private struct PartsChecklist: View {
    let header: String
    let footer: String
    let parts: [BackupModel.Part]
    /// Сколько данных у части; nil - нет.
    let detail: (BackupModel.Part) -> String?
    @Binding var selection: Set<BackupModel.Part>

    private var available: [BackupModel.Part] { parts.filter { detail($0) != nil } }
    private var allSelected: Bool { !available.isEmpty && available.allSatisfy(selection.contains) }

    var body: some View {
        Section {
            CheckRow(title: "Все данные", detail: nil, checked: allSelected, enabled: !available.isEmpty) {
                selection = allSelected ? [] : Set(available)
            }
        }
        Section {
            ForEach(parts) { part in
                let info = detail(part)
                CheckRow(title: part.title, detail: info ?? "нет", checked: selection.contains(part), enabled: info != nil) {
                    if selection.contains(part) {
                        selection.remove(part)
                    } else {
                        selection.insert(part)
                    }
                }
            }
        } header: {
            Text(header)
        } footer: {
            Text(footer)
        }
    }
}

/// Строка с галочкой-кружком слева.
private struct CheckRow: View {
    let title: String
    let detail: String?
    let checked: Bool
    let enabled: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 12) {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(checked ? Color.accentColor : Color.secondary)
                // количество справа; длинное («обучение включено, нецензурные слова включены») - под названием
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Text(title)
                            .foregroundStyle(Color.primary)
                        Spacer(minLength: 12)
                        if let detail {
                            Text(detail)
                                .foregroundStyle(Color.secondary)
                                .lineLimit(1)
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .foregroundStyle(Color.primary)
                        if let detail {
                            Text(detail)
                                .font(.subheadline)
                                .foregroundStyle(Color.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.4)
        }
        .disabled(!enabled)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}

/// Главная кнопка окна внизу во всю ширину (окна переноса и «Изменить слово»).
struct BottomButton: View {
    let title: String
    var role: ButtonRole?
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(role == .destructive ? .red : nil)
        .disabled(!enabled)
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
    }
}

/// Последний шаг окна: что сделано.
private struct DoneView: View {
    let title: String
    let lines: [String]

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 64))
                .foregroundStyle(.green)
            Text(title)
                .font(.title2.bold())
            ForEach(lines, id: \.self) { line in
                Text(line)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Файл для «Файлов»: JSON как есть.
struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

// MARK: - Данные

@MainActor
final class BackupModel: ObservableObject {
    enum Part: String, CaseIterable, Identifiable {
        case own, learned, emoji, settings

        var id: String { rawValue }

        /// Что можно очистить: настройки не удаляются.
        static let clearable: [Part] = [.own, .learned, .emoji]

        var title: String {
            switch self {
            case .own: return "Мои слова"
            case .learned: return "Выученные слова"
            case .emoji: return "История смайликов"
            case .settings: return "Настройки"
            }
        }

        /// Часть имени файла.
        var fileName: String {
            switch self {
            case .own: return "мои слова"
            case .learned: return "выученные слова"
            case .emoji: return "смайлики"
            case .settings: return "настройки"
            }
        }
    }

    enum BackupError: LocalizedError {
        case noFolder
        case emptyFile

        var errorDescription: String? {
            switch self {
            case .noFolder: return "Общая папка клавиатуры и приложения недоступна: у сборки нет нужного права (App Group)."
            case .emptyFile: return "В этом файле нет данных для загрузки."
            }
        }
    }

    /// Всё, что есть сейчас: базы клавиатуры вместе с правками и загрузками, которые она ещё не внесла.
    @Published private(set) var current = UserDataBackup()
    /// Клавиатура положила в общую папку копию истории смайликов.
    @Published private(set) var emojiShared = false
    @Published private(set) var problem: String?

    private var folder: URL? { UserWordsFiles.sharedFolder }

    /// Сколько данных у части, для строки с галочкой; nil - данных нет.
    static func detail(of part: Part, in backup: UserDataBackup) -> String? {
        switch part {
        case .own: return words(backup.ownWords?.count ?? 0)
        case .learned: return words(backup.learnedWords?.count ?? 0)
        case .emoji:
            let n = backup.emoji?.count ?? 0
            return n == 0 ? nil : plural(n, "смайлик", "смайлика", "смайликов")
        case .settings:
            return backup.settings?.text
        }
    }

    func reload() {
        guard let folder else {
            current = UserDataBackup()
            problem = BackupError.noFolder.errorDescription
            return
        }
        problem = nil
        var backup = UserDataBackup()
        backup.app = Self.appVersion
        var own: [UserDataBackup.Word] = []
        var learned: [UserDataBackup.Word] = []
        for language in UserWords.languages {
            let pending = UserWordsFiles.pending(folder, language)
            var list = pending.base
            list.applyPending(import: pending.imported, edits: pending.edits)
            for key in list.words.keys.sorted() {
                guard let w = list.words[key] else { continue }
                let word = UserDataBackup.Word(language: language, word: w.surface, count: w.count, time: w.time,
                                               manual: w.manual ? true : nil, confirmed: w.confirmed ? true : nil)
                if w.isOwn {
                    own.append(word)
                } else if w.count > 0 {
                    learned.append(word)
                }
            }
        }
        backup.ownWords = own
        backup.learnedWords = learned
        let mirror = UserWordsFiles.read(UserWordsFiles.emoji(folder)).map(EmojiHistoryFile.init(text:))
        emojiShared = mirror != nil
        var emoji = mirror ?? EmojiHistoryFile()
        if let pending = UserWordsFiles.read(UserWordsFiles.emojiImport(folder)).map(EmojiHistoryFile.init(text:)),
           pending.importTime > emoji.importTime {
            // загрузку или очистку клавиатура ещё не внесла: показываем, как будет
            if pending.replaces { emoji = EmojiHistoryFile() }
            emoji.merge(pending)
        }
        backup.emoji = emoji.items
            .map { UserDataBackup.Emoji(emoji: $0.key, count: $0.value.count, time: $0.value.time) }
            .sorted { $0.emoji < $1.emoji }
        let settings = UserWordsFiles.readSettings(folder)
        backup.settings = UserDataBackup.Settings(learning: settings.learning, profanity: settings.profanity,
                                                  numberRow: settings.numberRow, extraSymbols: settings.extraSymbols,
                                                  sound: settings.sound, haptics: settings.haptics,
                                                  hapticStrength: settings.hapticStrength)
        current = backup
    }

    /// Файл с выбранными частями и имя для него.
    func exportDocument(_ parts: Set<Part>) throws -> (document: BackupDocument, name: String) {
        reload()
        var backup = current
        backup.created = Date()
        if !parts.contains(.own) { backup.ownWords = nil }
        if !parts.contains(.learned) { backup.learnedWords = nil }
        if !parts.contains(.emoji) { backup.emoji = nil }
        if !parts.contains(.settings) { backup.settings = nil }
        let available = Set(Part.allCases.filter { Self.detail(of: $0, in: current) != nil })
        var name = "Keytnos " + Date().formatted(.iso8601.year().month().day())
        if !available.isSubset(of: parts) {
            name += " " + Part.allCases.filter(parts.contains).map(\.fileName).joined(separator: ", ")
        }
        return (BackupDocument(data: try backup.encoded()), name)
    }

    /// Прочитать выбранный файл.
    static func read(_ url: URL) throws -> UserDataBackup {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let backup = try UserDataBackup.decode(Data(contentsOf: url))
        guard Part.allCases.contains(where: { detail(of: $0, in: backup) != nil }) else { throw BackupError.emptyFile }
        return backup
    }

    /// Загрузить выбранные части файла: слова и смайлики - в файлы загрузки (их внесёт клавиатура), настройки - сразу.
    /// Возвращает, что загружено, по строке на часть.
    func load(_ parts: Set<Part>, from file: UserDataBackup) throws -> [String] {
        guard let folder else { throw BackupError.noFolder }
        var done: [String] = []
        let words = (parts.contains(.own) ? file.ownWords ?? [] : []) + (parts.contains(.learned) ? file.learnedWords ?? [] : [])
        for language in UserWords.languages where !words.isEmpty {
            let incoming = UserDataBackup.wordList(words, language: language)
            guard !incoming.words.isEmpty else { continue }
            let (base, edits, imported) = UserWordsFiles.pending(folder, language)
            var pending = UserWordList()
            if let imported {
                // прежняя загрузка ещё не внесена: правки после неё (удалил, очистил) применяем к ней сразу,
                // потому что новая загрузка встанет после всех правок
                pending = imported
                pending.apply(edits.filter { $0.time >= imported.appliedImport }, addsWords: false)
            }
            pending.mergeImported(incoming)
            pending.appliedImport = max(UserWords.now, base.appliedImport + 1, pending.appliedImport + 1,
                                        (edits.map(\.time).max() ?? 0) + 1)
            try UserWordsFiles.write(pending.text, to: UserWordsFiles.importFile(folder, language))
        }
        for part in [Part.own, .learned] where parts.contains(part) {
            let n = (part == .own ? file.ownWords : file.learnedWords)?.count ?? 0
            if n > 0 { done.append("\(part.title): \(n)") }
        }
        if parts.contains(.emoji), let items = file.emoji, !items.isEmpty {
            let url = UserWordsFiles.emojiImport(folder)
            let mirror = UserWordsFiles.read(UserWordsFiles.emoji(folder)).map(EmojiHistoryFile.init(text:))
            var pending = UserWordsFiles.read(url).map(EmojiHistoryFile.init(text:)) ?? EmojiHistoryFile()
            if let mirror, pending.importTime <= mirror.importTime { pending = EmojiHistoryFile() }  // прежнюю уже внесли
            var incoming = EmojiHistoryFile()
            for item in items { incoming.items[item.emoji] = EmojiHistoryFile.Item(count: item.count, time: item.time) }
            pending.merge(incoming)
            pending.importTime = max(UserWords.now, pending.importTime + 1, (mirror?.importTime ?? 0) + 1)
            try UserWordsFiles.write(pending.text, to: url)
            done.append("\(Part.emoji.title): \(items.count)")
        }
        if parts.contains(.settings), let incoming = file.settings {
            var settings = UserWordsFiles.readSettings(folder)
            settings.learning = incoming.learning
            if let profanity = incoming.profanity { settings.profanity = profanity }  // нет в файле - не трогать
            if let numberRow = incoming.numberRow { settings.numberRow = numberRow }
            if let extraSymbols = incoming.extraSymbols { settings.extraSymbols = extraSymbols }
            if let sound = incoming.sound { settings.sound = sound }
            if let haptics = incoming.haptics { settings.haptics = haptics }
            if let hapticStrength = incoming.hapticStrength { settings.hapticStrength = hapticStrength }
            try UserWordsFiles.writeSettings(settings, folder)
            done.append("Настройки: " + incoming.text)
        }
        reload()
        return done
    }

    /// Удалить выбранные части: свои слова - по одному, выученные - очисткой, историю смайликов - пустой заменой.
    /// Внесёт клавиатура, когда откроется. Возвращает, что удалено, по строке на часть.
    func clear(_ parts: Set<Part>) throws -> [String] {
        guard let folder else { throw BackupError.noFolder }
        reload()
        var done: [String] = []
        if parts.contains(.own) {
            let own = current.ownWords ?? []
            for language in UserWords.languages {
                let keys = own.filter { $0.language == language }.map { $0.word.lowercased() }
                guard !keys.isEmpty else { continue }
                try UserWordsFiles.appendEdits(keys.map { (kind: .remove, word: $0, count: nil) }, language: language, folder: folder)
            }
            done.append("\(Part.own.title): \(own.count)")
        }
        if parts.contains(.learned) {
            for language in UserWords.languages {
                try UserWordsFiles.appendEdits([(kind: .clear, word: "", count: nil)], language: language, folder: folder)
            }
            done.append("\(Part.learned.title): \(current.learnedWords?.count ?? 0)")
        }
        if parts.contains(.emoji) {
            let url = UserWordsFiles.emojiImport(folder)
            let mirror = UserWordsFiles.read(UserWordsFiles.emoji(folder)).map(EmojiHistoryFile.init(text:))
            let previous = UserWordsFiles.read(url).map(EmojiHistoryFile.init(text:))
            var pending = EmojiHistoryFile()
            pending.replaces = true
            pending.importTime = max(UserWords.now, (previous?.importTime ?? 0) + 1, (mirror?.importTime ?? 0) + 1)
            try UserWordsFiles.write(pending.text, to: url)
            done.append("\(Part.emoji.title): \(current.emoji?.count ?? 0)")
        }
        reload()
        return done
    }

    private static func words(_ n: Int) -> String? {
        n == 0 ? nil : plural(n, "слово", "слова", "слов")
    }

    /// «1 слово», «2 слова», «5 слов».
    private static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let n10 = n % 10, n100 = n % 100
        let word = n10 == 1 && n100 != 11 ? one : (2...4).contains(n10) && !(12...14).contains(n100) ? few : many
        return "\(n) \(word)"
    }

    private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}

#Preview {
    NavigationStack { BackupView() }
}
