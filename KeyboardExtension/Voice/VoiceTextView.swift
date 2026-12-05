import UIKit

/// Цвета голосового ввода. Тёмные - по макету, светлые - в тон
/// светлой клавиатуре.
struct VoiceTheme {
    let open: UIColor        // уточнено вторым проходом, ещё может поменяться
    let tail: UIColor        // быстрый живой проход
    let done: UIColor        // фраза закончена и стоит в поле
    let hint: UIColor
    let button: UIColor
    let buttonText: UIColor
    let buttonFill: UIColor  // заливка «Паузы», пока она дослушивает
    let primary: UIColor     // «Готово», «Вернуть», «Голос»
    let flash: UIColor       // вспышка исправленного слова
    let stat: UIColor
    let timer: UIColor
    let recordDot: UIColor
    let pauseDot: UIColor
    let deleteBackground: UIColor
    let deleteText: UIColor
    let track: UIColor
    let languageText: UIColor

    static func make(dark: Bool) -> VoiceTheme {
        let blue = rgb(76, 100, 254)  // #4C64FE, как клавиша ввода
        let flash = UIColor(red: 0, green: 131 / 255, blue: 253 / 255, alpha: 1)
        if dark {
            return VoiceTheme(open: .white, tail: rgb(142, 142, 147), done: rgb(216, 216, 220), hint: rgb(142, 142, 147),
                              button: rgb(58, 58, 61), buttonText: .white, buttonFill: rgb(93, 93, 99),
                              primary: blue, flash: flash, stat: rgb(209, 209, 214), timer: rgb(142, 142, 147),
                              recordDot: rgb(255, 69, 58), pauseDot: rgb(142, 142, 147),
                              deleteBackground: rgb(74, 42, 44), deleteText: rgb(255, 155, 148),
                              track: UIColor(white: 1, alpha: 0.12), languageText: rgb(168, 168, 174))
        }
        return VoiceTheme(open: .black, tail: rgb(142, 142, 147), done: rgb(58, 58, 60), hint: rgb(142, 142, 147),
                          button: .white, buttonText: .black, buttonFill: rgb(199, 201, 207),
                          primary: blue, flash: flash, stat: rgb(60, 60, 67), timer: rgb(110, 110, 115),
                          recordDot: rgb(255, 59, 48), pauseDot: rgb(142, 142, 147),
                          deleteBackground: rgb(253, 226, 225), deleteText: rgb(215, 0, 21),
                          track: UIColor(white: 0, alpha: 0.12), languageText: rgb(108, 108, 112))
    }

    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> UIColor {
        UIColor(red: r / 255, green: g / 255, blue: b / 255, alpha: 1)
    }
}

/// Крупный живой текст панели: слова по строкам, прижаты к низу, старые строки уходят вверх.
/// Каждое слово - своя плашка: новое выплывает снизу, исправленное вспыхивает синим, законченное светлеет,
/// нажатое выделено. Нажать можно только законченные слова (style .done).
final class VoiceTextView: UIView {
    enum Style { case tail, open, done, fixed, selected }

    struct Item: Equatable {
        /// Ключ плашки: та же плашка живёт, пока ключ тот же (слово черновика становится законченным на месте).
        let key: Int
        let text: String
        let style: Style
    }

    var onTap: ((Int) -> Void)?
    var theme = VoiceTheme.make(dark: true) {
        didSet { applyTheme() }
    }
    /// Подсказка, пока слов нет: «Говори», «Пауза».
    var hint: String? {
        didSet { hintLabel.text = hint; setNeedsLayout() }
    }

