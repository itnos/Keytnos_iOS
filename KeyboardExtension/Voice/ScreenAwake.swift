import AVFoundation
import UIKit
import os

/// Экран не гаснет, пока открыт голосовой ввод: человек диктует, не касаясь экрана, и смотрит на текст.
/// Приложения держат экран свойством UIApplication.isIdleTimerDisabled, но расширениям, и клавиатуре тоже,
/// UIApplication недоступен. Зато пока AVPlayer показывает видео, iOS сама не гасит экран
/// (AVPlayer.preventsDisplaySleepDuringVideoPlayback). Поэтому, пока открыт голос, в невидимом слое 1×1 pt
/// по кругу идёт чёрное видео 64×64 без звуковой дорожки (ScreenAwake.mp4: 10 кадров по одному в секунду, 1 КБ).
/// Звук и сессию звука оно не трогает. Голос закрылся или клавиатура ушла - видео останавливается,
/// и экран гаснет как обычно, по времени автоблокировки.
///
/// Видео сделано так:
///   ffmpeg -f lavfi -i color=c=black:s=64x64:r=1:d=10 -c:v libx264 -profile:v baseline -level 3.0 -pix_fmt yuv420p
///     -g 10 -bsf:v filter_units=remove_types=6 -an -map_metadata -1 -fflags +bitexact -flags:v +bitexact
///     -movflags +faststart ScreenAwake.mp4
final class ScreenAwake {
    private let view = PlayerView()
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private let log = Logger(subsystem: "net.sit30.keytnos", category: "voice")

    init() {
        view.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        view.alpha = 0.01  // как у окна записи: совсем скрытый слой система может не рисовать
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        #if DEBUG
        watchHost()
        #endif
    }

    /// Слой должен быть в иерархии клавиатуры: видео вне окна не показывается.
    func attach(to root: UIView) {
        guard view.superview !== root else { return }
        root.insertSubview(view, at: 0)
    }

    /// Голос открылся: видео идёт по кругу, экран не гаснет.
    func hold() {
        guard player == nil else { return }
        guard let url = Bundle.main.url(forResource: "ScreenAwake", withExtension: "mp4") else {
            log.error("voice: нет ScreenAwake.mp4, экран погаснет как обычно")
            return
        }
        let player = AVQueuePlayer()
        player.isMuted = true
        player.allowsExternalPlayback = false  // не уводить видео на AirPlay
        player.preventsDisplaySleepDuringVideoPlayback = true
        let looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        view.playerLayer.player = player
        self.player = player
        self.looper = looper
        player.play()
        log.info("voice: экран держится видео")
        #if DEBUG
        watch(player, looper)
        #endif
    }

    /// Голос закрылся или клавиатура ушла: экран снова гаснет как обычно.
    func release() {
        guard let player else { return }
        #if DEBUG
        unwatch()
        #endif
        player.pause()
        looper?.disableLooping()
        looper = nil
        player.removeAllItems()
        view.playerLayer.player = nil
        self.player = nil
        log.info("voice: экран отпущен")
    }

    #if DEBUG
    // Отладка на телефоне: журнал App Group Library/Caches/screen_awake.log - играет ли видео, сколько памяти
    // у клавиатуры и когда приложение уходило в фон (экран погас). Журнал не растёт больше 64 КБ.
    private var watchers: [NSKeyValueObservation] = []
    private var probe: Timer?
    private var hostObservers: [NSObjectProtocol] = []

    private func watch(_ player: AVQueuePlayer, _ looper: AVPlayerLooper) {
        Self.note("держу экран")
        watchers = [
            player.observe(\.timeControlStatus) { player, _ in
                let text: String
                switch player.timeControlStatus {
                case .playing: text = "идёт"
                case .paused: text = "пауза"
                default: text = "ждёт"
                }
                DispatchQueue.main.async { Self.note("видео: \(text)") }
            },
            looper.observe(\.status) { looper, _ in
                let text = looper.status == .failed ? "ошибка \(looper.error?.localizedDescription ?? "")" : "\(looper.status.rawValue)"
                DispatchQueue.main.async { Self.note("повтор: \(text)") }
            },
        ]
        probe = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak player, weak looper] _ in
            guard let player, let looper else { return }
            Self.note(String(format: "видео %.0f с, повторов %ld, скорость %.0f", player.currentTime().seconds,
                             looper.loopCount, Double(player.rate)))
        }
    }

    private func unwatch() {
        watchers = []
        probe?.invalidate()
        probe = nil
        Self.note("отпускаю экран")
    }

    private func watchHost() {
        let events: [(Notification.Name, String)] = [
            (.NSExtensionHostWillResignActive, "приложение неактивно (экран погас или ушли)"),
            (.NSExtensionHostDidEnterBackground, "приложение в фоне"),
            (.NSExtensionHostDidBecomeActive, "приложение активно"),
        ]
        hostObservers = events.map { event in
            NotificationCenter.default.addObserver(forName: event.0, object: nil, queue: .main) { [weak self] _ in
                let holding = self?.player != nil
                Self.note(event.1 + (holding ? ", экран держу" : ", экран не держу"))
            }
        }
    }

    private static let journal = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: UserWords.appGroup)?
        .appendingPathComponent("Library/Caches/screen_awake.log")

    static func note(_ text: String) {
        guard let url = journal else { return }
        let line = String(format: "%@ %@ · %.0f МБ\n", Date().formatted(.iso8601), text, SwipeStats.footprintMB())
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 65_536 {
            try? fm.removeItem(at: url)
        }
        guard let data = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
    #endif
}

/// Вид, у которого слой - AVPlayerLayer.
private final class PlayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
