import UIKit
import WebKit
import os

/// Микрофон в клавиатуре через WebKit. Клавиатурам iOS не даёт писать звук в своём процессе, поэтому
/// невидимое окно WKWebView (1×1 pt, почти прозрачное, но в иерархии клавиатуры) вызывает getUserMedia,
/// а звук пишут процессы WebKit. Так пишут Raycast и Wispr Flow; открытый пример - stephancill/ios-keyboard-dictation.
/// Разрешение на микрофон спрашивает приложение Keytnos, клавиатуре нужен полный доступ.
///
/// Страница отдаёт сырые float32 частоты своего AudioContext (обычно 48 кГц) в base64; до 16 кГц доводит
/// VoiceEngine. Раз в секунду клавиатура шлёт «пульс»: если его нет 3 с (клавиатуру закрыли, процесс
/// усыплён), страница сама выключает микрофон.
final class VoiceCapture: NSObject {
    enum Failure: Equatable {
        /// Нет разрешения на микрофон.
        case denied
        /// Записи нет совсем: режим блокировки, нет микрофона и т. п.
        case unavailable(String)
        /// Запись оборвалась: звонок, другое приложение взяло микрофон, WebKit перезапустился.
        case interrupted(String)
    }

    var onStarted: ((Double) -> Void)?
    var onAudio: ((String) -> Void)?
    var onFailure: ((Failure) -> Void)?
    private(set) var isCapturing = false