    private var items: [Item] = []
    private var labels: [Int: UILabel] = [:]
    private let hintLabel = UILabel()
    private let font = UIFont.systemFont(ofSize: 21, weight: .regular)
    private let lineHeight: CGFloat = 28   // 21 pt × 1,32
    private let wordGap: CGFloat = 5.5     // 0,27 em
    private var widthCache: [String: CGFloat] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        hintLabel.font = .systemFont(ofSize: 17)
        addSubview(hintLabel)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) не используется") }

    /// Новые слова. flash - ключи слов, которые вспыхнут (исправлены tinyasr или заменены человеком).
    func set(_ newItems: [Item], flash: Set<Int> = []) {
        let animated = window != nil && !UIAccessibility.isReduceMotionEnabled
        let keys = Set(newItems.map(\.key))
        for (key, label) in labels where !keys.contains(key) {
            labels[key] = nil
            label.removeFromSuperview()
        }
        var fresh: [UILabel] = []
        for item in newItems {
            let label: UILabel
            if let existing = labels[item.key] {
                label = existing
            } else {
                label = makeLabel()
                labels[item.key] = label
                addSubview(label)
                fresh.append(label)
            }
            label.text = item.text
            style(label, item.style)
            if flash.contains(item.key), item.style != .selected, animated {
                label.backgroundColor = theme.flash.withAlphaComponent(0.75)
                UIView.animate(withDuration: 0.8, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                    label.backgroundColor = .clear
                }
            }
        }
        items = newItems
        hintLabel.isHidden = !items.isEmpty
        let old = Dictionary(uniqueKeysWithValues: labels.map { ($0.key, $0.value.frame) })
        layoutWords()
        guard animated else { return }
        // старые слова плавно переезжают на новые места, новые выплывают снизу
        for (key, label) in labels where !fresh.contains(label) {
            guard let from = old[key], from != label.frame, from != .zero else { continue }
            let to = label.frame
            label.frame = from
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { label.frame = to }
        }
        for label in fresh {
            label.alpha = 0
            label.transform = CGAffineTransform(translationX: 0, y: 5)
            UIView.animate(withDuration: 0.35, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                label.alpha = 1
                label.transform = .identity
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutWords()
    }

    private func layoutWords() {
        let width = bounds.width
        guard width > 0 else { return }
        // строки слева направо, перенос по ширине
        var lines: [[(Item, CGFloat)]] = [[]]
        var x: CGFloat = 0
        for item in items {
            let w = textWidth(item.text) + 2
            if x > 0, x + w > width {
                lines.append([])
                x = 0
            }
            lines[lines.count - 1].append((item, w))
            x += w + wordGap
        }
        // прижаты к низу: лишние строки уходят вверх за край
        var y = bounds.height - CGFloat(lines.count) * lineHeight
        for line in lines {
            var x: CGFloat = 0
            for (item, w) in line {
                guard let label = labels[item.key] else { continue }
                let frame = CGRect(x: x, y: y + 1, width: w, height: lineHeight - 2)
                if label.transform == .identity { label.frame = frame } else { label.bounds.size = frame.size; label.center = CGPoint(x: frame.midX, y: frame.midY) }
                x += w + wordGap
            }
            y += lineHeight
        }
        let hintHeight: CGFloat = 24
        hintLabel.frame = CGRect(x: 1, y: bounds.height - hintHeight - 2, width: width - 2, height: hintHeight)
    }

    private func textWidth(_ text: String) -> CGFloat {
        if let w = widthCache[text] { return w }
        let w = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        if widthCache.count > 500 { widthCache.removeAll() }
        widthCache[text] = w
        return w
    }

    private func makeLabel() -> UILabel {
        let label = UILabel()
        label.font = font
        label.textAlignment = .center
        label.layer.cornerRadius = 5
        label.layer.masksToBounds = true
        label.isUserInteractionEnabled = false
        return label
    }

    private func style(_ label: UILabel, _ style: Style) {
        switch style {
        case .tail: label.textColor = theme.tail
        case .open: label.textColor = theme.open
        case .done, .fixed: label.textColor = theme.done
        case .selected: label.textColor = .white
        }
        if style == .selected {
            label.layer.removeAllAnimations()
            label.backgroundColor = theme.primary
        } else if label.backgroundColor == theme.primary {
            label.backgroundColor = .clear
        }
    }

    private func applyTheme() {
        hintLabel.textColor = theme.hint
        for item in items {
            if let label = labels[item.key] { style(label, item.style) }
        }
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: self)
        for item in items where item.style == .done || item.style == .selected {
            // плашка с запасом: слово легче попасть пальцем
            if let label = labels[item.key], label.frame.insetBy(dx: -3, dy: -3).contains(point) {
                onTap?(item.key)
                return
            }
        }
    }
}

/// Волна под текстом - громкость голоса за последние секунды: столбики идут волнами за голосом.
/// Раз в 60 мс появляется новый столбик с пиком громкости за этот отрезок, все столбики плавно плывут
/// (направление - `flow`) и гаснут у дальнего края. Тишина - ровная строка точек. В паузе и после «Готово» волна стоит.
final class VoiceWaveView: UIView {
    /// Куда плывут столбики: -1 - новый появляется справа, старые уходят влево и гаснут у левого края, как в «Диктофоне»
    /// и в других приложениях; 1 - наоборот.
    static let flow: CGFloat = -1

    var color: UIColor = .systemBlue {
        didSet { bars.forEach { $0.backgroundColor = color.cgColor } }
    }
    /// Полоса, по которой плывут столбики: вышедшее за край обрезается.
    private let band = CALayer()
    /// bars[0] - столбик, который сейчас набирается (въезжает с ближнего края); дальше - готовые, новые первыми.
    private var bars: [CALayer] = []
    /// Громкость готовых столбиков 0..1, [0] - самый новый.
    private var levels: [CGFloat]
    /// Пик громкости текущего отрезка: до него растёт набирающийся столбик.
    private var pending: CGFloat = 0
    private var stepStarted: CFTimeInterval?
    /// На какую долю шага столбики уже сдвинулись (0..1).
    private var shift: CGFloat = 0

    private static let count = 48
    private static let barWidth: CGFloat = 3
    private static let gap: CGFloat = 3
    /// Один столбик - 60 мс звука: 48 столбиков - около 3 с.
    private static let step: CFTimeInterval = 0.06

