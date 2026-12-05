import UIKit

/// Поиск смайликов: сверху поле с запросом и крестик (назад к панели), под ним найденные смайлики в ряд,
/// с прокруткой вбок. Стоит над обычными клавишами: ими набирают запрос, клавиатура на это время выше
/// на строку поля. Пустой запрос - в ряду история.
final class EmojiSearchView: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
    var onPick: ((String) -> Void)?
    var onCancel: (() -> Void)?

    let field = EmojiSearchField()
    var theme = EmojiTheme.make(dark: false) {
        didSet { applyTheme() }
    }
    var compact = false {
        didSet {
            if compact != oldValue {
                metrics = EmojiMetrics.make(compact: compact)
                field.fontSize = compact ? 16 : 17
                updateCloseImage()
                results.reloadData()
                setNeedsLayout()
            }
        }
    }

    /// Высота поиска над клавишами: строка поля и ряд найденного.
    static func height(compact: Bool) -> CGFloat {
        let m = EmojiMetrics.make(compact: compact)
        return fieldRowHeight(m) + m.barHeight
    }

    private static func fieldRowHeight(_ m: EmojiMetrics) -> CGFloat { m.fieldHeight + 6 }

    private var metrics = EmojiMetrics.make(compact: false)
    private let closeButton = UIButton(type: .custom)
    private let layout = UICollectionViewFlowLayout()
    private lazy var results = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private let hint = UILabel()
    private var items: [String] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 1, alpha: 0.01)  // живые касания и в пустых местах
        field.placeholder = "Поиск"
        field.isEditing = true
        field.isUserInteractionEnabled = false
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.accessibilityLabel = "Назад к смайликам"
        updateCloseImage()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        results.backgroundColor = .clear
        results.showsHorizontalScrollIndicator = false
        results.delaysContentTouches = false
        results.contentInset = UIEdgeInsets(top: 0, left: 3, bottom: 0, right: 3)
        results.register(EmojiCell.self, forCellWithReuseIdentifier: EmojiCell.id)
        results.dataSource = self
        results.delegate = self
        hint.textAlignment = .center
        hint.font = .systemFont(ofSize: 15)
        hint.isHidden = true
        for view in [field, closeButton, results, hint] as [UIView] {
            addSubview(view)
        }
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) не используется") }

    /// Найденное (или история при пустом запросе); пусто - вместо ряда подпись hint.
    func show(_ emoji: [String], hint text: String) {
        items = emoji
        results.reloadData()
        results.contentOffset = CGPoint(x: -results.contentInset.left, y: 0)
        hint.text = text
        hint.isHidden = !emoji.isEmpty
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        let m = metrics
        let row = Self.fieldRowHeight(m)
        let close = m.fieldHeight
        closeButton.frame = CGRect(x: w - 6 - close, y: (row - close) / 2, width: close, height: close)
        closeButton.layer.cornerRadius = close / 2
        field.frame = CGRect(x: 6, y: (row - m.fieldHeight) / 2, width: closeButton.frame.minX - 8 - 6, height: m.fieldHeight)
        let resultsFrame = CGRect(x: 0, y: row, width: w, height: max(0, bounds.height - row))
        if results.frame != resultsFrame {
            results.frame = resultsFrame
            layout.itemSize = CGSize(width: m.columnWidth, height: resultsFrame.height)
            layout.invalidateLayout()
        }
        hint.frame = resultsFrame.insetBy(dx: 12, dy: 0)
    }

    private func updateCloseImage() {
        closeButton.setImage(UIImage(systemName: "xmark",
                                     withConfiguration: UIImage.SymbolConfiguration(pointSize: compact ? 14 : 16, weight: .medium)),
                             for: .normal)
    }

    private func applyTheme() {
        field.theme = theme
        closeButton.backgroundColor = theme.closeBackground
        closeButton.tintColor = theme.text
        hint.textColor = theme.fieldText
        results.reloadData()
    }

    @objc private func closeTapped() { onCancel?() }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: EmojiCell.id, for: indexPath) as! EmojiCell
        cell.configure(items[indexPath.item], size: metrics.emojiSize, pressed: theme.pressed)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        onPick?(items[indexPath.item])
    }
}
