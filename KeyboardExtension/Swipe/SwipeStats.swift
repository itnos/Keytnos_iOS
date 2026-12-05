import Foundation
import QuartzCore
import os

/// Замеры: задержка от отпускания пальца до слова в поле,
/// первый жест после открытия, серия подряд, редкие долгие паузы, память расширения.
/// Каждый жест пишется в журнал (Logger, подсистема net.sit30.keyboard, категория swipe):
/// смотреть в Console.app на Mac с подключённым iPhone или `log stream` для симулятора.
/// Слова попадают в журнал только в отладочной сборке и как приватные данные.
final class SwipeStats {
    /// Задержка больше этой считается долгой паузой.
    static let longPauseMs = 100.0

    private let log = Logger(subsystem: "net.sit30.keyboard", category: "swipe")
    private var latencies: [Double] = []
    private var firstLatency: Double?
    private(set) var longPauses = 0

    /// Записать жест; возвращает строку для отладочной подписи в строке подсказок.
    @discardableResult
    func record(_ result: SwipeResult, word: String?, insertedAt: CFTimeInterval) -> String {
        let latency = max(0, (insertedAt - result.releaseTime) * 1000)
        if firstLatency == nil { firstLatency = latency }
        latencies.append(latency)
        if latencies.count > 500 { latencies.removeFirst(latencies.count - 500) }
        if latency > Self.longPauseMs { longPauses += 1 }
        let memory = Self.footprintMB()
        log.notice("""
            жест #\(result.gestureId, privacy: .public): до слова \(latency, format: .fixed(precision: 1), privacy: .public) мс \
            (движок \(result.engineMs, format: .fixed(precision: 1), privacy: .public): модель \(result.modelMs, format: .fixed(precision: 1), privacy: .public), \
            поиск \(result.searchMs, format: .fixed(precision: 1), privacy: .public)), точек \(result.pointCount, privacy: .public), \
            жест \(result.durationMs, format: .fixed(precision: 0), privacy: .public) мс, память \(memory, format: .fixed(precision: 1), privacy: .public) МБ
            """)
        #if DEBUG
        let words = result.candidates.map(\.word).joined(separator: ", ")
        log.debug("жест #\(result.gestureId, privacy: .public): \(word ?? "-", privacy: .private) [\(words, privacy: .private)]")
        #endif
        return summary(last: latency, memory: memory)
    }

    func summary(last: Double, memory: Double) -> String {
        let sorted = latencies.sorted()
        let median = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
        let maxValue = sorted.last ?? 0
        return String(format: "%.0f мс · мед %.0f · макс %.0f · %d долг · %.0f МБ", last, median, maxValue, longPauses, memory)
    }

    /// Память процесса так, как её считает iOS для лимита расширения (phys_footprint), в МБ.
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}

/// Отладочный счётчик старта свайпа: спасённые свайпы (начались не с буквы и состоялись),
/// потерянные (палец пошёл по буквам, а свайп не начался) с последней причиной, нажатия, при которых палец
/// уехал на соседнюю букву, и самая долгая задержка касания у краёв экрана и в середине.
/// Пишет в журнал (подсистема net.sit30.keyboard, категория swipe-start) и отдаёт строку для отладочной
/// подписи слева в строке подсказок.
final class SwipeStartStats {
    private let log = Logger(subsystem: "net.sit30.keyboard", category: "swipe-start")
    private var saved = 0
    private var lost = 0
    private var lastLoss = ""
    private var slidTaps = 0
    private var stale = 0
    private var maxEdgeDelay = 0.0
    private var maxMiddleDelay = 0.0

    func record(_ event: SwipeStartEvent) -> String {
        switch event {
        case .saved(let from):
            saved += 1
            log.notice("свайп спасён: начат с «\(from, privacy: .public)»")
        case .lost(let reason):
            lost += 1
            lastLoss = reason
            log.notice("свайп потерян: \(reason, privacy: .public)")
        case .slidTap:
            slidTaps += 1
            log.notice("нажатие уехало на соседнюю букву")
        case .delay(let ms, let atEdge):
            if atEdge {
                maxEdgeDelay = max(maxEdgeDelay, ms)
            } else {
                maxMiddleDelay = max(maxMiddleDelay, ms)
            }
            if ms > 50 {
                let place = atEdge ? "у края" : "в середине"
                log.notice("касание шло до клавиатуры \(ms, format: .fixed(precision: 0), privacy: .public) мс \(place, privacy: .public)")
            }
        case .staleTouch:
            stale += 1
            log.error("убрано залипшее касание")
        }
        return summary
    }

    /// «спас 3 · пот 1 окошко · сосед 2 · края 35/12 мс»: последняя пара - самая долгая задержка касания
    /// у краёв экрана и в середине.
    var summary: String {
        var parts = ["спас \(saved)", lost > 0 ? "пот \(lost) \(lastLoss)" : "пот 0", "сосед \(slidTaps)",
                     String(format: "края %.0f/%.0f мс", maxEdgeDelay, maxMiddleDelay)]
        if stale > 0 { parts.append("залип \(stale)") }
        return parts.joined(separator: " · ")
    }
}
