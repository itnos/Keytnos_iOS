import UIKit

/// Цвета панели смайликов. Тёмная: поле поиска
/// #515151, круг крестика #403F41, круг под выбранной вкладкой #3E3E3E, значки вкладок #A8A8A8, «ABC» и «стереть»
/// белые; фон - системный фон клавиатуры. Светлая - те же места в цветах светлой системной клавиатуры.
struct EmojiTheme {
    let field: UIColor
    let fieldText: UIColor
    let text: UIColor
    let closeBackground: UIColor
    let selected: UIColor
    let icon: UIColor
    let pressed: UIColor
    let caret: UIColor

    static func make(dark: Bool) -> EmojiTheme {
        if dark {
            return EmojiTheme(field: rgb(81, 81, 81), fieldText: rgb(173, 173, 173), text: .white,
                              closeBackground: rgb(64, 63, 65), selected: rgb(62, 62, 62), icon: rgb(168, 168, 168),
                              pressed: rgb(64, 64, 64), caret: rgb(76, 100, 254))
        }
        return EmojiTheme(field: .white, fieldText: UIColor(white: 0, alpha: 0.45), text: .black,
                          closeBackground: UIColor(white: 0, alpha: 0.08), selected: UIColor(white: 0, alpha: 0.1),
                          icon: UIColor(white: 0, alpha: 0.5), pressed: UIColor(white: 0, alpha: 0.1), caret: .systemBlue)
    }

    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> UIColor {
        UIColor(red: r / 255, green: g / 255, blue: b / 255, alpha: 1)
    }
}

/// Значок смайлика - контурное лицо: в строке подсказок и на вкладке смайлов.
/// Рисуется сам: SF Symbol face.smiling в iOS 26 стал залитым кругом (проверено в симуляторе 05.12.2026),
/// а в iOS 17-18 он контурный.
enum EmojiIcon {
    static func smiley(size: CGFloat, lineWidth: CGFloat) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        let image = renderer.image { context in
            let cg = context.cgContext
            cg.setStrokeColor(UIColor.black.cgColor)
            cg.setFillColor(UIColor.black.cgColor)
            cg.setLineWidth(lineWidth)
            cg.setLineCap(.round)
            let r = (size - lineWidth) / 2
            let c = CGPoint(x: size / 2, y: size / 2)
            cg.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            let eyeW = size * 0.09, eyeH = size * 0.14
            for dx in [-0.17, 0.17] {
                cg.fillEllipse(in: CGRect(x: c.x + size * dx - eyeW / 2, y: c.y - size * 0.13 - eyeH / 2, width: eyeW, height: eyeH))
            }
            cg.addArc(center: CGPoint(x: c.x, y: c.y + size * 0.02), radius: size * 0.24,
                      startAngle: .pi * 0.2, endAngle: .pi * 0.8, clockwise: false)
            cg.strokePath()
        }
        return image.withRenderingMode(.alwaysTemplate)
    }
}

/// Размеры панели: портрет (клавиатура 260 pt) и альбомная ориентация (196 pt).
struct EmojiMetrics {
    let barHeight: CGFloat
    let fieldHeight: CGFloat
    let bottomHeight: CGFloat
    let columnWidth: CGFloat
    let emojiSize: CGFloat
    let circle: CGFloat

    static func make(compact: Bool) -> EmojiMetrics {
        compact
            ? EmojiMetrics(barHeight: 36, fieldHeight: 28, bottomHeight: 34, columnWidth: 40, emojiSize: 26, circle: 24)
            : EmojiMetrics(barHeight: 44, fieldHeight: 34, bottomHeight: 40, columnWidth: 42, emojiSize: 30, circle: 28)
    }
}

