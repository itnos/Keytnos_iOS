import UIKit

/// Что сейчас на месте клавиатуры: обычные клавиши, панель смайликов или поиск смайликов над клавишами.
enum EmojiMode {
    case closed, panel, search
}

/// Что панели смайликов нужно от клавиатуры (KeyboardViewController).
protocol EmojiHost: AnyObject {
    var emojiLanguage: KeyboardLanguage { get }
    /// Смайлик в поле (через TextInput: по очереди с недораспознанными словами свайпа).
    func emojiInsert(_ emoji: String)
    /// «Стереть» в панели - как клавиша «стереть».
    func emojiDeleteBackward()
    /// Режим сменился: клавиатура прячет или показывает строку подсказок и клавиши и меняет высоту.
    func emojiModeDidChange(_ mode: EmojiMode)
}

/// Панель смайликов: значок смайлика справа в строке
/// подсказок открывает её на месте строки и клавиш. Внизу «АБВ» и вкладки разделов, справа «стереть»,
/// сверху «Поиск» и крестик. По умолчанию открыта история: чаще выбираемые - слева сверху (EmojiHistory).
/// Поиск: поле и ряд найденного встают над обычными клавишами, нажатия и свайп идут в запрос, а не в поле.
final class EmojiController {
    let panel = EmojiPanelView()
    let search = EmojiSearchView()
    private(set) var mode: EmojiMode = .closed
    private weak var host: EmojiHost?
    private var catalog: EmojiCatalog?
    private let history: EmojiHistory
    private var query = ""

    init(host: EmojiHost, history: EmojiHistory) {
        self.host = host
        self.history = history
    }

    var isOpen: Bool { mode != .closed }
    var isSearching: Bool { mode == .search }

    /// Панель - на всю клавиатуру (строка подсказок и клавиши), поиск - на место строки подсказок
    /// (её высоту клавиатура на время поиска увеличивает до EmojiSearchView.height).
    /// Обе - под клавишами: окошко над нажатой буквой рисуется поверх ряда найденного.
    func install(in root: UIView, bar: UIView, keys: UIView) {
        for view in [panel, search] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.isHidden = true
            root.insertSubview(view, belowSubview: keys)
        }
        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: root.topAnchor),
            panel.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            panel.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            search.topAnchor.constraint(equalTo: bar.topAnchor),
            search.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            search.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            search.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
        ])
        panel.onPick = { [weak self] emoji in self?.pick(emoji) }
        panel.onClose = { [weak self] in self?.close() }
        panel.onSearch = { [weak self] in self?.startSearch() }
        panel.onDelete = { [weak self] in self?.host?.emojiDeleteBackward() }
        search.onPick = { [weak self] emoji in self?.pick(emoji) }
        search.onCancel = { [weak self] in self?.endSearch() }
    }

    func setTheme(dark: Bool) {
        let theme = EmojiTheme.make(dark: dark)
        panel.theme = theme
        search.theme = theme
    }

    func setCompact(_ compact: Bool) {
        panel.compact = compact
        search.compact = compact
    }

    // MARK: - Панель

    /// Значок смайлика в строке подсказок: панель на истории.
    func open() {
        guard mode == .closed else { return }
        if catalog == nil { catalog = EmojiCatalog.load() }
        guard let catalog else { return }
        panel.lettersTitle = host?.emojiLanguage.lettersPageLabel ?? "АБВ"
        panel.show(history: history.top().filter(catalog.contains), sections: catalog.sections)
        setMode(.panel)
    }

    /// «АБВ» или крестик: обратно к буквам.
    func close() {
        guard mode != .closed else { return }
        panel.stopRepeating()
        setMode(.closed)
    }

    /// Клавиатура спрятана (другое приложение, другое поле): в следующий раз - буквы.
    func keyboardWillDisappear() {
        close()
    }

    func memoryWarning() {
        catalog?.releaseSearchIndex()
    }

    private func pick(_ emoji: String) {
        host?.emojiInsert(emoji)
        history.record(emoji)
    }

    private func setMode(_ newMode: EmojiMode) {
        mode = newMode
        panel.isHidden = newMode != .panel
        search.isHidden = newMode != .search
        host?.emojiModeDidChange(newMode)
    }

    // MARK: - Поиск

    private func startSearch() {
        guard mode == .panel else { return }
        panel.stopRepeating()
        query = ""
        updateResults()
        setMode(.search)
    }

    /// Крестик поиска или клавиша ввода: обратно к панели.
    func endSearch() {
        guard mode == .search else { return }
        query = ""
        setMode(.panel)
    }

    /// Буква, цифра, знак или пробел с клавиш - в запрос.
    func type(_ text: String) {
        if text == " " {
            guard !query.isEmpty, !query.hasSuffix(" ") else { return }
        }
        query += text.lowercased()
        updateResults()
    }

    /// Слово свайпа - в запрос отдельным словом.
    func typeWord(_ word: String) {
        if !query.isEmpty, !query.hasSuffix(" ") { query += " " }
        query += word.lowercased()
        updateResults()
    }

    func deleteBackward() {
        guard !query.isEmpty else { return }
        query.removeLast()
        updateResults()
    }

    private func updateResults() {
        search.field.text = query
        guard let catalog else { return }
        if EmojiCatalog.words(query).isEmpty {
            let recent = history.top().filter(catalog.contains)
            search.show(recent, hint: "Например: сердце, улыбка, cat")
        } else {
            let history = self.history
            let found = catalog.search(query) { history.score(of: $0) }
            search.show(found, hint: "Ничего не нашлось")
        }
    }
}
