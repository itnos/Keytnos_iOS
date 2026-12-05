import UIKit

/// Курсор по тексту поля в режиме курсора (палец держит пробел, вся клавиатура - тачпад).
///
/// Сторонняя клавиатура видит только текст рядом с курсором и двигает курсор только на N единиц UTF-16
/// (adjustTextPosition). Сколько текста видно, решает поле: UITextView в iOS 26.4 (симулятор, 05.12) даёт
/// текущее предложение, иногда и предыдущее, а после курсора - только до конца абзаца; у курсора в конце
/// абзаца текста после него нет совсем. Новый текст после сдвига поле сообщает не сразу (около 10 мс).
/// Ширины поля, его строк и переносов клавиатура не знает. Поэтому курсор ведётся по снимку текста:
/// - снимок берётся при первом сдвиге, место курсора в нём считается здесь, без ожидания поля;
/// - вбок шаг - один знак, как его видит человек: эмодзи и буква со знаком - один шаг, хотя в UTF-16
///   это 2 единицы и больше;
/// - вверх и вниз - по строкам, на которые снимок разбился бы в поле шириной lineWidth шрифтом 17 pt
///   (примерно на строку, ширина подогнана под поле Telegram). Строки,
///   разделённые вводом, точные, переносы внутри абзаца - примерные (точнее, когда в снимке есть начало
///   абзаца). Курсор держит свою горизонталь, пока идёт по строкам, как в редакторах;
/// - у края снимка поле спрашивается снова, когда оно уже показывает курсор там же, где снимок: его текст
///   за краем добавляется к снимку. Шаги, которым не хватило снимка, не пропадают: курсор встаёт на край
///   снимка и идёт дальше, когда поле сообщит текст за ним (fieldDidChange);
/// - после конца абзаца поле текста не даёт: курсор шагает туда вслепую на одну единицу (перевод строки)
///   и ждёт, что покажет поле. Не сдвинулся за 0,15 с - это конец текста. Дальше вслепую курсор не идёт:
///   в части полей (Safari) сдвиг за конец текста отбрасывается целиком, и место курсора разошлось бы
///   со снимком.
final class CursorMover {
    /// Поле ввода уже клавиатуры на столько pt: Telegram на iPhone 17 Pro, текст с 66 по 312 pt при ширине 402
    /// (по снимку экрана).
    static let fieldInset: CGFloat = 156
    static let font = UIFont.systemFont(ofSize: 17)
    /// Ближе этого к краю снимка (в единицах UTF-16) курсор просит у поля текст заново.
    private static let edgeMargin = 160
    /// Сколько единиц UTF-16 по обе стороны курсора сверять с полем, прежде чем взять его текст.
    private static let matchLength = 40
    /// Столько ждать, что поле сдвинет курсор за конец абзаца (обычно отвечает за 10 мс).
    private static let blindTimeout: TimeInterval = 0.15

    private let proxy: UITextDocumentProxy
    private var text = ""
    private var ns: NSString = ""
    /// Курсор в снимке, в единицах UTF-16 (всегда на границе знака).
    private var offset = 0
    /// Горизонталь, которую курсор держит при ходьбе по строкам; сдвиг вбок её сбрасывает.
    private var stickyX: CGFloat?
    /// Шаги, которые курсор ещё не сделал: он стоит на краю снимка и ждёт, пока поле даст текст дальше.
    private var queuedColumns = 0
    private var queuedLines = 0
    /// После шага на строку через ввод курсор встаёт на свою горизонталь в новой строке.
    private var alignPending = false
    /// Шаг вслепую за конец абзаца, на который поле ещё не ответило.
    private var blindStep: BlindStep?
    private struct BlindStep {
        /// Снимок перед курсором до шага (до 40 единиц UTF-16): по нему видно, что поле перешло через ввод.
        let tail: [UInt16]
        let time: TimeInterval
        /// Шаг ради строки вниз (иначе ради знака вправо).
        let line: Bool
    }
    /// Шаг вслепую поле не сделало: за концом снимка текста нет. Новый снимок это забывает.
    private var atTextEnd = false

    private let storage = NSTextStorage()
    private let layoutManager = NSLayoutManager()
    private let container: NSTextContainer
    /// Строки снимка в поле шириной lineWidth; пусто - ещё не разбит.
    private var lines: [Line] = []
    private struct Line {
        let rect: CGRect
        let range: NSRange
    }