/// Панель смайликов на месте строки подсказок и клавиш:
/// сверху поле «Поиск» и крестик (назад к буквам), посередине сетка смайликов с прокруткой вбок - разделы идут
/// подряд, заполняются по столбцам сверху вниз; снизу «АБВ» (назад к буквам), вкладки разделов и «стереть».
/// Первый раздел - история: частые смайлики слева сверху (EmojiHistory).
final class EmojiPanelView: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    var onPick: ((String) -> Void)?
    var onClose: (() -> Void)?
    var onSearch: (() -> Void)?
    var onDelete: (() -> Void)?

    var theme = EmojiTheme.make(dark: false) {
        didSet { applyTheme() }
    }
    var compact = false {
        didSet { if compact != oldValue { metricsChanged() } }
    }
    /// Надпись кнопки возврата к буквам по языку клавиатуры: «АБВ» или «ABC».
    var lettersTitle = "АБВ" {
        didSet { abcButton.setTitle(lettersTitle, for: .normal) }
    }

    private var metrics = EmojiMetrics.make(compact: false)
    private let searchField = EmojiSearchField()
    private let closeButton = UIButton(type: .custom)
    private let layout = UICollectionViewFlowLayout()
    private lazy var grid = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private let abcButton = UIButton(type: .custom)
    private let backspaceButton = UIButton(type: .custom)
    /// Вкладки внизу: 0 - история (часы), дальше разделы EmojiSection.
    private let tabButtons: [UIButton] = (0...EmojiSection.allCases.count).map { _ in UIButton(type: .custom) }
    /// Круг под выбранной вкладкой.
    private let tabCircle = UIView()
    private var repeatTimer: Timer?

    /// Разделы сетки: история и разделы каталога.
    private var sections: [[String]] = []
    private var selectedTab = 0
    /// Где по горизонтали начинается каждый раздел сетки (nil - раздел пуст); считается после раскладки.
    private var sectionStarts: [CGFloat?]?
    private static let sectionGap: CGFloat = 22
    private static let sideInset: CGFloat = 3

    override init(frame: CGRect) {
        super.init(frame: frame)
        // касания прозрачных мест iOS клавиатуре не отдаёт: почти прозрачный фон делает панель живой целиком
        backgroundColor = UIColor(white: 1, alpha: 0.01)
        searchField.placeholder = "Поиск"
        searchField.addTarget(self, action: #selector(searchTapped), for: .touchUpInside)
        searchField.accessibilityLabel = "Поиск смайликов"
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.accessibilityLabel = "Закрыть смайлики"
        abcButton.setTitle(lettersTitle, for: .normal)
        abcButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        abcButton.accessibilityLabel = "Буквы"
        backspaceButton.addTarget(self, action: #selector(backspaceDown), for: .touchDown)
        backspaceButton.addTarget(self, action: #selector(backspaceUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        backspaceButton.accessibilityLabel = "Стереть"
        for (i, button) in tabButtons.enumerated() {
            button.tag = i
            button.addTarget(self, action: #selector(tabTapped(_:)), for: .touchUpInside)
            button.accessibilityLabel = i == 0 ? "Недавние" : EmojiSection.allCases[i - 1].title
        }
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        grid.backgroundColor = .clear
        grid.showsHorizontalScrollIndicator = false
        grid.delaysContentTouches = false  // подсветка смайлика сразу при касании
        grid.contentInset = UIEdgeInsets(top: 0, left: Self.sideInset, bottom: 0, right: Self.sideInset)
        grid.register(EmojiCell.self, forCellWithReuseIdentifier: EmojiCell.id)
        grid.dataSource = self
        grid.delegate = self
        addSubview(tabCircle)
        for view in [searchField, closeButton, grid, abcButton, backspaceButton] + tabButtons as [UIView] {
            addSubview(view)
        }
        metricsChanged()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) не используется") }

    /// Панель открыта: история и разделы каталога, сетка в начале (на истории).
    func show(history: [String], sections catalog: [[String]]) {
        sections = [history] + catalog
        sectionStarts = nil
        grid.reloadData()
        grid.layoutIfNeeded()
        grid.contentOffset = CGPoint(x: -grid.contentInset.left, y: 0)
        selectTab(history.isEmpty ? firstNonEmptyTab(from: 1) : 0)
    }

    /// Панель закрыта: «стереть» больше не повторяется.
    func stopRepeating() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    // MARK: - Раскладка

    private func metricsChanged() {
        metrics = EmojiMetrics.make(compact: compact)
        searchField.fontSize = compact ? 16 : 17
        abcButton.titleLabel?.font = .systemFont(ofSize: compact ? 16 : 17, weight: .semibold)
        let tabConfig = UIImage.SymbolConfiguration(pointSize: compact ? 15 : 17, weight: .regular)
        tabButtons[0].setImage(UIImage(systemName: "clock", withConfiguration: tabConfig), for: .normal)
        for (section, button) in zip(EmojiSection.allCases, tabButtons.dropFirst()) {
            let image = section == .smileys
                ? EmojiIcon.smiley(size: compact ? 17 : 19, lineWidth: 1.4)
                : section.symbols.lazy.compactMap { UIImage(systemName: $0, withConfiguration: tabConfig) }.first
            button.setImage(image, for: .normal)
        }
        backspaceButton.setImage(UIImage(systemName: "delete.left",
                                         withConfiguration: UIImage.SymbolConfiguration(pointSize: compact ? 18 : 20, weight: .regular)),
                                 for: .normal)
        closeButton.setImage(UIImage(systemName: "xmark",
                                     withConfiguration: UIImage.SymbolConfiguration(pointSize: compact ? 14 : 16, weight: .medium)),
                             for: .normal)
        sectionStarts = nil
        grid.reloadData()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height
        let m = metrics
        // верх: поле поиска и крестик
        let close = m.fieldHeight
        closeButton.frame = CGRect(x: w - 6 - close, y: (m.barHeight - close) / 2, width: close, height: close)
        closeButton.layer.cornerRadius = close / 2
        searchField.frame = CGRect(x: 6, y: (m.barHeight - m.fieldHeight) / 2, width: closeButton.frame.minX - 8 - 6,
                                   height: m.fieldHeight)
        // низ: «АБВ», вкладки, «стереть»
        let bottomY = h - m.bottomHeight
        let side: CGFloat = 50
        abcButton.frame = CGRect(x: 0, y: bottomY, width: side, height: m.bottomHeight)
        backspaceButton.frame = CGRect(x: w - side, y: bottomY, width: side, height: m.bottomHeight)
        let tabWidth = (w - 2 * side) / CGFloat(tabButtons.count)
        for (i, button) in tabButtons.enumerated() {
            button.frame = CGRect(x: side + CGFloat(i) * tabWidth, y: bottomY, width: tabWidth, height: m.bottomHeight)
        }
        placeTabCircle()
        // посередине сетка: целое число рядов по высоте около 34 pt
        let gridHeight = max(0, bottomY - m.barHeight)
        let rows = max(3, Int((gridHeight / 34).rounded()))
        let itemHeight = (gridHeight / CGFloat(rows)).rounded(.down)
        let frame = CGRect(x: 0, y: m.barHeight + (gridHeight - itemHeight * CGFloat(rows)) / 2, width: w,
                           height: itemHeight * CGFloat(rows))
        let itemSize = CGSize(width: m.columnWidth, height: itemHeight)
        if grid.frame != frame || layout.itemSize != itemSize {
            grid.frame = frame
            layout.itemSize = itemSize
            layout.invalidateLayout()
            sectionStarts = nil
        }
    }

    private func placeTabCircle() {
        let button = tabButtons[selectedTab]
        let d = metrics.circle
        tabCircle.frame = CGRect(x: button.frame.midX - d / 2, y: button.frame.midY - d / 2, width: d, height: d)
        tabCircle.layer.cornerRadius = d / 2
    }

    private func applyTheme() {
        searchField.theme = theme
        closeButton.backgroundColor = theme.closeBackground
        closeButton.tintColor = theme.text
        abcButton.setTitleColor(theme.text, for: .normal)
        abcButton.setTitleColor(theme.text.withAlphaComponent(0.5), for: .highlighted)
        backspaceButton.tintColor = theme.text
        tabCircle.backgroundColor = theme.selected
        updateTabColors()
        grid.reloadData()
    }

    private func updateTabColors() {
        for (i, button) in tabButtons.enumerated() {
            button.tintColor = i == selectedTab ? theme.text : theme.icon
        }
    }

    // MARK: - Вкладки

    private func selectTab(_ tab: Int) {
        guard tab != selectedTab || tabCircle.frame.isEmpty else { return }
        selectedTab = tab
        placeTabCircle()
        updateTabColors()
    }

    private func firstNonEmptyTab(from tab: Int) -> Int {
        sections.indices.dropFirst(tab).first { !sections[$0].isEmpty } ?? tab
    }

    /// Начала разделов по горизонтали (в координатах содержимого сетки).
    private func starts() -> [CGFloat?] {
        if let sectionStarts { return sectionStarts }
        grid.layoutIfNeeded()
        let result: [CGFloat?] = sections.indices.map { s in
            sections[s].isEmpty ? nil : layout.layoutAttributesForItem(at: IndexPath(item: 0, section: s))?.frame.minX
        }
        sectionStarts = result
        return result
    }

    /// Вкладка выбрана: её раздел встаёт к левому краю (без анимации).
    @objc private func tabTapped(_ sender: UIButton) {
        let tab = sender.tag
        let start = starts()[tab] ?? 0
        let maxX = max(-grid.contentInset.left, grid.contentSize.width + grid.contentInset.right - grid.bounds.width)
        let x = min(max(start - grid.contentInset.left, -grid.contentInset.left), maxX)
        grid.setContentOffset(CGPoint(x: x, y: 0), animated: false)
        selectTab(sections[tab].isEmpty ? firstNonEmptyTab(from: tab) : tab)
    }

    /// Прокрутка: выбрана вкладка раздела, который сейчас у левого края.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating else { return }
        let x = scrollView.contentOffset.x + grid.contentInset.left + metrics.columnWidth / 2
        var tab = firstNonEmptyTab(from: 0)
        for (s, start) in starts().enumerated() {
            if let start, start <= x { tab = s }
        }
        selectTab(tab)
    }

    // MARK: - Кнопки

    @objc private func searchTapped() { onSearch?() }
    @objc private func closeTapped() { onClose?() }

    /// «Стереть» срабатывает сразу при касании, держать - повтор, как у клавиши: с 0,45 с каждые 0,08 с.
    @objc private func backspaceDown() {
        onDelete?()
        repeatTimer?.invalidate()
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            self?.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                self?.onDelete?()
            }
        }
    }

    @objc private func backspaceUp() {
        stopRepeating()
    }

    // MARK: - Сетка

    func numberOfSections(in collectionView: UICollectionView) -> Int { sections.count }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        sections[section].count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: EmojiCell.id, for: indexPath) as! EmojiCell
        cell.configure(sections[indexPath.section][indexPath.item], size: metrics.emojiSize, pressed: theme.pressed)
        return cell
    }

    /// Между разделами - промежуток; у пустой истории промежутка нет.
    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        insetForSectionAt section: Int) -> UIEdgeInsets {
        let last = section == sections.count - 1
        return UIEdgeInsets(top: 0, left: 0, bottom: 0, right: sections[section].isEmpty || last ? 0 : Self.sectionGap)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        onPick?(sections[indexPath.section][indexPath.item])
    }
}

