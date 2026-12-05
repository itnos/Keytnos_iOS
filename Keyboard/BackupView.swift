import SwiftUI
import UniformTypeIdentifiers

/// «Перенос данных»: выгрузить в файл то, что накопилось в клавиатуре, и загрузить обратно - всё сразу или по частям
/// (свои слова, выученные слова, история смайликов, настройки). Файл можно сохранить в «Файлах» и загрузить в Keytnos
/// на этом или другом телефоне. Формат и правила загрузки - Shared/UserDataBackup.swift.
struct BackupView: View {
    @StateObject private var model = BackupModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        List {
            Section {
                Button { model.export(nil) } label: {
                    Label("Выгрузить всё", systemImage: "square.and.arrow.up")
                }
                .disabled(!model.hasAnything)
                ForEach(BackupModel.Part.allCases) { part in
                    Button { model.export(part) } label: {
                        LabeledContent(part.title, value: model.summary(of: part, in: model.current))
                    }
                    .disabled(!model.has(part, in: model.current))
                }
            } header: {
                Text("Выгрузить в файл")
            } footer: {
                Text(model.exportFooter)
            }

            Section {
                Button { model.importing = true } label: {
                    Label("Выбрать файл", systemImage: "square.and.arrow.down")
                }
                if let picked = model.picked {
                    Text(model.pickedName)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    let parts = BackupModel.Part.allCases.filter { model.has($0, in: picked) }
                    if !parts.isEmpty {
                        Button("Загрузить всё") { model.load(parts) }
                    }
                    ForEach(parts) { part in
                        Button { model.load([part]) } label: {
                            LabeledContent(part.title, value: model.summary(of: part, in: picked))
                        }
                    }
                }
                if let message = model.message {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
                if let error = model.error {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            } header: {
                Text("Загрузить из файла")
            } footer: {
                Text("Слова из файла добавляются к тем, что уже есть; если загрузить тот же файл ещё раз, ничего не удвоится. Клавиатура подхватит загруженное, когда откроется в следующий раз.")
            }
        }
        .navigationTitle("Перенос данных")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $model.exporting, document: model.document, contentType: .json,
                      defaultFilename: model.exportName) { model.exported($0) }
        .fileImporter(isPresented: $model.importing, allowedContentTypes: [.json]) { model.pick($0) }
        .onAppear { model.reload() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.reload() }
        }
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

@MainActor
final class BackupModel: ObservableObject {
    enum Part: String, CaseIterable, Identifiable {
        case own, learned, emoji, settings

        var id: String { rawValue }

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

    /// Всё, что есть сейчас: базы клавиатуры вместе с правками и загрузками, которые она ещё не внесла.
    @Published private(set) var current = UserDataBackup()
    /// Файл, выбранный для загрузки.
    @Published private(set) var picked: UserDataBackup?
    @Published private(set) var pickedName = ""
    @Published var exporting = false
    @Published var importing = false
    @Published private(set) var document: BackupDocument?
    @Published private(set) var exportName = "Keytnos"
    @Published private(set) var message: String?
    @Published private(set) var error: String?
    /// Когда клавиатура последний раз записала слова (0 - ни разу).
    @Published private(set) var keyboardSaved: TimeInterval = 0
    /// Клавиатура положила в общую папку копию истории смайликов.
    @Published private(set) var emojiShared = false

    private var folder: URL? { UserWordsFiles.sharedFolder }

    var hasAnything: Bool { Part.allCases.contains { has($0, in: current) } }

    func has(_ part: Part, in backup: UserDataBackup) -> Bool {
        switch part {
        case .own: return !(backup.ownWords ?? []).isEmpty
        case .learned: return !(backup.learnedWords ?? []).isEmpty
        case .emoji: return !(backup.emoji ?? []).isEmpty
        case .settings: return backup.settings != nil
        }
    }

    func summary(of part: Part, in backup: UserDataBackup) -> String {
        switch part {
        case .own: return Self.count(backup.ownWords?.count ?? 0)
        case .learned: return Self.count(backup.learnedWords?.count ?? 0)
        case .emoji: return Self.count(backup.emoji?.count ?? 0)
        case .settings:
            guard let settings = backup.settings else { return "нет" }
            return settings.learning ? "обучение включено" : "обучение выключено"
        }
    }

    var exportFooter: String {
        var parts = ["Файл сохраняется в «Файлы», например в «На iPhone». Из него данные можно загрузить в Keytnos на этом или другом телефоне."]
        if keyboardSaved > 0 {
            let date = Date(timeIntervalSinceReferenceDate: keyboardSaved).formatted(.relative(presentation: .named))
            parts.append("Клавиатура записала слова \(date): она делает это, когда закрывается.")
        }
        if !emojiShared {
            parts.append("История смайликов появится здесь, когда клавиатура откроется с полным доступом.")
        }
        return parts.joined(separator: " ")
    }