    override init(frame: CGRect) {
        levels = Array(repeating: 0, count: Self.count)
        super.init(frame: frame)
        isUserInteractionEnabled = false
        band.masksToBounds = true
        layer.addSublayer(band)
        for _ in 0...Self.count {
            let bar = CALayer()
            bar.cornerRadius = Self.barWidth / 2
            bar.backgroundColor = color.cgColor
            band.addSublayer(bar)
            bars.append(bar)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) не используется") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let total = min(bounds.width, CGFloat(Self.count) * (Self.barWidth + Self.gap) - Self.gap)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        band.frame = CGRect(x: (bounds.width - total) / 2, y: 0, width: total, height: bounds.height)
        CATransaction.commit()
        render()
    }

    /// Новая запись: ровная строка точек.
    func reset() {
        levels = Array(repeating: 0, count: Self.count)
        pending = 0
        stepStarted = nil
        shift = 0
        render()
    }

    /// Кадр (60-120 раз в секунду). level - громкость 0..1 сейчас; live - звук идёт в запись, иначе (пауза,
    /// «Готово») волна стоит. still - уменьшение движения в iOS: столбики сдвигаются по одному, без плавности.
    func update(level: CGFloat, live: Bool, time: CFTimeInterval, still: Bool) {
        guard live else {
            stepStarted = nil  // после паузы отрезок начнётся заново, без скачка
            return
        }
        let value = min(1, max(0, level))
        pending = max(pending, value)
        guard let started = stepStarted else {
            stepStarted = time
            shift = 0
            return render()
        }
        var elapsed = time - started
        if elapsed >= Self.step {
            let steps = Int(elapsed / Self.step)
            for _ in 0..<min(steps, Self.count) {
                levels.removeLast()
                levels.insert(pending, at: 0)
                pending = value
            }
            stepStarted = started + Double(steps) * Self.step
            elapsed -= Double(steps) * Self.step
        }
        shift = still ? 0 : CGFloat(elapsed / Self.step)
        render()
    }

    private func render() {
        let width = band.bounds.width
        guard width > 0 else { return }
        let pitch = Self.barWidth + Self.gap
        let maxHeight = min(38, band.bounds.height)
        let fade = width / 4  // последняя четверть полосы: столбики гаснут до нуля
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            // расстояние от ближнего края, где появляются новые столбики
            let offset = (CGFloat(i) - 1 + shift) * pitch + Self.barWidth / 2
            let value = i == 0 ? pending : levels[i - 1]
            bar.bounds = CGRect(x: 0, y: 0, width: Self.barWidth, height: Self.barWidth + value * (maxHeight - Self.barWidth))
            bar.position = CGPoint(x: Self.flow > 0 ? offset : width - offset, y: band.bounds.midY)
            bar.opacity = Float(min(1, max(0, (width - offset) / fade)))
        }
        CATransaction.commit()
    }
}

/// Кнопка панели и строки: значок и надпись по центру, скруглённый фон, заливка слева для «Паузы».
final class VoiceButton: UIControl {
    private let fill = CALayer()
    private let icon = UIImageView()
    private let label = UILabel()
    private let stack = UIStackView()

    var color: UIColor = .darkGray {
        didSet { backgroundColor = color }
    }
    var textColor: UIColor = .white {
        didSet { label.textColor = textColor; icon.tintColor = textColor }
    }
    var fillColor: UIColor = .gray {
        didSet { fill.backgroundColor = fillColor.cgColor }
    }

    init(radius: CGFloat, font: UIFont) {
        super.init(frame: .zero)
        layer.cornerRadius = radius
        layer.masksToBounds = true
        fill.anchorPoint = CGPoint(x: 0, y: 0.5)
        fill.transform = CATransform3DMakeScale(0, 1, 1)
        layer.addSublayer(fill)
        label.font = font
        label.lineBreakMode = .byTruncatingTail
        icon.contentMode = .scaleAspectFit
        icon.setContentHuggingPriority(.required, for: .horizontal)
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.isUserInteractionEnabled = false
        stack.addArrangedSubview(icon)
        stack.addArrangedSubview(label)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) не используется") }

    func set(title: String?, symbol: String?) {
        label.text = title
        label.isHidden = title == nil
        icon.image = symbol.map { UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)) } ?? nil
        icon.isHidden = symbol == nil
        accessibilityLabel = title
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.6 : (isEnabled ? 1 : 0.35) }
    }

    override var isEnabled: Bool {
        didSet { alpha = isEnabled ? 1 : 0.35 }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height)
        fill.position = CGPoint(x: 0, y: bounds.midY)
        CATransaction.commit()
    }

    /// Заливка слева направо за duration секунд («Пауза» дослушивает секунду); nil - убрать.
    func runFill(duration: TimeInterval?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.removeAllAnimations()
        fill.transform = CATransform3DMakeScale(duration == nil ? 0 : 1, 1, 1)
        CATransaction.commit()
        guard let duration else { return }
        let animation = CABasicAnimation(keyPath: "transform.scale.x")
        animation.fromValue = 0
        animation.toValue = 1
        animation.duration = duration
        fill.add(animation, forKey: "fill")
    }
}
