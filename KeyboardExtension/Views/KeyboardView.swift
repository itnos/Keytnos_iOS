import QuartzCore
import UIKit

/// Состояние Shift: выключен, на одну букву, Caps Lock.
enum ShiftState {
    case off, on, locked
}

/// Жест свайпа в координатах движка: x и y нормированы по трём буквенным рядам (0..1),
/// t - миллисекунды от первой точки. releaseTime - момент отпускания (UITouch.timestamp),
/// от него считается задержка до появления слова.
struct SwipeGesture {
    var x: [Float] = []
    var y: [Float] = []
    var t: [Float] = []
    var releaseTime: TimeInterval = 0
    var durationMs: Float { t.last ?? 0 }
}

protocol KeyboardViewDelegate: AnyObject {
    /// Нажата клавиша. text - буква (строчная, регистр решает TextInput), знак или буква долгого нажатия (ё, ъ).
    /// point - где палец коснулся клавиши, в координатах движка (0..1, как точки свайпа); у служебных клавиш nil.
    func keyboardView(_ view: KeyboardView, didTap key: Key, text: String?, at point: CGPoint?)
    func keyboardViewDidBeginSwipe(_ view: KeyboardView)
    func keyboardView(_ view: KeyboardView, didFinishSwipe gesture: SwipeGesture)
    func keyboardViewDidCancelSwipe(_ view: KeyboardView)
    func keyboardView(_ view: KeyboardView, didChangeGeometry geometry: KeyboardGeometry)
    /// Палец провели по пробелу вбок: смена языка. direction: 1 - вправо, -1 - влево.
    func keyboardView(_ view: KeyboardView, didSwipeSpace direction: Int)
    /// Пробел держали 0,4 с, не двигая палец: режим курсора, вся клавиатура - тачпад.
    func keyboardViewDidBeginCursorMode(_ view: KeyboardView)
    /// Палец в режиме курсора сдвинулся: columns знаков вбок (плюс - вправо), lines строк (плюс - вниз).
    func keyboardView(_ view: KeyboardView, didMoveCursorColumns columns: Int, lines: Int)
    /// Палец поднят: режим курсора кончился, курсор остаётся там, куда его привели.
    func keyboardViewDidEndCursorMode(_ view: KeyboardView)
    /// Палец опустился на значок микрофона справа на пробеле: голос может заранее готовить запись.
    func keyboardViewDidTouchMic(_ view: KeyboardView)
    /// Значок микрофона держали 0,38 с, не двигая палец: голосовой ввод.
    func keyboardViewDidBeginVoiceHold(_ view: KeyboardView)
    /// Палец, включивший голос, поднят; cancelled - касание отменила система.
    func keyboardViewDidEndVoiceHold(_ view: KeyboardView, cancelled: Bool)
    /// Глобус держали, пока не открылось меню, и отпустили на пункте: настройки, свернуть или другая клавиатура.
    func keyboardView(_ view: KeyboardView, didChooseGlobeMenu item: GlobeMenuItem)
}

/// События старта свайпа для отладочного счётчика (SwipeStartStats).
enum SwipeStartEvent {
    /// Свайп начался не с буквы и состоялся: from - откуда (полоска, пробел, Shift…).
    case saved(from: String)
    /// Палец пошёл по буквам, а свайп не начался: reason - почему.
    case lost(reason: String)
    /// Нажатие буквы, при котором палец уехал на соседнюю букву (не короткий ли это был свайп).
    case slidTap
    /// Касание дошло до клавиатуры через ms миллисекунд; atEdge - у левого или правого края экрана.
    case delay(ms: Double, atEdge: Bool)
    /// Убрано касание, о конце которого система не сообщила.
    case staleTouch
}

/// Клавиши: рисует раскладку, различает нажатие, свайп и долгое нажатие, ведёт след пальца.
/// Касания обрабатывает сама по ячейкам KeyboardGeometry, а не кнопками: свайп проходит через много клавиш.
final class KeyboardView: UIView {
    weak var delegate: KeyboardViewDelegate?

    var layoutModel: KeyboardLayout = .letters(.russian) {
        didSet { rebuildKeys() }
    }
    var theme = KeyboardTheme.make(dark: false) {
        didSet { applyTheme() }
    }
    var shiftState: ShiftState = .off {
        didSet { if shiftState != oldValue { updateLabels() } }
    }
    /// Надпись на клавише ввода («Найти», «Готово»...); nil - значок.
    var returnKeyTitle: String? {
        didSet { if returnKeyTitle != oldValue { updateLabels() } }
    }
    /// Альбомная ориентация: ниже ряды и меньше зазоры.
    var compact = false {
        didSet { if compact != oldValue { setNeedsLayout() } }
    }
    private(set) var geometry: KeyboardGeometry?

    /// Сколько окошку над клавишей можно выступать вверх (строка подсказок над клавиатурой), pt.
    var topOverhang: CGFloat = 44 {
        didSet { balloon.topLimit = -topOverhang + 2 }
    }

    private var keyViews: [KeyCapView] = []
    private let trail = SwipeTrailView()
    private let balloon = KeyBalloonView()
    /// Касание, чья клавиша сейчас показана в окошке.
    private var balloonOwner: ObjectIdentifier?
    private var activeTouches: [ObjectIdentifier: TouchState] = [:]
    /// Касания, начатые во время чужого свайпа: они не печатают, их только считает отладочный счётчик.
    private var ignoredTouches: [ObjectIdentifier: CGPoint] = [:]
    /// Когда последний раз сработала клавиша (время с запуска системы, как у UITouch.timestamp).
    private var lastKeyTime: TimeInterval = 0