    func reload() {
        guard let folder else {
            current = UserDataBackup()
            error = "Общая папка клавиатуры и приложения недоступна: у сборки нет нужного права (App Group)."
            return
        }
        var backup = UserDataBackup()
        backup.app = Self.appVersion
        var own: [UserDataBackup.Word] = []
        var learned: [UserDataBackup.Word] = []
        var saved: TimeInterval = 0
        for language in UserWords.languages {
            var list = UserWordsFiles.read(UserWordsFiles.words(folder, language)).map(UserWordList.init(text:)) ?? UserWordList()
            saved = max(saved, list.saved)
            if let imported = UserWordsFiles.read(UserWordsFiles.importFile(folder, language)).map(UserWordList.init(text:)),
               imported.appliedImport > list.appliedImport {
                list.mergeImported(imported)
            }
            list.apply(UserWordsFiles.read(UserWordsFiles.edits(folder, language)).map(UserWordEdit.parse) ?? [], addsWords: true)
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
        var emoji = UserWordsFiles.read(UserWordsFiles.emoji(folder)).map(EmojiHistoryFile.init(text:))
        emojiShared = emoji != nil
        if let pending = UserWordsFiles.read(UserWordsFiles.emojiImport(folder)).map(EmojiHistoryFile.init(text:)) {
            // загрузку клавиатура могла ещё не внести: берём её тоже, счёт - больший, поэтому без удвоения
            var merged = emoji ?? EmojiHistoryFile()
            merged.merge(pending)
            emoji = merged
        }
        backup.emoji = (emoji?.items ?? [:])
            .map { UserDataBackup.Emoji(emoji: $0.key, count: $0.value.count, time: $0.value.time) }
            .sorted { $0.emoji < $1.emoji }
        backup.settings = UserDataBackup.Settings(learning: UserWordsFiles.readLearning(folder))
        current = backup
        keyboardSaved = saved
    }

    /// Выгрузить всё (part == nil) или одну часть.
    func export(_ part: Part?) {
        reload()
        var backup = current
        backup.created = Date()
        if let part {
            if part != .own { backup.ownWords = nil }
            if part != .learned { backup.learnedWords = nil }
            if part != .emoji { backup.emoji = nil }
            if part != .settings { backup.settings = nil }
        }
        do {
            document = BackupDocument(data: try backup.encoded())
            let date = Date().formatted(.iso8601.year().month().day())
            exportName = "Keytnos" + (part.map { " \($0.fileName)" } ?? "") + " \(date)"
            message = nil
            error = nil
            exporting = true
        } catch {
            self.error = "Не удалось собрать файл: \(error.localizedDescription)"
        }
    }

    func exported(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            message = "Сохранено: \(url.lastPathComponent)"
        case .failure(let failure):
            if (failure as? CocoaError)?.code != .userCancelled { error = failure.localizedDescription }
        }
        document = nil
    }

    func pick(_ result: Result<URL, Error>) {
        message = nil
        error = nil
        switch result {
        case .success(let url):
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let backup = try UserDataBackup.decode(Data(contentsOf: url))
                picked = backup
                pickedName = url.lastPathComponent
                if !Part.allCases.contains(where: { has($0, in: backup) }) { error = "В файле нет данных для загрузки." }
            } catch {
                picked = nil
                self.error = (error as? LocalizedError)?.errorDescription ?? "Не удалось прочитать файл: \(error.localizedDescription)"
            }
        case .failure(let failure):
            if (failure as? CocoaError)?.code != .userCancelled { error = failure.localizedDescription }
        }
    }

    /// Загрузить выбранные части файла: слова и смайлики - в файлы загрузки (их внесёт клавиатура),
    /// настройки - сразу.
    func load(_ parts: [Part]) {
        guard let picked, let folder else { return }
        message = nil
        error = nil
        var done: [String] = []
        do {
            let words = (parts.contains(.own) ? picked.ownWords ?? [] : []) + (parts.contains(.learned) ? picked.learnedWords ?? [] : [])
            for language in UserWords.languages where !words.isEmpty {
                let incoming = UserDataBackup.wordList(words, language: language)
                guard !incoming.words.isEmpty else { continue }
                let url = UserWordsFiles.importFile(folder, language)
                let base = UserWordsFiles.read(UserWordsFiles.words(folder, language)).map(UserWordList.init(text:)) ?? UserWordList()
                var pending = UserWordsFiles.read(url).map(UserWordList.init(text:)) ?? UserWordList()
                if pending.appliedImport <= base.appliedImport { pending = UserWordList() }  // прежнюю клавиатура уже внесла
                pending.mergeImported(incoming)
                pending.appliedImport = max(UserWords.now, base.appliedImport + 1, pending.appliedImport + 1)
                try UserWordsFiles.write(pending.text, to: url)
            }
            if parts.contains(.own), let n = picked.ownWords?.count, n > 0 { done.append("мои слова: \(n)") }
            if parts.contains(.learned), let n = picked.learnedWords?.count, n > 0 { done.append("выученные слова: \(n)") }
            if parts.contains(.emoji), let items = picked.emoji, !items.isEmpty {
                let url = UserWordsFiles.emojiImport(folder)
                var pending = UserWordsFiles.read(url).map(EmojiHistoryFile.init(text:)) ?? EmojiHistoryFile()
                var incoming = EmojiHistoryFile()
                for item in items { incoming.items[item.emoji] = EmojiHistoryFile.Item(count: item.count, time: item.time) }
                pending.merge(incoming)
                pending.importTime = max(UserWords.now, pending.importTime + 1)
                try UserWordsFiles.write(pending.text, to: url)
                done.append("смайлики: \(items.count)")
            }
            if parts.contains(.settings), let settings = picked.settings {
                try UserWordsFiles.writeLearning(settings.learning, folder)
                done.append("настройки")
            }
        } catch {
            self.error = "Не удалось загрузить: \(error.localizedDescription)"
        }
        if !done.isEmpty {
            message = "Загружено: " + done.joined(separator: ", ") + ". Клавиатура подхватит это, когда откроется."
        }
        reload()
    }

    private static func count(_ n: Int) -> String { n == 0 ? "нет" : "\(n)" }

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