    private let webView: WKWebView
    private var isReady = false
    private var wantsCapture = false
    private var heartbeat: Timer?
    private let log = Logger(subsystem: "net.sit30.keyboard", category: "voice")
    private static let baseURL = URL(string: "https://keyboard.itnos.invalid/")  // https: getUserMedia только в безопасном контексте

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: configuration)
        super.init()
        // обработчик - у настроек самого окна: WKWebView копирует переданные ему настройки
        webView.configuration.userContentController.add(WeakScriptHandler(self), name: "voice")
        webView.uiDelegate = self
        webView.navigationDelegate = self
        webView.alpha = 0.01  // скрытое или вне окна WebKit считает неактивным и притормаживает
        webView.isUserInteractionEnabled = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.accessibilityElementsHidden = true
        #if DEBUG
        webView.isInspectable = true  // Safari → Разработка: страница записи видна в отладке
        #endif
    }

    /// Окно должно быть в иерархии клавиатуры, иначе WebKit не пишет.
    func attach(to view: UIView) {
        guard webView.superview !== view else { return }
        view.insertSubview(webView, at: 0)
        load()
    }

    func start() {
        wantsCapture = true
        if isReady, !isCapturing { begin() }
    }

    func stop() {
        wantsCapture = false
        stopHeartbeat()
        guard isCapturing || isReady else { return }
        isCapturing = false
        webView.evaluateJavaScript("stopCapture(); 0", completionHandler: nil)
    }

    /// Клавиатура уходит: микрофон выключается, окно WebKit убирается (его процесс тоже).
    func tearDown() {
        stop()
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "voice")
        webView.removeFromSuperview()
        isReady = false
    }

    private func load() {
        isReady = false
        webView.loadHTMLString(Self.page, baseURL: Self.baseURL)
    }

    private func begin() {
        isCapturing = true
        startHeartbeat()
        webView.evaluateJavaScript("startCapture(); 0") { [weak self] _, error in
            guard let self, let error else { return }
            self.log.error("voice: startCapture: \(error.localizedDescription, privacy: .public)")
            self.ended(.interrupted("WebKit: \(error.localizedDescription)"))
        }
    }

    private func startHeartbeat() {
        heartbeat?.invalidate()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.webView.evaluateJavaScript("heartbeat(); 0", completionHandler: nil)
        }
    }

    private func stopHeartbeat() {
        heartbeat?.invalidate()
        heartbeat = nil
    }

    private func ended(_ failure: Failure) {
        let wanted = wantsCapture
        isCapturing = false
        wantsCapture = false
        stopHeartbeat()
        if wanted { onFailure?(failure) }
    }

    fileprivate func handle(_ body: Any) {
        guard let message = body as? [String: Any], let type = message["t"] as? String else { return }
        switch type {
        case "ready":
            isReady = true
            if wantsCapture, !isCapturing { begin() }
        case "started":
            let rate = (message["rate"] as? NSNumber)?.doubleValue ?? 48_000
            log.info("voice: микрофон включён, \(Int(rate)) Гц")
            onStarted?(rate)
        case "audio":
            guard isCapturing, let data = message["d"] as? String else { return }
            onAudio?(data)
        case "ended":
            let reason = message["reason"] as? String ?? "?"
            log.info("voice: запись оборвалась: \(reason, privacy: .public)")
            ended(.interrupted(reason))
        case "failed":
            let name = message["name"] as? String ?? ""
            let text = message["message"] as? String ?? ""
            log.error("voice: микрофон не включился: \(name, privacy: .public) \(text, privacy: .public)")
            switch name {
            case "NotAllowedError", "SecurityError": ended(.denied)
            case "NotFoundError", "OverconstrainedError": ended(.unavailable("нет микрофона"))
            case "NotReadableError": ended(.interrupted("микрофон занят"))
            default: ended(.unavailable(text.isEmpty ? name : text))
            }
        default:
            break
        }
    }

    /// Страница записи. AudioContext создаётся только на время записи: само его создание может забрать звук
    /// у других приложений или переключить Bluetooth.
    private static let page = """
    <!doctype html><html><head><meta charset="utf-8"></head><body><script>
    'use strict';
    const post = m => window.webkit.messageHandlers.voice.postMessage(m);
    let lastBeat = 0, stopNow = null;
    window.heartbeat = () => { lastBeat = performance.now(); };
    window.stopCapture = () => { if (stopNow) stopNow('stop'); };
    const encode = f => {
      const bytes = new Uint8Array(f.buffer, f.byteOffset, f.byteLength);
      let s = '';
      for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
      return btoa(s);
    };
    window.startCapture = async () => {
      if (stopNow) return;
      let stopped = false, stream = null, ctx = null, src = null, proc = null, sink = null, watch = 0;
      const session = navigator.audioSession;
      const previous = session ? session.type : null;
      const cleanup = reason => {
        if (stopped) return;
        stopped = true; stopNow = null;
        clearInterval(watch);
        try { if (proc) { proc.onaudioprocess = null; proc.disconnect(); } } catch (e) {}
        try { if (src) src.disconnect(); } catch (e) {}
        try { if (sink) sink.disconnect(); } catch (e) {}
        if (stream) stream.getTracks().forEach(t => t.stop());
        if (ctx) ctx.close().catch(() => {});
        try { if (session && previous !== null) session.type = previous; } catch (e) {}
        if (reason !== 'stop') post({t: 'ended', reason});
      };
      stopNow = cleanup;
      try {
        try { if (session) session.type = 'play-and-record'; } catch (e) {}
        if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
          const e = new Error('getUserMedia недоступен'); e.name = 'Unavailable'; throw e;
        }
        stream = await navigator.mediaDevices.getUserMedia({audio: {echoCancellation: true, noiseSuppression: true, autoGainControl: true, channelCount: 1}});
        if (stopped) { stream.getTracks().forEach(t => t.stop()); return; }
        const track = stream.getAudioTracks()[0];
        if (track) track.onended = () => cleanup('track-ended');
        ctx = new AudioContext({latencyHint: 'interactive'});
        await ctx.resume();
        if (stopped) { cleanup('stop'); return; }
        src = ctx.createMediaStreamSource(stream);
        proc = ctx.createScriptProcessor(ctx.sampleRate > 24000 ? 2048 : 1024, 1, 1);
        sink = ctx.createGain();
        sink.gain.value = 0;
        src.connect(proc); proc.connect(sink); sink.connect(ctx.destination);
        ctx.onstatechange = () => { if (ctx.state !== 'running') cleanup('context-' + ctx.state); };
        if (session) session.onstatechange = () => { if (session.state === 'interrupted') cleanup('interrupted'); };
        lastBeat = performance.now();
        watch = setInterval(() => { if (performance.now() - lastBeat > 3000) cleanup('heartbeat'); }, 500);
        proc.onaudioprocess = e => { if (!stopped) post({t: 'audio', d: encode(new Float32Array(e.inputBuffer.getChannelData(0)))}); };
        post({t: 'started', rate: ctx.sampleRate});
      } catch (e) {
        const name = (e && e.name) || 'Error', message = String((e && e.message) || e);
        cleanup('stop');
        post({t: 'failed', name, message});
      }
    };
    window.addEventListener('pagehide', () => { if (stopNow) stopNow('pagehide'); });
    post({t: 'ready'});
    </script></body></html>
    """
}

extension VoiceCapture: WKUIDelegate, WKNavigationDelegate {
    /// Разрешение WebKit на микрофон без вопроса на странице: решает разрешение iOS для приложения.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(type == .microphone ? .grant : .deny)
    }

    /// Процесс WebKit упал или его выгрузила система: запись оборвалась, страница грузится заново.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        log.error("voice: процесс WebKit завершился")
        ended(.interrupted("WebKit перезапустился"))
        load()
    }
}

/// Обработчик сообщений страницы без цикла удержания (WKUserContentController держит обработчик крепко).
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: VoiceCapture?
    init(_ target: VoiceCapture) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.handle(message.body)
    }
}