    /// Строка подсказок над клавишами. Её нижнюю полоску клавиатура забирает себе: касание оттуда может
    /// стать свайпом, а нажатие без движения уходит в строку, как будто нажали её саму.
    weak var suggestionBar: SuggestionBar?
    /// Отладочный счётчик старта свайпа: контроллер подписывается только в отладочной сборке.
    var onSwipeStartEvent: ((SwipeStartEvent) -> Void)?
    /// Палец коснулся клавиши; repeated - повтор «стереть» по удержанию. Контроллер даёт звук и виброотклик
    /// (Shared/KeyFeedback.swift).
    var onKeyDown: ((Key, _ repeated: Bool) -> Void)?
    /// Над клавишей открылось окошко по долгому нажатию (знаки, меню глобуса): виброотклик.
    var onKeyHeld: (() -> Void)?

    private final class TouchState {
        weak var touch: UITouch?
        let placed: PlacedKey
        let start: CGPoint
        /// Касание в нижней полоске строки подсказок (placed - ближайшая буква верхнего ряда);
        /// slot - вариант строки под пальцем.
        let inStrip: Bool
        var slot: Int?
        /// Касание сразу после нажатия клавиши (быстрый набор): раннего следа у него нет.
        var afterFastTyping = false
        var points: [(CGPoint, TimeInterval)]
        var swiping = false
        /// След уже рисуется, а свайпом касание ещё не стало.
        var trailShown = false
        var committed = false
        var alternateShown = false
        /// Над глобусом открыто меню (держали 0,4 с): палец выбирает пункт, отпускание его выполняет.
        var menuShown = false
        /// Свайпом касание стать уже не может (касание полоски, когда опустился второй палец).
        var noSwipe = false
        /// Палец заходил на клавишу буквы (на саму плашку, не в промежуток).
        var reachedLetters = false
        /// Самый большой сдвиг пальца от точки касания.
        var maxDrift: CGFloat = 0
        var longPressTimer: Timer?
        var repeatTimer: Timer?
        /// Пробел держали на месте 0,4 с: палец ведёт курсор по тексту, cursorPad переводит движение в шаги.
        var cursorMode = false
        var cursorTimer: Timer?
        var cursorPad = CursorTrackpad()
        var cursorPoint: CGPoint = .zero
        var cursorTime: TimeInterval = 0
        /// Касание началось на значке микрофона справа на пробеле.
        var onMic = false
        var voiceTimer: Timer?
        /// Значок держали 0,38 с: идёт голос, этот палец больше ничего не печатает.
        var voiceHold = false

        init(touch: UITouch, placed: PlacedKey, start: CGPoint, inStrip: Bool) {
            self.touch = touch
            self.placed = placed
            self.start = start
            self.inStrip = inStrip
            points = [(start, touch.timestamp)]
        }

        func stopTimers() {
            longPressTimer?.invalidate()
            repeatTimer?.invalidate()
            cursorTimer?.invalidate()
            voiceTimer?.invalidate()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        clipsToBounds = false
        // Касания прозрачных мест iOS расширению клавиатуры не отдаёт: без фона промежутки между
        // клавишами мёртвые. Почти прозрачный фон делает живой всю клавиатуру, на вид ничего не меняет.
        backgroundColor = UIColor(white: 1, alpha: 0.01)
        addSubview(trail)
        addSubview(balloon)
        balloon.topLimit = -topOverhang + 2
        rebuildKeys()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) не используется") }

    // MARK: - Раскладка

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let newGeometry = KeyboardGeometry(layout: layoutModel, size: bounds.size, compact: compact)
        let changed = geometry?.lettersArea != newGeometry.lettersArea || geometry?.keys.count != newGeometry.keys.count
        geometry = newGeometry
        for (view, placed) in zip(keyViews, newGeometry.keys) {
            view.frame = placed.frame
        }
        trail.frame = bounds
        trail.maxWidth = max(5, newGeometry.unit * 0.2)
        updateLabels()
        if changed { delegate?.keyboardView(self, didChangeGeometry: newGeometry) }
    }

    private func rebuildKeys() {
        keyViews.forEach { $0.removeFromSuperview() }
        keyViews = layoutModel.rows.flatMap { $0 }.map { key in
            let view = KeyCapView(key: key)
            view.alpha = cursorDimmed ? Self.cursorDimAlpha : 1
            insertSubview(view, belowSubview: trail)
            return view
        }
        applyTheme()
        geometry = nil
        setNeedsLayout()
    }

    private func applyTheme() {
        keyViews.forEach { $0.apply(theme) }
        trail.color = theme.trail
        balloon.theme = theme
    }

    private func updateLabels() {
        let font = UIFont.systemFont(ofSize: compact ? 20 : 23, weight: .regular)
        for (i, view) in keyViews.enumerated() {
            var letterFont = font
            // низкий ряд (цифры над буквами): надпись по высоте плашки, но не крупнее букв
            if let geometry, geometry.keys.indices.contains(i), rowShare(geometry.keys[i].row) < 1 {
                letterFont = .systemFont(ofSize: min(font.pointSize, geometry.keys[i].frame.height * 0.55), weight: .regular)
            }
            view.update(shift: shiftState, returnTitle: returnKeyTitle, letterFont: letterFont, language: layoutModel.language)
        }
    }

    /// Высота ряда в долях обычного: у ряда цифр над буквами меньше 1.
    private func rowShare(_ row: Int) -> CGFloat {
        layoutModel.rowHeights.indices.contains(row) ? layoutModel.rowHeights[row] : 1
    }

    private func keyView(for placed: PlacedKey) -> KeyCapView? {
        guard let geometry, let index = geometry.keys.firstIndex(where: { $0.frame == placed.frame }) else { return nil }
        return keyViews[index]
    }

