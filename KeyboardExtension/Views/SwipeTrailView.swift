import QuartzCore
import UIKit

/// След пальца при свайпе: сужающаяся к хвосту линия, хвост тает за fadeDuration.
/// Рисуется заливкой одного CAShapeLayer (контур линии переменной толщины), путь сглажен
/// кривой Катмулла-Рома. Обновляется по CADisplayLink до 120 Гц, голова тянется к предсказанной
/// точке касания (predictedTouches), чтобы линия не отставала от пальца.
final class SwipeTrailView: UIView {
    var color: UIColor = .systemBlue {
        didSet { shape.fillColor = color.cgColor }
    }
    var maxWidth: CGFloat = 7
    /// Сколько секунд видна точка следа.
    var fadeDuration: CFTimeInterval = 0.45

    private struct TrailPoint {
        let point: CGPoint
        let time: CFTimeInterval  // время касания (UITouch.timestamp), та же шкала, что CACurrentMediaTime
    }

    private let shape = CAShapeLayer()
    private var points: [TrailPoint] = []
    private var predicted: [CGPoint] = []
    private var displayLink: CADisplayLink?
    private var finishing = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        shape.fillColor = color.cgColor
        shape.fillRule = .nonZero
        layer.addSublayer(shape)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) не используется") }

    override func layoutSubviews() {
        super.layoutSubviews()
        shape.frame = bounds
    }

    func begin(with initial: [(CGPoint, TimeInterval)]) {
        finishing = false
        points = initial.map { TrailPoint(point: $0.0, time: $0.1) }
        predicted = []
        startDisplayLink()
        redraw()
    }

    func append(_ new: [(CGPoint, TimeInterval)], predicted: [CGPoint]) {
        points += new.map { TrailPoint(point: $0.0, time: $0.1) }
        self.predicted = predicted
    }

    /// Палец отпущен: хвост дотаивает к последней точке.
    func finish() {
        predicted = []
        finishing = true
    }

    func cancel() {
        points = []
        predicted = []
        finishing = false
        stopDisplayLink()
        shape.path = nil
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func tick() {
        redraw()
    }

    private func redraw() {
        let now = CACurrentMediaTime()
        // точки старше fadeDuration не нужны, но одну старую оставляем как начало хвоста
        if let firstAlive = points.firstIndex(where: { now - $0.time < fadeDuration }), firstAlive > 1 {
            points.removeFirst(firstAlive - 1)
        }
        if finishing, points.allSatisfy({ now - $0.time >= fadeDuration }) {
            cancel()
            return
        }
        var raw: [(CGPoint, CGFloat)] = points.map { p in
            let life = max(0, 1 - CGFloat((now - p.time) / fadeDuration))
            return (p.point, life)
        }
        if let last = raw.last {
            raw += predicted.map { ($0, last.1) }
        }
        shape.path = Self.trailPath(Self.smooth(raw), maxWidth: maxWidth)
    }

    /// Кривая Катмулла-Рома через точки, по 3 промежуточные на отрезок; «жизнь» точки интерполируется линейно.
    private static func smooth(_ pts: [(CGPoint, CGFloat)]) -> [(CGPoint, CGFloat)] {
        guard pts.count > 2 else { return pts }
        var out: [(CGPoint, CGFloat)] = []
        out.reserveCapacity(pts.count * 4)
        for i in 0..<(pts.count - 1) {
            let p0 = pts[max(i - 1, 0)].0, p1 = pts[i].0, p2 = pts[i + 1].0, p3 = pts[min(i + 2, pts.count - 1)].0
            let l1 = pts[i].1, l2 = pts[i + 1].1
            out.append(pts[i])
            for s in 1...3 {
                let t = CGFloat(s) / 4, t2 = t * t, t3 = t2 * t
                let x = 0.5 * ((2 * p1.x) + (-p0.x + p2.x) * t + (2 * p0.x - 5 * p1.x + 4 * p2.x - p3.x) * t2 + (-p0.x + 3 * p1.x - 3 * p2.x + p3.x) * t3)
                let y = 0.5 * ((2 * p1.y) + (-p0.y + p2.y) * t + (2 * p0.y - 5 * p1.y + 4 * p2.y - p3.y) * t2 + (-p0.y + 3 * p1.y - 3 * p2.y + p3.y) * t3)
                out.append((CGPoint(x: x, y: y), l1 + (l2 - l1) * t))
            }
        }
        out.append(pts[pts.count - 1])
        return out
    }

    /// Контур линии: толщина в точке = maxWidth * жизнь точки, на голове круглый торец.
    private static func trailPath(_ pts: [(CGPoint, CGFloat)], maxWidth: CGFloat) -> CGPath? {
        guard let head = pts.last else { return nil }
        let path = CGMutablePath()
        let headRadius = maxWidth / 2 * max(head.1, 0.15)
        path.addEllipse(in: CGRect(x: head.0.x - headRadius, y: head.0.y - headRadius, width: headRadius * 2, height: headRadius * 2))
        guard pts.count > 1 else { return path }
        var left: [CGPoint] = [], right: [CGPoint] = []
        left.reserveCapacity(pts.count)
        right.reserveCapacity(pts.count)
        for i in 0..<pts.count {
            let a = pts[max(i - 1, 0)].0, b = pts[min(i + 1, pts.count - 1)].0
            var dx = b.x - a.x, dy = b.y - a.y
            let len = max(hypot(dx, dy), 0.0001)
            dx /= len
            dy /= len
            let w = maxWidth / 2 * pts[i].1
            left.append(CGPoint(x: pts[i].0.x - dy * w, y: pts[i].0.y + dx * w))
            right.append(CGPoint(x: pts[i].0.x + dy * w, y: pts[i].0.y - dx * w))
        }
        path.move(to: left[0])
        for p in left.dropFirst() { path.addLine(to: p) }
        for p in right.reversed() { path.addLine(to: p) }
        path.closeSubpath()
        return path
    }
}
