import UIKit

/// Строка подсказок над клавишами, три места.
/// После свайпа: в середине вставленное слово (выделено), по бокам два варианта; вариант заменяет слово.
/// При наборе нажатиями: слева набранное в кавычках, в середине лучший вариант, справа следующий;
/// нажатый вариант встаёт вместо набранного, за ним пробел.
/// Долгое нажатие на вариант - вопрос «Забыть …» для слов личной базы.
/// Справа значок смайлика - панель смайликов; слева
/// столько же места пусто, чтобы средний вариант стоял посередине клавиатуры.
/// Нижнюю полоску строки забирает KeyboardView (оттуда может начаться свайп) и передаёт сюда её нажатия:
/// slotIndex(at:), release(slot:at:), longPress(slot:); значок смайлика там - место emojiSlot.
final class SuggestionBar: UIView {
    var onSelect: ((String) -> Void)?
    /// Долгое нажатие на вариант.
    var onLongPress: ((String) -> Void)?
    /// Палец с варианта уехал вниз на клавиши: для отладочного счётчика это свайп, начатый слишком высоко.
    var onDragOntoKeys: (() -> Void)?
    /// Нажат значок смайлика.
    var onEmoji: (() -> Void)?
    /// Номер значка смайлика для slotIndex(at:), setSlotHighlighted, release(slot:at:).
    static let emojiSlot = 3

    var theme = KeyboardTheme.make(dark: false) {
        didSet { applyTheme() }
    }