    // MARK: - Касания

    /// Сдвиг, после которого касание буквы становится свайпом. С соседней клавиши (пробел, запятая, точка,
    /// «123», ввод, Shift, «стереть») и с полоски над буквами свайп начинается так же, но только когда палец
    /// зашёл на буквы.
    private var swipeThreshold: CGFloat { max((geometry?.unit ?? 34) * 0.75, 18) }
    /// После паузы в наборе след рисуется уже с этого сдвига (по образцу AOSP); свайпом касание
    /// всё равно становится только после swipeThreshold.
    private var earlyTrailThreshold: CGFloat { max((geometry?.unit ?? 34) * 0.4, 10) }
    /// Палец «стоит на месте», пока сдвинулся меньше трети клавиши: окошко долгого нажатия и стирание
    /// по удержанию ждут именно этого, дрожание пальца им не мешает.
    private var holdTolerance: CGFloat { max((geometry?.unit ?? 34) / 3, 8) }
    /// Сдвиг по пробелу, после которого это смена языка, а не пробел.
    private var spaceSwipeThreshold: CGFloat { max((geometry?.unit ?? 34) * 1.2, 36) }
    /// Нижняя полоска строки подсказок, которую клавиатура забирает себе на буквенной странице, pt.
    private var stripHeight: CGFloat { min(compact ? 16 : 20, topOverhang) }
    /// Клавиша, нажатая раньше этого срока после прошлой, - быстрый набор: раннего следа нет.
    private static let fastTypingInterval: TimeInterval = 0.35
    /// «Стереть» под неподвижным пальцем срабатывает через столько; повтор, как и раньше, с 0,45 с после касания.
    private static let backspaceHoldDelay: TimeInterval = 0.15
    private static let backspaceRepeatDelay: TimeInterval = 0.45
    private static let backspaceRepeatInterval: TimeInterval = 0.08
    /// Пробел под неподвижным пальцем держат столько до режима курсора (как до окошка долгого нажатия).
    private static let cursorHoldDelay: TimeInterval = 0.4
    /// Насколько гаснут клавиши в режиме курсора.
    private static let cursorDimAlpha: CGFloat = 0.3
    /// Значок микрофона на пробеле держат столько до записи голоса.
    private static let voiceHoldDelay: TimeInterval = 0.38
    /// Глобус держат столько до меню (как до окошка дополнительных букв).
    private static let globeMenuDelay: TimeInterval = 0.4
    private var cursorDimmed = false