    init(proxy: UITextDocumentProxy, lineWidth: CGFloat) {
        self.proxy = proxy
        container = NSTextContainer(size: CGSize(width: lineWidth, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byWordWrapping
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        // Выделенное (iOS выделяет слово с опечаткой по нажатию) поле не отдаёт ни до, ни после курсора.
        // Первый сдвиг снимает выделение и считается от его конца: курсор в снимке - за выделенным.
        let selected = proxy.selectedText ?? ""
        setSnapshot(before: (proxy.documentContextBeforeInput ?? "") + selected, after: proxy.documentContextAfterInput ?? "")
    }

    /// Буквы слова вокруг курсора: до него и после него (пусто - курсор не в слове и не у слова).
    var wordAroundCursor: (before: String, after: String) {
        let index = String.Index(utf16Offset: offset, in: text)
        let before = text[..<index].reversed().prefix { $0.isLetter }
        let after = text[index...].prefix { $0.isLetter }
        return (String(before.reversed()), String(after))
    }

    /// Текст снимка перед курсором: по нему решается, нужна ли заглавная.
    var textBeforeCursor: String {
        String(text[..<String.Index(utf16Offset: offset, in: text)])
    }

    /// Сдвинуть курсор на columns знаков (плюс - вправо) и lines строк (плюс - вниз).
    /// Возвращает true, если курсор сдвинулся.
    @discardableResult
    func move(columns: Int, lines lineCount: Int) -> Bool {
        queuedColumns += columns
        queuedLines += lineCount
        if atTextEnd {  // в конце текста шаги вправо и вниз пропадают: обратное движение сразу двигает курсор
            queuedColumns = min(queuedColumns, 0)
            queuedLines = min(queuedLines, 0)
        }
        return flush()
    }

    /// Поле сообщило текст у курсора: курсор, который ждал у края снимка, идёт дальше.
    /// Возвращает true, если курсор сдвинулся.
    @discardableResult
    func fieldDidChange() -> Bool {
        guard queuedColumns != 0 || queuedLines != 0 || blindStep != nil else { return false }
        return flush()
    }

    /// Сделать накопленные шаги: внутри снимка сразу, за его краем - когда поле даст текст.
    private func flush() -> Bool {
        if let step = blindStep {
            guard resolveBlindStep(step) else { return false }  // поле ещё не ответило на шаг вслепую
        }
        extendIfNeeded()
        let start = offset
        applyQueued()
        if offset != start {
            proxy.adjustTextPosition(byCharacterOffset: offset - start)
            return true
        }
        guard queuedColumns != 0 || queuedLines != 0 else { return false }
        return stepOverEdge()
    }

    /// Шаги внутри снимка. Что упирается в край снимка, остаётся в очереди, а курсор встаёт на этот край.
    private func applyQueued() {
        if alignPending {
            alignPending = false
            if lines.isEmpty { layoutLines() }
            if let current = lineIndex(of: offset), let x = stickyX {
                offset = closestOffset(inLine: current, toX: x)
            }
        }
        if queuedColumns != 0 {
            stickyX = nil
            queuedColumns = stepColumns(queuedColumns)
            guard queuedColumns == 0 else { return }  // упёрлись в край: строки подождут
        }
        if queuedLines != 0 {
            queuedLines = stepLines(queuedLines)
        }
    }

    // MARK: - Снимок

    private func setSnapshot(before: String, after: String) {
        text = before + after
        ns = text as NSString
        offset = before.utf16.count
        lines = []
        atTextEnd = false
    }

    /// Текст поля у курсора, если поле уже показывает курсор там же, где снимок: по обе стороны курсора
    /// совпадает до 40 единиц UTF-16 (сколько есть у обоих). nil - поле ещё не догнало сдвиги.
    private func fieldText() -> (before: String, after: String)? {
        let before = proxy.documentContextBeforeInput ?? ""
        let after = proxy.documentContextAfterInput ?? ""
        let index = String.Index(utf16Offset: offset, in: text)
        let mineBefore = text[..<index].utf16.suffix(Self.matchLength)
        let mineAfter = text[index...].utf16.prefix(Self.matchLength)
        let countBefore = min(mineBefore.count, before.utf16.count)
        let countAfter = min(mineAfter.count, after.utf16.count)
        guard before.utf16.suffix(countBefore).elementsEqual(mineBefore.suffix(countBefore)),
              after.utf16.prefix(countAfter).elementsEqual(mineAfter.prefix(countAfter)) else { return nil }
        return (before, after)
    }

    /// Курсор близко к краю снимка: если поле показывает курсор там же, где снимок, и даёт за этим краем
    /// больше текста, этот текст добавляется к снимку (что снимок знал дальше поля, остаётся).
    private func extendIfNeeded() {
        let length = ns.length
        let nearStart = offset < Self.edgeMargin
        let nearEnd = length - offset < Self.edgeMargin
        guard nearStart || nearEnd, let field = fieldText() else { return }
        let index = String.Index(utf16Offset: offset, in: text)
        let mineBefore = String(text[..<index]), mineAfter = String(text[index...])
        let moreBefore = nearStart && field.before.utf16.count > mineBefore.utf16.count
        let moreAfter = nearEnd && field.after.utf16.count > mineAfter.utf16.count
        guard moreBefore || moreAfter else { return }
        setSnapshot(before: moreBefore ? field.before : mineBefore, after: moreAfter ? field.after : mineAfter)
    }

    /// Курсор стоит на краю снимка, а шаги идут за край. Поле ещё не догнало - ждём его (fieldDidChange).
    /// Догнало и текста за краем не даёт: в начале снимка это начало текста, шаги назад пропадают;
    /// в конце - конец абзаца или текста, курсор шагает вслепую на одну единицу.
    private func stepOverEdge() -> Bool {
        let forward = queuedColumns > 0 || (queuedColumns == 0 && queuedLines > 0)
        guard let field = fieldText() else { return false }
        if !forward {
            guard offset == 0, field.before.isEmpty else { return false }
            queuedColumns = max(queuedColumns, 0)
            queuedLines = max(queuedLines, 0)
            return false
        }
        guard offset == ns.length, field.after.isEmpty else { return false }
        guard !atTextEnd else {
            queuedColumns = min(queuedColumns, 0)
            queuedLines = min(queuedLines, 0)
            return false
        }
        blindStep = BlindStep(tail: Array(text.utf16.suffix(Self.matchLength)),
                              time: ProcessInfo.processInfo.systemUptime, line: queuedColumns == 0)
        proxy.adjustTextPosition(byCharacterOffset: 1)
        return true
    }

    /// Ответ поля на шаг вслепую. Перед курсором встал перевод строки, а перед ним прежний конец снимка -
    /// курсор в начале следующего абзаца: снимок дополняется текстом поля, шаг засчитывается. Поле молчит
    /// дольше 0,15 с - текста дальше нет. Возвращает false, пока ответа нет.
    private func resolveBlindStep(_ step: BlindStep) -> Bool {
        let before = proxy.documentContextBeforeInput ?? ""
        if let last = before.last, last.isNewline {
            let rest = before.dropLast().utf16
            let count = min(step.tail.count, rest.count)
            if rest.suffix(count).elementsEqual(step.tail.suffix(count)) {
                blindStep = nil
                let after = proxy.documentContextAfterInput ?? ""
                let mine = text + String(last)
                setSnapshot(before: before.utf16.count > mine.utf16.count ? before : mine, after: after)
                if step.line {
                    queuedLines -= 1
                    alignPending = true
                } else {
                    queuedColumns -= 1
                }
                return true
            }
        }
        guard ProcessInfo.processInfo.systemUptime - step.time > Self.blindTimeout else { return false }
        blindStep = nil
        atTextEnd = true
        queuedColumns = min(queuedColumns, 0)
        queuedLines = min(queuedLines, 0)
        return true
    }

    // MARK: - Вбок

    /// Шаги вбок внутри снимка. Возвращает, сколько шагов не хватило снимка (курсор стоит на его краю).
    private func stepColumns(_ count: Int) -> Int {
        var index = String.Index(utf16Offset: offset, in: text)
        var left = count
        while left > 0, index < text.endIndex {
            index = text.index(after: index)
            left -= 1
        }
        while left < 0, index > text.startIndex {
            index = text.index(before: index)
            left += 1
        }
        offset = index.utf16Offset(in: text)
        return left
    }

    // MARK: - Вверх и вниз

    /// Шаги по строкам внутри снимка. Если нужная строка за краем снимка, курсор встаёт на этот край
    /// (начало или конец снимка), а возвращается, сколько строк осталось пройти.
    private func stepLines(_ count: Int) -> Int {
        if lines.isEmpty { layoutLines() }
        guard let current = lineIndex(of: offset) else { return 0 }
        let x = stickyX ?? caretX(at: offset, in: lines[current])
        stickyX = x
        let target = current + count
        if target < 0 {
            offset = 0
            return target
        }
        if target > lines.count - 1 {
            offset = ns.length
            return target - (lines.count - 1)
        }
        offset = closestOffset(inLine: target, toX: x)
        return 0
    }

    /// Разбить снимок на строки, как в поле шириной container.size.width.
    private func layoutLines() {
        storage.setAttributedString(NSAttributedString(string: text, attributes: [.font: Self.font]))
        layoutManager.ensureLayout(for: container)
        var result: [Line] = []
        let manager = layoutManager
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { rect, _, _, glyphs, _ in
            result.append(Line(rect: rect, range: manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)))
        }
        // пустая строка после ввода в конце текста (или пустой текст): курсор может стоять и там
        let extra = manager.extraLineFragmentRect
        if extra.height > 0 {
            result.append(Line(rect: extra, range: NSRange(location: ns.length, length: 0)))
        }
        lines = result
    }

    /// Строка, в которой стоит курсор: конец перенесённой строки - уже начало следующей,
    /// конец текста - последняя строка.
    private func lineIndex(of offset: Int) -> Int? {
        if let index = lines.firstIndex(where: { offset >= $0.range.location && offset < NSMaxRange($0.range) }) {
            return index
        }
        return lines.isEmpty ? nil : lines.count - 1
    }

    /// Горизонталь курсора: начало строки или правый край знака перед курсором.
    private func caretX(at offset: Int, in line: Line) -> CGFloat {
        guard offset > line.range.location else { return line.rect.minX }
        let previous = ns.rangeOfComposedCharacterSequence(at: offset - 1)
        let glyphs = layoutManager.glyphRange(forCharacterRange: previous, actualCharacterRange: nil)
        return layoutManager.boundingRect(forGlyphRange: glyphs, in: container).maxX
    }

    /// Место в строке, ближайшее к горизонтали x. В строке курсор встаёт перед любым её знаком;
    /// после последнего знака - только в последней строке (в остальных это начало следующей строки,
    /// а перед вводом или пробелом переноса курсор встаёт перед ними).
    private func closestOffset(inLine index: Int, toX x: CGFloat) -> Int {
        let line = lines[index]
        var candidates: [Int] = []
        if let range = Range(line.range, in: text) {
            var i = range.lowerBound
            while i < range.upperBound {
                candidates.append(i.utf16Offset(in: text))
                i = text.index(after: i)
            }
        }
        if index == lines.count - 1 { candidates.append(ns.length) }
        var best = candidates.first ?? line.range.location
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for candidate in candidates {
            let distance = abs(caretX(at: candidate, in: line) - x)
            if distance < bestDistance {
                best = candidate
                bestDistance = distance
            }
        }
        return best
    }
}

/// Движение пальца в режиме курсора - шаги курсора.
/// Вбок: знак на 10 pt; быстрый палец разгоняет курсор до 3 знаков на те же 10 pt (от 150 до 900 pt/s).
/// Вверх и вниз: строка на 36 pt. Палец, который идёт в основном вбок, всё равно немного гуляет по высоте,
/// а идущий вверх или вниз - вбок: такой побочный сдвиг считается за четверть, чтобы курсор не прыгал
/// на соседнюю строку и не сбивался с места при ходьбе по строкам.
struct CursorTrackpad {
    static let pointsPerColumn: CGFloat = 10
    static let pointsPerLine: CGFloat = 36
    static let slowSpeed: CGFloat = 150
    static let fastSpeed: CGFloat = 900
    static let maxBoost: CGFloat = 3