/// Ячейка сетки: смайлик по центру, при касании - скруглённая подложка.
final class EmojiCell: UICollectionViewCell {
    static let id = "emoji"
    private let label = UILabel()
    private let highlight = UIView()
    private var pressedColor: UIColor = .clear

    override init(frame: CGRect) {
        super.init(frame: frame)
        highlight.layer.cornerRadius = 8
        label.textAlignment = .center
        contentView.addSubview(highlight)
        contentView.addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) не используется") }

    func configure(_ emoji: String, size: CGFloat, pressed: UIColor) {
        if label.font.pointSize != size { label.font = .systemFont(ofSize: size) }
        label.text = emoji
        pressedColor = pressed
        accessibilityLabel = emoji
        updateHighlight()
    }

    override var isHighlighted: Bool {
        didSet { updateHighlight() }
    }

    private func updateHighlight() {
        highlight.backgroundColor = isHighlighted ? pressedColor : .clear
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = contentView.bounds
        let d = min(bounds.width, bounds.height) - 2
        highlight.frame = CGRect(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2, width: d, height: d)
    }
}

/// Поле поиска смайликов: лупа и запрос (пустой - серое «Поиск»); пока поиск открыт, за текстом мигает курсор.
/// Само поле текст не принимает: запрос набирают клавиши клавиатуры (EmojiController).
final class EmojiSearchField: UIControl {
    var text = "" {
        didSet { if text != oldValue { update() } }
    }
    var placeholder = "" {
        didSet { update() }
    }
    var isEditing = false {
        didSet { if isEditing != oldValue { update() } }
    }
    var fontSize: CGFloat = 17 {
        didSet {
            label.font = .systemFont(ofSize: fontSize)
            icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: fontSize, weight: .regular)
            setNeedsLayout()
        }
    }
    var theme = EmojiTheme.make(dark: false) {
        didSet { update() }
    }

    private let icon = UIImageView(image: UIImage(systemName: "magnifyingglass"))
    private let label = UILabel()
    private let caret = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        icon.contentMode = .center
        label.lineBreakMode = .byTruncatingHead  // длинный запрос: видно конец, где курсор
        caret.isHidden = true
        for view in [icon, label, caret] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        fontSize = 17
        update()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) не используется") }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.7 : 1 }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        let iconSize = bounds.height
        icon.frame = CGRect(x: 6, y: 0, width: iconSize, height: bounds.height)
        let x = icon.frame.maxX - 2
        let available = max(0, bounds.width - x - 14)
        let width = min(label.intrinsicContentSize.width, available)
        label.frame = CGRect(x: x, y: 0, width: width, height: bounds.height)
        let caretHeight = (fontSize * 1.25).rounded()
        caret.frame = CGRect(x: text.isEmpty ? x : label.frame.maxX + 1, y: (bounds.height - caretHeight) / 2,
                             width: 2, height: caretHeight)
    }

    private func update() {
        backgroundColor = theme.field
        icon.tintColor = theme.fieldText
        label.text = text.isEmpty ? placeholder : text
        label.textColor = text.isEmpty ? theme.fieldText : theme.text
        caret.backgroundColor = theme.caret
        caret.isHidden = !isEditing
        if isEditing {
            if caret.layer.animation(forKey: "blink") == nil {
                // курсор мигает, как у текстовых полей iOS
                let blink = CAKeyframeAnimation(keyPath: "opacity")
                blink.values = [1, 1, 0, 0]
                blink.keyTimes = [0, 0.5, 0.5, 1]
                blink.duration = 1
                blink.repeatCount = .infinity
                caret.layer.add(blink, forKey: "blink")
            }
        } else {
            caret.layer.removeAnimation(forKey: "blink")
        }
        setNeedsLayout()
    }
}