    /// Касания нижней полоски строки подсказок тоже приходят сюда: оттуда может начаться свайп.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        return suggestionBar != nil && layoutModel.page == .letters
            && point.y < 0 && point.y >= -stripHeight && point.x >= 0 && point.x < bounds.width
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        dropForgottenTouches(now: event?.timestamp)
        for touch in touches {
            let point = touch.location(in: self)
            reportDelay(of: touch, at: point)
            if activeTouches.values.contains(where: { $0.swiping }) {  // во время свайпа второй палец не печатает
                ignoredTouches[ObjectIdentifier(touch)] = point
                continue
            }
            if activeTouches.values.contains(where: { $0.cursorMode }) {  // в режиме курсора второй палец ничего не делает
                continue
            }
            // палец опущен, пока прежний ещё на клавише: прежнее нажатие засчитываем сразу, чтобы не путать порядок букв
            for state in activeTouches.values where !state.committed && !state.swiping && !state.alternateShown
                && !state.menuShown && !state.noSwipe {
                commitPress(state)
            }
            guard let placed = geometry?.key(at: point) else { continue }
            let inStrip = point.y < 0
            let state = TouchState(touch: touch, placed: placed, start: point, inStrip: inStrip)
            state.afterFastTyping = touch.timestamp - lastKeyTime < Self.fastTypingInterval
            activeTouches[ObjectIdentifier(touch)] = state
            if inStrip {
                beginStripTouch(state)
                continue
            }
            state.onMic = isOnMic(placed, at: point)
            if state.onMic {
                keyView(for: placed)?.micHighlighted = true
                delegate?.keyboardViewDidTouchMic(self)
            } else {
                keyView(for: placed)?.isPressed = true
            }
            onKeyDown?(placed.key, false)
            // буквы и знаки показывают увеличенную копию над собой
            if let text = displayedText(of: placed.key) {
                // у низкого ряда (цифры над буквами) окошко ниже, и знак в нём мельче
                balloon.showPreview(text: text, keyFrame: placed.frame, containerWidth: bounds.width,
                                    fontSize: 38 * min(rowShare(placed.row), 1))
                balloonOwner = ObjectIdentifier(touch)
            }

            switch placed.key.action {
            case .backspace:
                startBackspaceHold(state)
            case .space:
                if state.onMic { startVoiceHold(state) } else { startCursorHold(state) }
            case .globe:
                startGlobeMenuHold(state)
            case .shift:
                break  // Shift срабатывает при отпускании: касание Shift может оказаться началом свайпа
            default:
                if let alternatives = placed.key.alternatives {
                    let owner = ObjectIdentifier(touch)
                    state.longPressTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self, weak state] _ in
                        // окошко открывается, только если палец всё это время стоял на месте: иначе это начало свайпа
                        guard let self, let state, !state.swiping, !state.committed, !state.trailShown,
                              state.maxDrift < self.holdTolerance else { return }
                        state.alternateShown = true
                        self.onKeyHeld?()
                        let options = alternatives.options.map { self.shiftState == .off ? $0 : $0.uppercased() }
                        self.balloon.showAlternatives(options, selected: alternatives.selected,
                                                      keyFrame: state.placed.frame, containerWidth: self.bounds.width)
                        self.balloonOwner = owner
                    }
                }
            }
        }
    }

    /// Текст для увеличенной копии клавиши: только буквы и знаки, с учётом Shift.
    private func displayedText(of key: Key) -> String? {
        switch key.action {
        case .letter(let s): return shiftState == .off ? s : s.uppercased()
        case .symbol(let s): return s
        default: return nil
        }
    }

    private func hideBalloon(for touch: ObjectIdentifier) {
        guard balloonOwner == touch else { return }
        balloon.hide()
        balloonOwner = nil
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            let p = touch.location(in: self)
            if let start = ignoredTouches[id] {
                if distance(p, start) > swipeThreshold {  // второй палец пошёл по буквам: этот свайп потерян
                    ignoredTouches[id] = nil
                    report(.lost(reason: "второй палец"))
                }
                continue
            }
            guard let state = activeTouches[id] else { continue }
            if state.cursorMode {
                moveCursor(state, to: p, at: touch.timestamp)
                continue
            }
            if state.voiceHold { continue }  // голос включён: палец держит запись, клавиши под панелью
            state.maxDrift = max(state.maxDrift, distance(p, state.start))
            if state.onMic, state.maxDrift >= holdTolerance { keyView(for: state.placed)?.micHighlighted = false }
            if state.alternateShown || state.menuShown {
                balloon.select(atX: p.x)  // выбор дополнительной буквы или пункта меню движением пальца
                continue
            }
            if state.inStrip, let slot = state.slot {
                suggestionBar?.setSlotHighlighted(slot, !state.committed && !state.swiping && p.y < 0)
            }
            if state.committed {
                holdBackspace(state, at: p)
                continue
            }
            let samples = (event?.coalescedTouches(for: touch) ?? [touch]).map { ($0.location(in: self), $0.timestamp) }
            state.points += samples
            if !state.reachedLetters, samples.contains(where: { isOnLetter($0.0) }) {
                state.reachedLetters = true
            }
            if state.swiping {
                let predicted = (event?.predictedTouches(for: touch) ?? []).map { $0.location(in: self) }
                trail.append(samples, predicted: predicted)
                continue
            }
            if state.placed.key.action == .space, !state.reachedLetters {
                // свайп по пробелу вбок меняет язык, пока палец не поднялся на буквы; пробел при этом не ставится
                let dx = p.x - state.start.x, dy = p.y - state.start.y
                if abs(dx) > spaceSwipeThreshold, abs(dx) > abs(dy) {
                    state.committed = true
                    keyView(for: state.placed)?.isPressed = false
                    delegate?.keyboardView(self, didSwipeSpace: dx > 0 ? 1 : -1)
                    continue
                }
            }
            let moved = distance(p, state.start)
            if canSwipe(from: state), moved > swipeThreshold {
                beginSwipe(state, touch: touch)
            } else if state.trailShown {
                trail.append(samples, predicted: [])
            } else if canShowEarlyTrail(state), moved > earlyTrailThreshold {
                state.trailShown = true
                trail.begin(with: state.points)
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            ignoredTouches[id] = nil
            guard let state = activeTouches.removeValue(forKey: id) else { continue }
            state.stopTimers()
            keyView(for: state.placed)?.isPressed = false
            if state.onMic { keyView(for: state.placed)?.micHighlighted = false }
            if state.cursorMode {
                endCursorMode()
                continue
            }
            if state.voiceHold {
                delegate?.keyboardViewDidEndVoiceHold(self, cancelled: false)
                continue
            }
            let end = touch.location(in: self)
            if state.swiping {
                if let last = state.points.last, last.0 != end { state.points.append((end, touch.timestamp)) }
                trail.finish()
                delegate?.keyboardView(self, didFinishSwipe: makeGesture(state, releaseTime: touch.timestamp))
            } else {
                if state.trailShown { trail.cancel() }
                if state.menuShown {
                    // срабатывает выбранный пункт меню, язык при этом не меняется; если окошко уже занял
                    // другой палец, ничего не делаем: что выбрано, человек не видит
                    let items = GlobeMenuItem.allCases
                    if balloonOwner == id, items.indices.contains(balloon.selectedIndex) {
                        delegate?.keyboardView(self, didChooseGlobeMenu: items[balloon.selectedIndex])
                    }
                } else if state.alternateShown {
                    // печатается выбранная в окошке буква (строчная: заглавную делает TextInput по Shift);
                    // знак над буквой («Дополнительные символы») - первый в окошке, он печатается как клавиша знака
                    let key = state.placed.key
                    let options = key.alternatives?.options ?? []
                    let index = balloon.selectedIndex
                    if let hint = key.hint, index == 0 {
                        delegate?.keyboardView(self, didTap: Key(action: .symbol(hint), width: key.width), text: hint, at: nil)
                    } else if options.indices.contains(index) {
                        delegate?.keyboardView(self, didTap: key, text: options[index], at: geometry?.normalized(state.start))
                    }
                    if abs(end.y - state.start.y) > swipeThreshold { report(.lost(reason: "окошко")) }
                } else if state.inStrip {
                    finishStripTouch(state, at: end)
                } else if !state.committed {
                    finishPress(state, at: end)
                }
            }
            hideBalloon(for: id)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            ignoredTouches[id] = nil
            guard let state = activeTouches.removeValue(forKey: id) else { continue }
            if state.swiping { report(.lost(reason: "отмена")) }
            drop(state, owner: id)
        }
    }

    /// Свайп бывает только на буквенной странице. С клавиши буквы он начинается сразу, с соседних клавиш
    /// и с полоски над буквами - когда палец зашёл на буквы.
    private func canSwipe(from state: TouchState) -> Bool {
        guard layoutModel.page == .letters, !state.noSwipe else { return false }
        if state.placed.key.letter != nil, !state.inStrip { return true }
        return state.reachedLetters
    }

    /// Ранний след: только у касания буквы после паузы в наборе (при быстром наборе нажатиями он бы мелькал).
    private func canShowEarlyTrail(_ state: TouchState) -> Bool {
        state.placed.key.letter != nil && !state.inStrip && !state.afterFastTyping && canSwipe(from: state)
    }

    /// Палец на клавише буквы: на самой плашке, не в промежутке между клавишами.
    private func isOnLetter(_ point: CGPoint) -> Bool {
        guard let geometry else { return false }
        return geometry.keys.contains { $0.key.letter != nil && $0.frame.contains(point) }
    }

    private func beginSwipe(_ state: TouchState, touch: UITouch) {
        state.swiping = true
        state.stopTimers()  // окошко и стирание по удержанию больше не нужны
        keyView(for: state.placed)?.isPressed = false
        if state.inStrip, let slot = state.slot { suggestionBar?.setSlotHighlighted(slot, false) }
        hideBalloon(for: ObjectIdentifier(touch))
        if !state.trailShown { trail.begin(with: state.points) }
        state.trailShown = true
        if state.inStrip || state.placed.key.letter == nil { report(.saved(from: originName(state))) }
        delegate?.keyboardViewDidBeginSwipe(self)
    }

    /// Второй палец опустился, пока этот ещё на клавише: нажатие засчитывается сразу, чтобы не путать
    /// порядок букв. Касание полоски над буквами остаётся нажатием строки, но свайпом уже не станет.
    private func commitPress(_ state: TouchState) {
        if canSwipe(from: state), state.maxDrift > earlyTrailThreshold { report(.lost(reason: "второй палец")) }
        if state.trailShown {
            trail.cancel()
            state.trailShown = false
        }
        if state.inStrip {
            state.noSwipe = true
        } else {
            commitTap(state)
        }
    }

    /// Палец поднят, свайпа не было: клавиша срабатывает. Если касание соседней клавиши заехало на буквы
    /// и палец поднят не на ней самой, это не нажатие, а не начавшийся свайп: ничего не делаем.
    private func finishPress(_ state: TouchState, at end: CGPoint) {
        if state.placed.key.letter == nil, state.reachedLetters, !state.placed.cell.contains(end) {
            report(.lost(reason: "коротко"))
            return
        }
        if state.placed.key.letter != nil, let landed = geometry?.key(at: end), landed.key.letter != nil,
           landed.frame != state.placed.frame {
            report(.slidTap)
        }
        commitTap(state)
    }

    /// Касание полоски над буквами: вариант строки под пальцем подсвечивается, долгое нажатие на нём
    /// работает, как у самой строки (0,5 с, палец на месте).
    private func beginStripTouch(_ state: TouchState) {
        guard let bar = suggestionBar, let slot = bar.slotIndex(at: convert(state.start, to: bar)) else { return }
        state.slot = slot
        bar.setSlotHighlighted(slot, true)
        state.longPressTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self, weak state] _ in
            guard let self, let state, !state.swiping, !state.committed, state.maxDrift < self.holdTolerance else { return }
            state.committed = true
            self.suggestionBar?.setSlotHighlighted(slot, false)
            self.suggestionBar?.longPress(slot: slot)
        }
    }

    /// Касание полоски не стало свайпом: вариант выбирается, только если палец поднят на самой строке
    /// над тем же вариантом (как у кнопок строки).
    private func finishStripTouch(_ state: TouchState, at end: CGPoint) {
        if state.reachedLetters, !state.noSwipe { report(.lost(reason: "коротко")) }
        guard let slot = state.slot, let bar = suggestionBar else { return }
        bar.setSlotHighlighted(slot, false)
        if !state.committed { bar.release(slot: slot, at: convert(end, to: bar)) }
    }

    /// «Стереть» срабатывает при отпускании, чтобы промах мимо «э» и «ю» в начале свайпа ничего не стирал.
    /// Если палец стоит на месте, первое стирание через 0,15 с, повтор, как и раньше, с 0,45 с каждые 0,08 с.
    private func startBackspaceHold(_ state: TouchState) {
        let key = state.placed.key
        state.longPressTimer = Timer.scheduledTimer(withTimeInterval: Self.backspaceHoldDelay, repeats: false) { [weak self, weak state] _ in
            guard let self, let state, !state.swiping, !state.committed, state.maxDrift < self.holdTolerance else { return }
            state.committed = true
            self.lastKeyTime = ProcessInfo.processInfo.systemUptime
            self.delegate?.keyboardView(self, didTap: key, text: nil, at: nil)
            let wait = Self.backspaceRepeatDelay - Self.backspaceHoldDelay
            state.repeatTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self, weak state] _ in
                guard let self, let state else { return }
                state.repeatTimer = Timer.scheduledTimer(withTimeInterval: Self.backspaceRepeatInterval, repeats: true) { [weak self] _ in
                    guard let self else { return }
                    self.delegate?.keyboardView(self, didTap: key, text: nil, at: nil)
                    self.onKeyDown?(key, true)
                }
            }
        }
    }

    /// «Стереть» уже стирает по удержанию: повтор останавливается, когда палец ушёл с клавиши дальше
    /// чем на полклавиши.
    private func holdBackspace(_ state: TouchState, at point: CGPoint) {
        guard state.placed.key.action == .backspace, let timer = state.repeatTimer else { return }
        let margin = (geometry?.unit ?? 34) / 2
        guard !state.placed.cell.insetBy(dx: -margin, dy: -margin).contains(point) else { return }
        timer.invalidate()
        state.repeatTimer = nil
        if isOnLetter(point) { report(.lost(reason: "стереть держали")) }
    }

    // MARK: - Глобус

    /// Глобус держат, не двигая палец: через 0,4 с над ним меню:
    /// настройки (выбраны сразу), свернуть клавиатуру, закрыть. Отпустили раньше - смена языка;
    /// повели вверх на буквы - свайп слова, как с соседних клавиш.
    private func startGlobeMenuHold(_ state: TouchState) {
        guard let touch = state.touch else { return }
        let owner = ObjectIdentifier(touch)
        state.longPressTimer = Timer.scheduledTimer(withTimeInterval: Self.globeMenuDelay, repeats: false) { [weak self, weak state] _ in
            guard let self, let state, !state.swiping, !state.committed, !state.trailShown,
                  state.maxDrift < self.holdTolerance else { return }
            state.menuShown = true
            self.onKeyHeld?()
            self.balloon.showMenu(symbols: GlobeMenuItem.allCases.map(\.symbolName), selected: 0,
                                  keyFrame: state.placed.frame, containerWidth: self.bounds.width)
            self.balloonOwner = owner
        }
    }

    // MARK: - Голос

    /// Значок микрофона - правая часть пробела (и промежуток справа от пробела).
    private func isOnMic(_ placed: PlacedKey, at point: CGPoint) -> Bool {
        placed.key.action == .space && point.x >= placed.frame.maxX - KeyCapView.micWidth(for: placed.frame.width)
    }

    /// Значок микрофона держат, не двигая палец: через 0,38 с голосовой ввод. Отпустили раньше - обычный пробел,
    /// повели вбок - смена языка, вверх на буквы - свайп слова, как с любого места пробела.
    private func startVoiceHold(_ state: TouchState) {
        state.voiceTimer = Timer.scheduledTimer(withTimeInterval: Self.voiceHoldDelay, repeats: false) { [weak self, weak state] _ in
            guard let self, let state, state.touch != nil, !state.swiping, !state.committed, !state.trailShown,
                  state.maxDrift < self.holdTolerance else { return }
            state.voiceHold = true
            state.committed = true  // пробел при отпускании уже не ставится
            state.noSwipe = true
            self.keyView(for: state.placed)?.micHighlighted = false
            self.delegate?.keyboardViewDidBeginVoiceHold(self)
        }
    }

    // MARK: - Режим курсора

    /// Пробел держат, не двигая палец: через 0,4 с режим курсора, как у системной клавиатуры.
    /// Сдвиг раньше - по-прежнему смена языка (вбок по пробелу) или свайп слова (вверх на буквы).
    private func startCursorHold(_ state: TouchState) {
        state.cursorTimer = Timer.scheduledTimer(withTimeInterval: Self.cursorHoldDelay, repeats: false) { [weak self, weak state] _ in
            guard let self, let state, let touch = state.touch, !state.swiping, !state.committed, !state.trailShown,
                  state.maxDrift < self.holdTolerance else { return }
            self.beginCursorMode(state, at: touch.location(in: self), time: touch.timestamp)
        }
    }

    private func beginCursorMode(_ state: TouchState, at point: CGPoint, time: TimeInterval) {
        state.cursorMode = true
        state.committed = true  // пробел при отпускании уже не ставится
        state.noSwipe = true
        state.cursorPoint = point
        state.cursorTime = time
        keyView(for: state.placed)?.isPressed = false
        setCursorDimmed(true)
        delegate?.keyboardViewDidBeginCursorMode(self)
    }

    private func moveCursor(_ state: TouchState, to point: CGPoint, at time: TimeInterval) {
        let step = state.cursorPad.feed(dx: point.x - state.cursorPoint.x, dy: point.y - state.cursorPoint.y,
                                        dt: time - state.cursorTime)
        state.cursorPoint = point
        state.cursorTime = time
        guard step.columns != 0 || step.lines != 0 else { return }
        delegate?.keyboardView(self, didMoveCursorColumns: step.columns, lines: step.lines)
    }

    private func endCursorMode() {
        setCursorDimmed(false)
        delegate?.keyboardViewDidEndCursorMode(self)
    }

    /// В режиме курсора клавиши гаснут: видно, что клавиатура сейчас тачпад.
    private func setCursorDimmed(_ dimmed: Bool) {
        guard cursorDimmed != dimmed else { return }
        cursorDimmed = dimmed
        let alpha: CGFloat = dimmed ? Self.cursorDimAlpha : 1
        UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.keyViews.forEach { $0.alpha = alpha }
        }
    }

    /// Касание кончилось ничем: таймеры, подсветка, окошко и след убираются, начатый свайп отменяется.
    private func drop(_ state: TouchState, owner: ObjectIdentifier) {
        state.stopTimers()
        if state.cursorMode { endCursorMode() }
        if state.voiceHold { delegate?.keyboardViewDidEndVoiceHold(self, cancelled: true) }
        keyView(for: state.placed)?.isPressed = false
        if state.onMic { keyView(for: state.placed)?.micHighlighted = false }
        if state.inStrip, let slot = state.slot { suggestionBar?.setSlotHighlighted(slot, false) }
        hideBalloon(for: owner)
        if state.swiping {
            trail.cancel()
            delegate?.keyboardViewDidCancelSwipe(self)
        } else if state.trailShown {
            trail.cancel()
        }
    }

    /// Страховка от залипшего касания: если система не сообщила о конце касания (UITouch уже нет или он
    /// кончился раньше нового), оно убирается, иначе зависший свайп не давал бы печатать до перезапуска.
    /// Касание, кончившееся в том же событии, в котором началось новое, не трогаем: его конец ещё придёт.
    private func dropForgottenTouches(now: TimeInterval?) {
        let forgotten = activeTouches.filter { entry in
            guard let touch = entry.value.touch else { return true }
            guard touch.phase == .ended || touch.phase == .cancelled, let now else { return false }
            return now - touch.timestamp > 0.1
        }
        for (id, state) in forgotten {
            activeTouches[id] = nil
            drop(state, owner: id)
            report(.staleTouch)
        }
    }

    /// Сколько касание шло до клавиатуры (у краёв экрана iOS может его задерживать): только для отладки.
    private func reportDelay(of touch: UITouch, at point: CGPoint) {
        guard onSwipeStartEvent != nil else { return }
        let ms = (CACurrentMediaTime() - touch.timestamp) * 1000
        report(.delay(ms: ms, atEdge: point.x < 24 || point.x > bounds.width - 24))
    }

    private func report(_ event: SwipeStartEvent) {
        onSwipeStartEvent?(event)
    }

    /// Откуда начался свайп, если не с буквы: для отладочного счётчика.
    private func originName(_ state: TouchState) -> String {
        if state.inStrip { return "полоска" }
        switch state.placed.key.action {
        case .space: return "пробел"
        case .shift: return "Shift"
        case .backspace: return "стереть"
        case .returnKey: return "ввод"
        case .page: return "123"
        case .globe: return "глобус"
        case .letter(let s), .symbol(let s): return s
        }
    }

    private func commitTap(_ state: TouchState) {
        state.committed = true
        state.longPressTimer?.invalidate()
        lastKeyTime = ProcessInfo.processInfo.systemUptime
        let key = state.placed.key
        switch key.action {
        case .letter(let s), .symbol(let s):
            delegate?.keyboardView(self, didTap: key, text: s, at: geometry?.normalized(state.start))
        default:
            delegate?.keyboardView(self, didTap: key, text: nil, at: nil)
        }
    }

    private func makeGesture(_ state: TouchState, releaseTime: TimeInterval) -> SwipeGesture {
        var gesture = SwipeGesture()
        gesture.releaseTime = releaseTime
        guard let geometry else { return gesture }
        // свайп с Shift или «стереть»: кусок пути до первой точки на плашке буквы движку не отдаётся,
        // иначе начало пути на «стереть» движок относит к соседней «ю» («это» становилось «юто»)
        var points = state.points[...]
        let action = state.placed.key.action
        if action == .shift || action == .backspace, let first = points.firstIndex(where: { isOnLetter($0.0) }) {
            points = points[first...]
        }
        guard let t0 = points.first?.1 else { return gesture }
        gesture.x.reserveCapacity(points.count)
        gesture.y.reserveCapacity(points.count)
        gesture.t.reserveCapacity(points.count)
        // начало пути на строке подсказок или в нижнем ряду прижимается к краю буквенных рядов:
        // первой движок считает букву прямо под или над точкой касания
        let area = geometry.lettersArea
        var leading = true
        for (point, time) in points {
            var p = point
            if leading {
                if p.y >= area.minY, p.y <= area.maxY {
                    leading = false
                } else {
                    p.y = min(max(p.y, area.minY), area.maxY)
                }
            }
            let n = geometry.normalized(p)
            gesture.x.append(Float(n.x))
            gesture.y.append(Float(n.y))
            gesture.t.append(Float((time - t0) * 1000))
        }
        return gesture
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
}

