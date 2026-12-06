import UIKit

/// Окошко над нажатой клавишей:
/// - при нажатии - увеличенная буква: широкая «шапка» над клавишей и «ножка» на месте самой клавиши;
/// - при долгом нажатии - ряд дополнительных букв ([ё, е], [a, à, á, …]); выбранная подсвечена синим,
///   выбор меняется движением пальца вбок, при отпускании печатается выбранная;
/// - при долгом нажатии на глобус - так же ряд значков меню: настройки,
///   свернуть клавиатуру, закрыть.
/// Рисуется в координатах KeyboardView и может выступать вверх, на строку подсказок (до topLimit):
/// выше клавиатуры iOS расширению рисовать не даёт.
final class KeyBalloonView: UIView {
    var theme = KeyboardTheme.make(dark: false) {
        didSet { applyTheme() }
    }
    /// Самая верхняя допустимая точка в координатах KeyboardView (отрицательная - над клавишами).
    var topLimit: CGFloat = 0

    private(set) var selectedIndex = 0
    private let shape = CAShapeLayer()
    private let selection = CAShapeLayer()
    private var labels: [UILabel] = []
    private var icons: [UIImageView] = []
    private var cellFrames: [CGRect] = []   // в координатах KeyboardView
    /// Открыт ряд выбора (дополнительные буквы или меню глобуса), а не увеличенная буква.
    private var isChoiceRow = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        layer.addSublayer(shape)
        layer.addSublayer(selection)
        shape.fillRule = .nonZero
        shape.shadowOffset = CGSize(width: 0, height: 1)
        shape.shadowRadius = 3
        shape.shadowOpacity = 0.35
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) не используется") }

    // MARK: - Показ

    /// Увеличенная буква над клавишей keyFrame (координаты KeyboardView), containerWidth - ширина клавиатуры,
    /// fontSize - размер буквы в окошке (у низкого ряда цифр над буквами меньше).
    func showPreview(text: String, keyFrame: CGRect, containerWidth: CGFloat, fontSize: CGFloat = 38) {
        isChoiceRow = false
        let headWidth = min(max(keyFrame.width * 1.9, keyFrame.width + 24), 84)
        let headHeight = keyFrame.height * 1.35
        let head = headRect(width: headWidth, height: headHeight, gap: 8, above: keyFrame, containerWidth: containerWidth)
        cellFrames = [head]
        setLabels([text], font: .systemFont(ofSize: fontSize, weight: .regular))
        setIcons([])
        build(head: head, cornerRadius: 10, keyFrame: keyFrame)
        selection.path = nil
        show()
    }

    /// Ряд дополнительных букв над клавишей; selected - какая выбрана сразу.
    func showAlternatives(_ options: [String], selected: Int, keyFrame: CGRect, containerWidth: CGFloat) {
        guard !options.isEmpty else { return }
        setLabels(options, font: .systemFont(ofSize: 25, weight: .regular))
        setIcons([])
        showRow(count: options.count, selected: selected, keyFrame: keyFrame, containerWidth: containerWidth)
    }

    /// Меню глобуса: значки SF Symbols в ряд над клавишей, как дополнительные буквы; selected - выбранный сразу.
    func showMenu(symbols: [String], selected: Int, keyFrame: CGRect, containerWidth: CGFloat) {
        guard !symbols.isEmpty else { return }
        setLabels([], font: .systemFont(ofSize: 25, weight: .regular))
        setIcons(symbols)
        showRow(count: symbols.count, selected: selected, keyFrame: keyFrame, containerWidth: containerWidth)
    }

    /// Палец сдвинулся по ряду выбора: выбрать ячейку под ним. x - в координатах KeyboardView.
    func select(atX x: CGFloat) {
        guard isChoiceRow, let first = cellFrames.first else { return }
        let index = Int(floor((x - first.minX) / first.width))
        select(index: min(max(index, 0), cellFrames.count - 1))
    }

    func hide() {
        isHidden = true
        isChoiceRow = false
    }

    // MARK: - Построение

    /// Ряд ячеек шириной с клавишу над ней: выбранная сразу ячейка - над самой клавишей,
    /// окошко не выходит за края клавиатуры.
    private func showRow(count: Int, selected: Int, keyFrame: CGRect, containerWidth: CGFloat) {
        isChoiceRow = true
        let cellWidth = max(keyFrame.width, 30), pad: CGFloat = 5
        let width = CGFloat(count) * cellWidth + 2 * pad
        let height = keyFrame.height + 2 * pad
        var x = keyFrame.midX - pad - (CGFloat(selected) + 0.5) * cellWidth
        x = min(max(x, 2), containerWidth - width - 2)
        var panel = headRect(width: width, height: height, gap: 4, above: keyFrame, containerWidth: containerWidth)
        panel.origin.x = x
        cellFrames = (0..<count).map {
            CGRect(x: x + pad + CGFloat($0) * cellWidth, y: panel.minY + pad, width: cellWidth, height: keyFrame.height)
        }
        build(head: panel, cornerRadius: 10, keyFrame: keyFrame)
        selectedIndex = -1
        select(index: min(max(selected, 0), count - 1))
        show()
    }

    private func headRect(width: CGFloat, height: CGFloat, gap: CGFloat, above key: CGRect, containerWidth: CGFloat) -> CGRect {
        var top = key.minY - gap - height
        if top < topLimit { top = topLimit }  // над верхним рядом места мало: окошко опускается на клавишу
        let x = min(max(key.midX - width / 2, 2), containerWidth - width - 2)
        return CGRect(x: x, y: top, width: width, height: height)
    }

    /// Контур: шапка и ножка на месте клавиши одним цветом клавиши.
    private func build(head: CGRect, cornerRadius: CGFloat, keyFrame: CGRect) {
        let stemTop = min(head.maxY - cornerRadius, keyFrame.minY)
        let stem = CGRect(x: keyFrame.minX, y: stemTop, width: keyFrame.width, height: keyFrame.maxY - stemTop)
        let area = head.union(stem).insetBy(dx: -6, dy: -6)
        // слои не анимируем: окошко должно сразу стоять над новой клавишей
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        frame = area
        let offset = CGAffineTransform(translationX: -area.minX, y: -area.minY)
        let path = CGMutablePath()
        path.addPath(CGPath(roundedRect: head, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil), transform: offset)
        path.addPath(CGPath(roundedRect: stem, cornerWidth: 6, cornerHeight: 6, transform: nil), transform: offset)
        shape.frame = bounds
        shape.path = path
        shape.shadowPath = path
        selection.frame = bounds
        for (label, cell) in zip(labels, cellFrames) {
            label.frame = cell.offsetBy(dx: -area.minX, dy: -area.minY)
        }
        for (icon, cell) in zip(icons, cellFrames) {
            icon.frame = cell.offsetBy(dx: -area.minX, dy: -area.minY)
        }
    }

    private func setLabels(_ texts: [String], font: UIFont) {
        while labels.count < texts.count {
            let label = UILabel()
            label.textAlignment = .center
            addSubview(label)
            labels.append(label)
        }
        for (i, label) in labels.enumerated() {
            label.isHidden = i >= texts.count
            if i < texts.count {
                label.text = texts[i]
                label.font = font
                label.textColor = theme.keyLabel
            }
        }
    }

    /// Значки меню: 16 pt, чуть мельче значков на клавишах.
    private func setIcons(_ symbols: [String]) {
        while icons.count < symbols.count {
            let icon = UIImageView()
            icon.contentMode = .center
            addSubview(icon)
            icons.append(icon)
        }
        let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
        for (i, icon) in icons.enumerated() {
            icon.isHidden = i >= symbols.count
            if i < symbols.count {
                icon.image = UIImage(systemName: symbols[i], withConfiguration: config)
                icon.tintColor = theme.keyLabel
            }
        }
    }

    private func select(index: Int) {
        guard index != selectedIndex, cellFrames.indices.contains(index) else { return }
        selectedIndex = index
        let cell = cellFrames[index].offsetBy(dx: -frame.minX, dy: -frame.minY).insetBy(dx: 2, dy: 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        selection.path = CGPath(roundedRect: cell, cornerWidth: 7, cornerHeight: 7, transform: nil)
        CATransaction.commit()
        updateChoiceColors()
    }

    /// Выбранная ячейка ряда - белым по синему, остальные цветом клавиш.
    private func updateChoiceColors() {
        for (i, label) in labels.enumerated() where !label.isHidden {
            label.textColor = isChoiceRow && i == selectedIndex ? .white : theme.keyLabel
        }
        for (i, icon) in icons.enumerated() where !icon.isHidden {
            icon.tintColor = isChoiceRow && i == selectedIndex ? .white : theme.keyLabel
        }
    }

    private func show() {
        isHidden = false
        superview?.bringSubviewToFront(self)
    }

    private func applyTheme() {
        shape.fillColor = theme.balloon.cgColor
        shape.shadowColor = UIColor.black.cgColor
        selection.fillColor = theme.popupSelected.cgColor
        updateChoiceColors()
    }
}
