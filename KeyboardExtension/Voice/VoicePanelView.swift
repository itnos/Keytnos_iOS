import UIKit

/// Панель голоса на месте клавиш (вариант Б): крупный живой текст, волна, три кнопки -
/// «Пауза»/«Дальше», язык или «Клавиши», «Готово».
final class VoicePanelView: UIView {
    let text = VoiceTextView()
    let wave = VoiceWaveView()
    let pauseButton = VoiceButton(radius: 12, font: .systemFont(ofSize: 15, weight: .semibold))
    let middleButton = VoiceButton(radius: 12, font: .systemFont(ofSize: 15, weight: .semibold))
    let doneButton = VoiceButton(radius: 12, font: .systemFont(ofSize: 15, weight: .semibold))

    /// Средняя кнопка: название языка без фона (во время записи) или «Клавиши» (в паузе).
    var middleIsLanguage = true {
        didSet { applyTheme() }
    }
    var theme = VoiceTheme.make(dark: true) {
        didSet { applyTheme() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        // касания прозрачных мест iOS клавиатуре не отдаёт: почти прозрачный фон делает панель живой целиком
        backgroundColor = UIColor(white: 1, alpha: 0.01)
        for view in [text, wave, pauseButton, middleButton, doneButton] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        doneButton.set(title: "Готово", symbol: "checkmark")
        NSLayoutConstraint.activate([
            text.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 15),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -15),
            wave.topAnchor.constraint(equalTo: text.bottomAnchor),
            wave.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 15),
            wave.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -15),
            wave.heightAnchor.constraint(equalToConstant: 44),
            pauseButton.topAnchor.constraint(equalTo: wave.bottomAnchor, constant: 2),
            pauseButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 15),
            pauseButton.heightAnchor.constraint(equalToConstant: 42),
            pauseButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            middleButton.leadingAnchor.constraint(equalTo: pauseButton.trailingAnchor, constant: 8),
            middleButton.topAnchor.constraint(equalTo: pauseButton.topAnchor),
            middleButton.heightAnchor.constraint(equalTo: pauseButton.heightAnchor),
            middleButton.widthAnchor.constraint(equalTo: pauseButton.widthAnchor),
            doneButton.leadingAnchor.constraint(equalTo: middleButton.trailingAnchor, constant: 8),
            doneButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -15),
            doneButton.topAnchor.constraint(equalTo: pauseButton.topAnchor),
            doneButton.heightAnchor.constraint(equalTo: pauseButton.heightAnchor),
            doneButton.widthAnchor.constraint(equalTo: pauseButton.widthAnchor),
        ])
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) не используется") }

    /// Альбомная ориентация: волна ниже, текст в две строки.
    func setCompact(_ compact: Bool) {
        for constraint in wave.constraints where constraint.firstAttribute == .height {
            constraint.constant = compact ? 28 : 44
        }
        for constraint in pauseButton.constraints where constraint.firstAttribute == .height {
            constraint.constant = compact ? 34 : 42
        }
    }

    private func applyTheme() {
        text.theme = theme
        wave.color = theme.primary
        for button in [pauseButton, middleButton, doneButton] {
            button.color = theme.button
            button.textColor = theme.buttonText
            button.fillColor = theme.buttonFill
        }
        doneButton.color = theme.primary
        doneButton.textColor = .white
        if middleIsLanguage {
            middleButton.color = .clear
            middleButton.textColor = theme.languageText
        }
    }
}

/// Строка над панелью на месте подсказок: что происходит, время записи и крестик «стереть надиктованное»;
/// загрузка движка с полоской; варианты слова и «Стереть»; «Вернуть»; полоска «Голос на паузе» над клавишами.
final class VoiceStripView: UIView {
    enum Dot { case recording, paused, loading }
    enum Mode { case live, options, undo, keys, message }