/// Одна клавиша на экране. На пробеле - название языка и стрелки по краям: по пробелу можно провести вбок;
/// справа на пробеле значок микрофона: его держат для голосового ввода.
private final class KeyCapView: UIView {
    let key: Key
    private let label = UILabel()
    private let icon = UIImageView()
    /// Знак мелко над буквой («Дополнительные символы»): сверху по центру, буква тогда чуть ниже середины.
    private var hintLabel: UILabel?
    private var arrows: [UIImageView] = []
    private var mic: UIImageView?
    private var micBackground: UIView?
    /// Шестерёнка в углу глобуса: удержание открывает меню с настройками.
    private var badge: UIImageView?
    private var theme = KeyboardTheme.make(dark: false)

    var isPressed = false {
        didSet { if isPressed != oldValue { updateColors() } }
    }

    /// Значок микрофона держат: светлая плашка под ним, значок крупнее.
    var micHighlighted = false {
        didSet { if micHighlighted != oldValue { updateMic(animated: true) } }
    }

    /// Ширина значка микрофона справа на пробеле (касание в ней - голос), pt.
    static func micWidth(for width: CGFloat) -> CGFloat { min(46, width * 0.3) }

    private var isFunction: Bool {
        switch key.action {
        case .shift, .backspace, .returnKey, .globe, .page: return true
        default: return false
        }
    }