    private var restX: CGFloat = 0
    private var restY: CGFloat = 0
    /// Сглаженная скорость пальца вбок, pt/s.
    private var speed: CGFloat = 0
    /// Сглаженное направление движения: какой сдвиг главный, а какой побочный.
    private var directionX: CGFloat = 0
    private var directionY: CGFloat = 0

    /// dx, dy - сдвиг пальца с прошлого раза, pt; dt - сколько прошло, с.
    mutating func feed(dx: CGFloat, dy: CGFloat, dt: TimeInterval) -> (columns: Int, lines: Int) {
        if dt > 0.001 {
            let instant = min(abs(dx) / CGFloat(dt), 4000)
            // после паузы скорость считается заново, иначе сглаживание: один рывок не разгоняет
            speed = dt > 0.1 ? instant : speed + (instant - speed) * 0.4
        }
        directionX += (dx - directionX) * 0.3
        directionY += (dy - directionY) * 0.3
        let mostlyVertical = abs(directionY) > abs(directionX) * 2
        let mostlyHorizontal = abs(directionX) > abs(directionY) * 2
        let ramp = min(max((speed - Self.slowSpeed) / (Self.fastSpeed - Self.slowSpeed), 0), 1)
        let boost = 1 + (Self.maxBoost - 1) * ramp
        restX += mostlyVertical ? dx * 0.25 : dx * boost
        restY += mostlyHorizontal ? dy * 0.25 : dy
        let columns = Int(restX / Self.pointsPerColumn)
        restX -= CGFloat(columns) * Self.pointsPerColumn
        let lines = Int(restY / Self.pointsPerLine)
        restY -= CGFloat(lines) * Self.pointsPerLine
        return (columns, lines)
    }
}