    var onClear: (() -> Void)?
    var onUndo: (() -> Void)?
    var onResume: (() -> Void)?
    var onDone: (() -> Void)?
    var onOption: ((Int) -> Void)?
    var onDelete: (() -> Void)?

    var theme = VoiceTheme.make(dark: true) {
        didSet { applyTheme() }
    }
    private(set) var mode: Mode = .live

    // запись
    private let live = UIView()
    private let dot = UIView()
    private let stat = UILabel()
    private let timer = UILabel()
    private let clearButton = VoiceButton(radius: 17, font: .systemFont(ofSize: 13, weight: .bold))
    private let track = UIView()
    private let bar = UIView()
    private var progress: Double?
    private var dotStyle: Dot = .recording
    // варианты слова; «Стереть» создаётся один раз: пока ищутся варианты, он уже стоит справа и не пересоздаётся
    private let options = UIView()
    private var optionButtons: [VoiceButton] = []
    private let deleteButton = VoiceButton(radius: 9, font: .systemFont(ofSize: 15, weight: .medium))
    /// Вариантов нет: «Стереть» во всю ширину.
    private var deleteWide = false
    // «Вернуть»
    private let undo = UIView()
    private let undoLabel = UILabel()
    private let undoButton = VoiceButton(radius: 9, font: .systemFont(ofSize: 15, weight: .medium))
    // над клавишами в паузе
    private let keys = UIView()
    private let resumeButton = VoiceButton(radius: 9, font: .systemFont(ofSize: 15, weight: .medium))
    private let keysLabel = UILabel()
    private let keysDoneButton = VoiceButton(radius: 9, font: .systemFont(ofSize: 15, weight: .medium))
    // сообщение (нет доступа, нет сети...)
    private let message = UIView()
    private let messageLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 1, alpha: 0.01)
        for layer in [live, options, undo, keys, message] {
            addSubview(layer)
        }
        dot.layer.cornerRadius = 4
        stat.font = .systemFont(ofSize: 15)
        stat.lineBreakMode = .byTruncatingTail
        timer.font = .monospacedDigitSystemFont(ofSize: 14, weight: .regular)
        timer.textAlignment = .right
        clearButton.set(title: nil, symbol: "xmark")
        clearButton.accessibilityLabel = "Стереть надиктованное"
        clearButton.addTarget(self, action: #selector(clearTapped), for: .touchUpInside)
        track.layer.cornerRadius = 1.5
        track.clipsToBounds = true
        track.addSubview(bar)
        for view in [dot, stat, timer, clearButton, track] as [UIView] { live.addSubview(view) }

        undoLabel.text = "Надиктованное стёрто"
        undoLabel.font = .systemFont(ofSize: 14)
        undoLabel.textAlignment = .center
        undoLabel.adjustsFontSizeToFitWidth = true
        undoLabel.minimumScaleFactor = 0.7
        undoButton.set(title: "Вернуть", symbol: nil)
        undoButton.addTarget(self, action: #selector(undoTapped), for: .touchUpInside)
        undo.addSubview(undoLabel)
        undo.addSubview(undoButton)

        resumeButton.set(title: "Голос", symbol: "play.fill")
        resumeButton.addTarget(self, action: #selector(resumeTapped), for: .touchUpInside)
        keysLabel.text = "Голос на паузе"
        keysLabel.font = .systemFont(ofSize: 14)
        keysLabel.textAlignment = .center
        keysLabel.adjustsFontSizeToFitWidth = true
        keysLabel.minimumScaleFactor = 0.7
        keysDoneButton.set(title: "Готово", symbol: nil)
        keysDoneButton.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
        for view in [resumeButton, keysLabel, keysDoneButton] as [UIView] { keys.addSubview(view) }

        messageLabel.font = .systemFont(ofSize: 14)
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 2
        messageLabel.adjustsFontSizeToFitWidth = true
        messageLabel.minimumScaleFactor = 0.7
        message.addSubview(messageLabel)
        deleteButton.set(title: "Стереть", symbol: nil)
        deleteButton.tag = -1
        deleteButton.addTarget(self, action: #selector(optionTapped(_:)), for: .touchUpInside)
        options.addSubview(deleteButton)
        applyTheme()
        setMode(.live, animated: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) не используется") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        for layer in [live, options, undo, keys, message] { layer.frame = b }
        let h = b.height
        let pad: CGFloat = 8, gap: CGFloat = 6
        let button: CGFloat = min(34, h - 4)
        let loading = dotStyle == .loading
        // строка записи: точка, что происходит, время, крестик
        var right = b.width - pad
        if !loading {
            clearButton.frame = CGRect(x: right - button, y: (h - button) / 2, width: button, height: button)
            clearButton.layer.cornerRadius = button / 2
            right -= button + gap
            timer.frame = CGRect(x: right - 38, y: 0, width: 38, height: h)
            right -= 38 + gap
        }
        dot.frame = CGRect(x: pad + 4, y: (h - 8) / 2, width: 8, height: 8)
        stat.frame = CGRect(x: dot.frame.maxX + 7, y: 0, width: max(0, right - dot.frame.maxX - 7), height: h)
        track.frame = CGRect(x: 12, y: h - 5, width: b.width - 24, height: 3)
        bar.frame = CGRect(x: 0, y: 0, width: track.bounds.width * CGFloat(progress ?? 0), height: 3)
        // ряды кнопок
        let rowY = (h - button) / 2
        layoutOptions()
        let undoUnit = (b.width - 2 * pad - gap) / 2.4
        undoLabel.frame = CGRect(x: pad, y: 0, width: undoUnit * 1.4, height: h)
        undoButton.frame = CGRect(x: pad + undoUnit * 1.4 + gap, y: rowY, width: undoUnit, height: button)
        let keysUnit = (b.width - 2 * pad - 2 * gap) / 3.4
        resumeButton.frame = CGRect(x: pad, y: rowY, width: keysUnit, height: button)
        keysLabel.frame = CGRect(x: resumeButton.frame.maxX + gap, y: 0, width: keysUnit * 1.4, height: h)
        keysDoneButton.frame = CGRect(x: keysLabel.frame.maxX + gap, y: rowY, width: keysUnit, height: button)
        messageLabel.frame = b.insetBy(dx: 12, dy: 2)
    }

    /// Варианты слова слева, «Стереть» справа на трети ширины; вариантов нет - «Стереть» во всю ширину.
    /// Пока варианты ищутся, «Стереть» уже на своём месте: когда они придут, он не уйдёт из-под пальца.
    private func layoutOptions() {
        let b = bounds
        let pad: CGFloat = 8, gap: CGFloat = 6
        let height = min(34, b.height - 4)
        let rowY = (b.height - height) / 2
        let third = (b.width - 2 * pad - 2 * gap) / 3
        deleteButton.frame = deleteWide
            ? CGRect(x: pad, y: rowY, width: b.width - 2 * pad, height: height)
            : CGRect(x: b.width - pad - third, y: rowY, width: third, height: height)
        guard !optionButtons.isEmpty else { return }
        let count = CGFloat(optionButtons.count)
        let width = (b.width - 2 * pad - third - gap * count) / count
        var x = pad
        for optionButton in optionButtons {
            optionButton.frame = CGRect(x: x, y: rowY, width: width, height: height)
            x += width + gap
        }
    }

    // MARK: - Что показывать

    /// Строка записи. timer nil и clear nil - загрузка движка: время и крестик спрятаны.
    func showLive(stat text: String, dot style: Dot, timer time: String?, clearEnabled: Bool?) {
        let relayout = style != dotStyle
        dotStyle = style
        stat.text = text
        stat.font = .systemFont(ofSize: style == .loading ? 14 : 15)
        stat.textColor = style == .loading ? theme.open : theme.stat
        switch style {
        case .recording: dot.backgroundColor = theme.recordDot
        case .paused: dot.backgroundColor = theme.pauseDot
        case .loading: dot.backgroundColor = theme.primary
        }
        timer.text = time
        timer.isHidden = time == nil
        clearButton.isHidden = clearEnabled == nil
        clearButton.isEnabled = clearEnabled ?? false
        track.isHidden = style != .loading
        if relayout { setNeedsLayout() }
    }

    /// Загрузка движка: 0..1, nil - полоски нет.
    func setProgress(_ value: Double?) {
        progress = value
        bar.frame.size.width = track.bounds.width * CGFloat(value ?? 0)
    }

    /// Варианты замены нажатого слова и «Стереть». nil - варианты ещё ищутся, «Стереть» уже нажимается.
    func showOptions(_ titles: [String]?) {
        let arriving = mode == .options && window != nil
        optionButtons.forEach { $0.removeFromSuperview() }
        optionButtons = (titles ?? []).enumerated().map { i, title in
            let button = VoiceButton(radius: 9, font: .systemFont(ofSize: 15, weight: .medium))
            button.set(title: title, symbol: nil)
            button.tag = i
            button.addTarget(self, action: #selector(optionTapped(_:)), for: .touchUpInside)
            options.addSubview(button)
            return button
        }
        deleteWide = titles?.isEmpty == true
        applyTheme()
        setMode(.options)
        guard arriving else { return setNeedsLayout() }
        // строка уже открыта: варианты проявляются на своих местах, «Стереть» только растёт или стоит
        let deleteFrame = deleteButton.frame
        layoutOptions()
        let deleteTarget = deleteButton.frame
        deleteButton.frame = deleteFrame
        optionButtons.forEach { $0.alpha = 0 }
        UIView.animate(withDuration: 0.15, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.optionButtons.forEach { $0.alpha = 1 }
            self.deleteButton.frame = deleteTarget
            self.deleteButton.layoutIfNeeded()
        }
    }

    func showUndo() { setMode(.undo) }
    func showKeys() { setMode(.keys) }

    func showMessage(_ text: String) {
        messageLabel.text = text
        setMode(.message)
    }

    /// Вернуть строку записи (варианты и «Вернуть» закрыты).
    func showLiveLayer() { setMode(.live) }

    private func setMode(_ newMode: Mode, animated: Bool = true) {
        mode = newMode
        let pairs: [(UIView, Mode)] = [(live, .live), (options, .options), (undo, .undo), (keys, .keys), (message, .message)]
        let changes = {
            for (view, m) in pairs { view.alpha = m == newMode ? 1 : 0 }
        }
        for (view, m) in pairs { view.isUserInteractionEnabled = m == newMode }
        if animated, window != nil {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: changes)
        } else {
            changes()
        }
    }

    private func applyTheme() {
        stat.textColor = dotStyle == .loading ? theme.open : theme.stat
        timer.textColor = theme.timer
        clearButton.color = theme.button
        clearButton.textColor = theme.buttonText
        track.backgroundColor = theme.track
        bar.backgroundColor = theme.primary
        undoLabel.textColor = theme.stat
        keysLabel.textColor = theme.stat
        messageLabel.textColor = theme.stat
        for button in [undoButton, resumeButton] {
            button.color = theme.primary
            button.textColor = .white
        }
        keysDoneButton.color = theme.button
        keysDoneButton.textColor = theme.buttonText
        for button in optionButtons {
            button.color = theme.button
            button.textColor = theme.buttonText
        }
        deleteButton.color = theme.deleteBackground
        deleteButton.textColor = theme.deleteText
    }

    @objc private func clearTapped() { onClear?() }
    @objc private func undoTapped() { onUndo?() }
    @objc private func resumeTapped() { onResume?() }
    @objc private func doneTapped() { onDone?() }

    @objc private func optionTapped(_ sender: VoiceButton) {
        if sender.tag < 0 { onDelete?() } else { onOption?(sender.tag) }
    }
}