    init(key: Key) {
        self.key = key
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.cornerRadius = 6
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowRadius = 0
        layer.shadowOpacity = 1
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        icon.contentMode = .center
        addSubview(label)
        addSubview(icon)
        if let hint = key.hint {
            let hintLabel = UILabel()
            hintLabel.text = hint
            hintLabel.textAlignment = .center
            addSubview(hintLabel)
            self.hintLabel = hintLabel
        }
        if key.action == .space {
            let config = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            arrows = ["chevron.left", "chevron.right"].map { name in
                let arrow = UIImageView(image: UIImage(systemName: name, withConfiguration: config))
                arrow.contentMode = .center
                addSubview(arrow)
                return arrow
            }
            let micBackground = UIView()
            micBackground.layer.cornerRadius = 6
            micBackground.alpha = 0
            addSubview(micBackground)
            let mic = UIImageView(image: UIImage(systemName: "mic", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)))
            mic.contentMode = .center
            addSubview(mic)
            self.mic = mic
            self.micBackground = micBackground
        }
        if key.action == .globe {
            // маленькая шестерёнка в правом верхнем углу
            let config = UIImage.SymbolConfiguration(pointSize: 8, weight: .semibold)
            let badge = UIImageView(image: UIImage(systemName: "gearshape.fill", withConfiguration: config))
            badge.contentMode = .center
            addSubview(badge)
            self.badge = badge
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) не используется") }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 2, dy: 0)
        icon.frame = bounds
        if let hintLabel {
            // как на образце: середина знака на 0,155 высоты плашки, буква ниже середины на 0,1 высоты
            let center = bounds.height * 0.155
            hintLabel.frame = CGRect(x: 2, y: center - 7, width: bounds.width - 4, height: 14)
            label.frame = label.frame.offsetBy(dx: 0, dy: bounds.height * 0.1)
        }
        badge?.frame = CGRect(x: bounds.width - 13, y: 4, width: 10, height: 10)
        if arrows.count == 2 {
            // стрелки вплотную к названию языка: «‹ English ›»; справа значок микрофона,
            // поэтому название сдвинуто влево
            let arrowWidth: CGFloat = 12, gap: CGFloat = 6
            let micWidth = Self.micWidth(for: bounds.width)
            let shift = min(30, micWidth * 0.65)
            let textWidth = max(0, min(label.intrinsicContentSize.width, bounds.width - 2 * (arrowWidth + gap) - 8 - 2 * shift))
            label.frame = CGRect(x: (bounds.width - shift - textWidth) / 2, y: 0, width: textWidth, height: bounds.height)
            arrows[0].frame = CGRect(x: label.frame.minX - gap - arrowWidth, y: 0, width: arrowWidth, height: bounds.height)
            arrows[1].frame = CGRect(x: label.frame.maxX + gap, y: 0, width: arrowWidth, height: bounds.height)
            if let mic, let micBackground {
                mic.bounds = CGRect(x: 0, y: 0, width: micWidth, height: bounds.height)
                mic.center = CGPoint(x: bounds.width - micWidth / 2, y: bounds.height / 2)
                micBackground.frame = CGRect(x: bounds.width - micWidth, y: 0, width: micWidth, height: bounds.height)
            }
        }
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
    }

    func apply(_ theme: KeyboardTheme) {
        self.theme = theme
        let label = key.action == .returnKey ? theme.returnKeyLabel : theme.keyLabel
        self.label.textColor = label
        icon.tintColor = label
        arrows.forEach { $0.tintColor = theme.keyLabel.withAlphaComponent(0.55) }
        badge?.tintColor = theme.keyLabel.withAlphaComponent(0.55)
        hintLabel?.textColor = theme.keyLabel.withAlphaComponent(0.6)
        layer.shadowColor = theme.keyShadow.cgColor
        updateColors()
        updateMic(animated: false)
    }

    private func updateMic(animated: Bool) {
        guard let mic, let micBackground else { return }
        let on = micHighlighted
        micBackground.backgroundColor = theme.letterKeyPressed
        mic.tintColor = on ? theme.keyLabel : theme.keyLabel.withAlphaComponent(0.6)
        let changes = {
            micBackground.alpha = on ? 1 : 0
            mic.transform = on ? CGAffineTransform(scaleX: 1.2, y: 1.2) : .identity
        }
        if animated {
            UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: changes)
        } else {
            changes()
        }
    }

    func update(shift: ShiftState, returnTitle: String?, letterFont: UIFont, language: KeyboardLanguage) {
        var text: String?
        var symbol: String?
        let small = UIFont.systemFont(ofSize: 16, weight: .regular)
        label.font = letterFont
        hintLabel?.font = .systemFont(ofSize: max(8, letterFont.pointSize * 0.4), weight: .semibold)
        // на низкой плашке (альбомная ориентация) буква под знаком не крупнее 0,55 высоты плашки,
        // иначе заглавная «Й» задевает знак
        if hintLabel != nil, bounds.height > 0, letterFont.pointSize > bounds.height * 0.55 {
            label.font = letterFont.withSize(bounds.height * 0.55)
        }
        switch key.action {
        case .letter(let s): text = shift == .off ? s : s.uppercased()
        case .symbol(let s): text = s
        case .shift: symbol = shift == .off ? "shift" : (shift == .on ? "shift.fill" : "capslock.fill")
        case .backspace: symbol = "delete.left"
        case .space: text = language.displayName; label.font = .systemFont(ofSize: 17, weight: .regular)
        case .returnKey:
            if let returnTitle { text = returnTitle; label.font = small } else { symbol = "return" }
        case .globe: symbol = "globe"
        case .page(let page):
            switch page {
            case .letters: text = language.lettersPageLabel
            case .symbols: text = "123"
            case .moreSymbols: text = "#+="
            }
            label.font = small
        }
        if label.text != text {
            label.text = text
            setNeedsLayout()  // у пробела стрелки встают по ширине названия
        }
        icon.image = symbol.map { UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .regular)) } ?? nil
    }

    private func updateColors() {
        switch key.action {
        case .returnKey:
            backgroundColor = isPressed ? theme.returnKeyPressed : theme.returnKey
        case _ where isFunction:
            backgroundColor = isPressed ? theme.functionKeyPressed : theme.functionKey
        default:
            backgroundColor = isPressed ? theme.letterKeyPressed : theme.letterKey
        }
    }
}