    private let buttons: [UIButton] = (0..<3).map { _ in UIButton(type: .system) }
    private let separators: [UIView] = (0..<3).map { _ in UIView() }
    private let emojiButton = UIButton(type: .system)
    /// Служебная строка в отладочной сборке: задержка и память (SwipeStats).
    private let debugLabel = UILabel()
    /// Слева в той же строке - счётчик старта свайпа (SwipeStartStats).
    private let counterLabel = UILabel()
    private var slots: [Suggestion?] = [nil, nil, nil]
    private let centerIndex = 1
    /// Вопрос вместо вариантов: что было в строке до него и действие середины.
    private var prompt: (saved: [Suggestion?], action: () -> Void)?
    private var noteTimer: DispatchWorkItem?
    /// Уезд пальца на клавиши уже посчитан для текущего касания варианта.
    private var dragReported = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Почти прозрачный фон: касания прозрачных мест iOS расширению не отдаёт, и без него
        // не работала бы нижняя полоска строки, откуда начинается свайп (KeyboardView.point(inside:)).
        backgroundColor = UIColor(white: 1, alpha: 0.01)
        for (i, button) in buttons.enumerated() {
            button.titleLabel?.lineBreakMode = .byTruncatingTail
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.5  // длинное своё слово (email) мельче, но целиком
            button.tag = i
            button.addTarget(self, action: #selector(released(_:event:)), for: .touchUpInside)
            button.addTarget(self, action: #selector(touchedDown(_:)), for: .touchDown)
            button.addTarget(self, action: #selector(dragged(_:event:)), for: [.touchDragInside, .touchDragOutside])
            let press = UILongPressGestureRecognizer(target: self, action: #selector(longPressed(_:)))
            press.minimumPressDuration = 0.5
            button.addGestureRecognizer(press)
            addSubview(button)
        }
        emojiButton.tag = Self.emojiSlot
        emojiButton.setImage(EmojiIcon.smiley(size: 23, lineWidth: 1.7), for: .normal)
        emojiButton.accessibilityLabel = "Смайлики"
        emojiButton.addTarget(self, action: #selector(released(_:event:)), for: .touchUpInside)
        addSubview(emojiButton)
        separators.forEach(addSubview)
        for label in [debugLabel, counterLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 9, weight: .regular)
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.6
            addSubview(label)
        }
        debugLabel.textAlignment = .right
        applyTheme()
        show([])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) не используется") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // значок смайлика справа квадратный по высоте строки; варианты - между пустым местом
        // такой же ширины слева и значком
        let side = min(bounds.height, 48)
        emojiButton.frame = CGRect(x: bounds.width - side, y: 0, width: side, height: bounds.height)
        let w = (bounds.width - 2 * side) / 3
        for (i, button) in buttons.enumerated() {
            button.frame = CGRect(x: side + CGFloat(i) * w, y: 0, width: w, height: bounds.height).insetBy(dx: 4, dy: 0)
        }
        // одна надпись в середине (предложение, заметка) - на всю ширину между краями, чтобы не обрезалась
        if slots[0] == nil, slots[2] == nil {
            buttons[centerIndex].frame = bounds.insetBy(dx: side, dy: 0)
        }
        let sepHeight = bounds.height * 0.5
        for (i, sep) in separators.enumerated() {
            sep.frame = CGRect(x: side + CGFloat(i + 1) * w - 0.5, y: (bounds.height - sepHeight) / 2, width: 1, height: sepHeight)
        }
        let counterWidth = (bounds.width - 12) * 0.42
        counterLabel.frame = CGRect(x: 8, y: 1, width: counterWidth, height: 11)
        debugLabel.frame = CGRect(x: 12 + counterWidth, y: 1, width: bounds.width - 16 - counterWidth, height: 11)
    }

    /// Три места: слева, в середине (выделено), справа; пустой массив - пустая строка.
    func show(_ newSlots: [Suggestion?]) {
        prompt = nil
        noteTimer?.cancel()
        noteTimer = nil
        render(newSlots)
    }

    /// Вопрос вместо вариантов: слева «Отмена» (варианты возвращаются), в середине действие.
    /// Новые варианты (show) вопрос убирают.
    func showPrompt(_ title: String, action: @escaping () -> Void) {
        let saved = slots
        show([Suggestion(text: "Отмена"), Suggestion(text: title), nil])
        prompt = (saved, action)
    }

    /// Предложение в середине строки (добавить слово в мои слова): нажатие выполняет его, остальные места
    /// и любая клавиша (новые варианты) его убирают.
    func showOffer(_ title: String, action: @escaping () -> Void) {
        show([nil, Suggestion(text: title), nil])
        prompt = ([], action)
    }

    /// В строке ничего нет (варианты не пришли, вопроса нет).
    var isEmpty: Bool { slots.allSatisfy { $0 == nil } }

    /// Короткая надпись в середине строки; через 1,5 с строка пустеет, если её не заняли новые варианты.
    func showNote(_ text: String) {
        show([nil, Suggestion(text: text, isCurrent: true), nil])
        let timer = DispatchWorkItem { [weak self] in self?.show([]) }
        noteTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: timer)
    }

    private func render(_ newSlots: [Suggestion?]) {
        slots = (0..<3).map { $0 < newSlots.count ? newSlots[$0] : nil }
        for (i, button) in buttons.enumerated() {
            let slot = slots[i]
            button.isHidden = slot == nil
            button.setTitle(slot.map { $0.quoted ? "«\($0.text)»" : $0.text }, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 17, weight: i == centerIndex ? .semibold : .regular)
        }
        separators[0].isHidden = slots[0] == nil || slots[1] == nil
        separators[1].isHidden = slots[1] == nil || slots[2] == nil
        separators[2].isHidden = slots[2] == nil  // перед значком смайлика
        setNeedsLayout()
    }

    func showDebug(_ text: String?) {
        debugLabel.text = text
    }

    /// Счётчик старта свайпа в отладочной сборке (слева в служебной строке).
    func showDebugCounter(_ text: String?) {
        counterLabel.text = text
    }

    // MARK: - Нажатия

    /// Вариант под точкой (в координатах строки), если он показан; над значком смайлика - emojiSlot.
    func slotIndex(at point: CGPoint) -> Int? {
        if point.x >= emojiButton.frame.minX - 4 { return Self.emojiSlot }
        return buttons.firstIndex { !$0.isHidden && point.x >= $0.frame.minX - 4 && point.x <= $0.frame.maxX + 4 }
    }

    func setSlotHighlighted(_ index: Int, _ highlighted: Bool) {
        button(at: index).isHighlighted = highlighted
    }

    /// Палец поднят после касания варианта index (точка в координатах строки). Вариант выбирается, только
    /// если палец поднят на самой строке над ним (с запасом 10 pt по высоте): кнопка UIKit засчитывает
    /// отпускание и в 70-100 pt от себя, и палец, уехавший вниз на клавиши, заменял бы прошлое слово.
    func release(slot index: Int, at point: CGPoint) {
        let button = button(at: index)
        guard !button.isHidden, point.y >= bounds.minY - 10, point.y <= bounds.maxY + 10,
              point.x >= button.frame.minX - 4, point.x <= button.frame.maxX + 4 else { return }
        if index == Self.emojiSlot {
            onEmoji?()
        } else {
            tapped(button)
        }
    }

    /// Долгое нажатие на вариант index; значок смайлика и долгим нажатием открывает панель.
    func longPress(slot index: Int) {
        if index == Self.emojiSlot { return onEmoji?() ?? () }
        guard prompt == nil, noteTimer == nil, let slot = slots[index] else { return }
        onLongPress?(slot.text)
    }

    private func button(at index: Int) -> UIButton {
        index == Self.emojiSlot ? emojiButton : buttons[index]
    }

    @objc private func released(_ sender: UIButton, event: UIEvent) {
        guard let touch = (event.touches(for: sender) ?? event.allTouches)?.first else { return }
        release(slot: sender.tag, at: touch.location(in: self))
    }

    @objc private func touchedDown(_ sender: UIButton) {
        dragReported = false
    }

    @objc private func dragged(_ sender: UIButton, event: UIEvent) {
        guard !dragReported, let touch = (event.touches(for: sender) ?? event.allTouches)?.first,
              touch.location(in: self).y > bounds.maxY + 20 else { return }
        dragReported = true
        onDragOntoKeys?()
    }

    private func tapped(_ sender: UIButton) {
        if let prompt {
            if sender.tag == centerIndex {
                prompt.action()
            } else {
                show(prompt.saved)
            }
            return
        }
        guard let slot = slots[sender.tag], !slot.isCurrent else { return }
        onSelect?(slot.text)
    }

    @objc private func longPressed(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began, let button = recognizer.view as? UIButton else { return }
        longPress(slot: button.tag)
    }

    private func applyTheme() {
        for (i, button) in buttons.enumerated() {
            button.setTitleColor(i == centerIndex ? theme.suggestionCurrent : theme.suggestionText, for: .normal)
        }
        separators.forEach { $0.backgroundColor = theme.separator }
        emojiButton.tintColor = theme.suggestionText
        debugLabel.textColor = theme.hint
        counterLabel.textColor = theme.hint
    }
}
