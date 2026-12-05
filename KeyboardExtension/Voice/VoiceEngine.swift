import Accelerate
import AVFAudio
import Foundation
import os
#if canImport(CTinyASR)
import CTinyASR
#endif

/// Событие tinyasr для панели и поля.
enum VoiceEvent {
    /// Слова открытого предложения: open уточнены вторым проходом, tail - быстрый живой проход.
    case partial(open: [String], tail: [String])
    /// Готовые слова, уже со словарным «ё» и написанием «Моих слов». firstCanLower: словарь знает первое слово
    /// строчным, в середине предложения его можно писать с маленькой. sessionStart: первые слова сеанса
    /// (начало записи, «Дальше», смена языка) - их заглавная может быть только началом предложения для tinyasr.
    case commit(words: [String], firstCanLower: Bool, sessionStart: Bool)
}

/// Звук и распознавание на одной последовательной очереди: base64 из окна WebKit -> 16 кГц -> tinyasr.
/// tinyasr не потокобезопасен, все его вызовы здесь. Пока движок качается или грузится, звук и команды
/// копятся по порядку и потом догоняются. Обратные вызовы - на главном потоке.
final class VoiceEngine {
    enum ModelState: Equatable {
        case unloaded, loading, ready
        case failed(String)
    }

    var onEvents: (([VoiceEvent]) -> Void)?
    /// Громкость 0..1 и слышен ли голос (уровень заметно выше шума), на каждый кусок звука (~20 раз в секунду).
    var onLevel: ((Float, Bool) -> Void)?
    var onModelState: ((ModelState) -> Void)?
    /// Словарное написание (вызывается на очереди движка): «еще» -> «ещё», «москва» -> «Москва», свои слова.
    var spelling: ((String, KeyboardLanguage) -> String?)?

    /// Состояние движка для главного потока.
    private(set) var modelState: ModelState = .unloaded
    // громкость для волны - тоже на главном потоке: очередь движка бывает занята (загрузка tinyasr, догоняние
    // записанного), и волна на ней замирала
    private var noiseFloor: Float = .nan
    private var meterRate = 16_000.0
    private var heardFirst = false
    private var meterSeconds = 0.0
    private var meterPeak: Float = -120

    /// Пока движок не готов, копится не больше 90 с звука (около 6 МБ): дальше старое выбрасывается.
    static let maxBacklogSamples = 90 * 16_000

    private enum Item {
        case start(KeyboardLanguage)
        case audio([Float])
        case finish(restart: KeyboardLanguage?, done: (() -> Void)?)
    }

    private let queue = DispatchQueue(label: "net.sit30.keyboard.voice", qos: .userInitiated)
    private let log = Logger(subsystem: "net.sit30.keyboard", category: "voice")
    // дальше - только на queue
    private var state: ModelState = .unloaded
    private var models: OpaquePointer?
    private var session: OpaquePointer?
    private var language: KeyboardLanguage = .russian
    /// Сколько раз текущий сеанс уже отдал готовые слова.
    private var sessionCommits = 0
    /// Звук идёт в текст (запись, дослушивание). В паузе - нет: микрофон слушает, но звук выбрасывается.
    private var feeding = false
    private var backlog: [Item] = []
    private var backlogSamples = 0
    private var resampler: VoiceResampler?
    private var inputRate = 16_000.0
    private var statSeconds = 0.0
    private var statBusy = 0.0
    private var statNext = 5.0

    // MARK: - Команды (с главного потока)

    /// Загрузить движок из папки App Group (файлы уже скачаны). Накопленное догоняется после загрузки.
    func load() {
        guard modelState == .unloaded || isFailed else { return }
        setModelState(.loading)
        queue.async { self.loadModels() }
    }

    /// Освободить память движка (около 46 МБ): после записи, при уходе клавиатуры, при нехватке памяти.
    func unload() {
        setModelState(.unloaded)
        queue.async {
            self.dropSession()
            #if canImport(CTinyASR)
            if let models = self.models { tinyasr_free(models) }
            #endif
            self.models = nil
            self.state = .unloaded
            self.flushBacklog()
            self.feeding = false
            self.log.info("voice: движок выгружен, память \(Int(SwipeStats.footprintMB())) МБ")
            // загрузка, начатая раньше, могла уже сказать главному потоку «готов»: последнее слово - за выгрузкой
            DispatchQueue.main.async { self.setModelState(.unloaded) }
        }
    }

    /// Движок не загрузится (нет файлов, сети): накопленное выбрасывается, ожидающие «Готово» получают ответ.
    func fail(_ reason: String) {
        setModelState(.failed(reason))
        queue.async {
            self.state = .failed(reason)
            self.flushBacklog()
        }
    }

    /// Звук пошёл в текст: новый сеанс tinyasr на языке language.
    func start(language: KeyboardLanguage) {
        queue.async { self.enqueue(.start(language)) }
    }

    /// Закрыть открытое предложение: tinyasr доразбирает последние слова и отдаёт их commit.
    /// restart - сразу новый сеанс (смена языка, «стереть всё» во время записи), иначе звук в текст больше не идёт.
    /// done - на главном потоке, когда всё накопленное до этой команды разобрано.
    func finish(restart: KeyboardLanguage? = nil, done: (() -> Void)? = nil) {
        queue.async { self.enqueue(.finish(restart: restart, done: done)) }
    }

    /// Частота звука из окна WebKit (обычно 48 кГц): до 16 кГц его доводит VoiceResampler.
    func setInputRate(_ rate: Double) {
        meterRate = rate
        noiseFloor = .nan
        heardFirst = false
        queue.async {
            self.inputRate = rate
            self.resampler = rate == 16_000 ? nil : VoiceResampler(from: rate)
            self.log.info("voice: звук \(Int(rate)) Гц")
        }
    }

    /// Кусок звука из окна WebKit: base64 от float32, частота - setInputRate. С главного потока (сообщение WebKit):
    /// громкость считается сразу, в 16 кГц и в tinyasr звук идёт на очереди движка.
    func push(base64: String) {
        guard let data = Data(base64Encoded: base64), data.count >= 4 else { return }
        var samples = [Float](repeating: 0, count: data.count / 4)
        samples.withUnsafeMutableBytes { _ = data.copyBytes(to: $0) }
        measure(samples, rate: meterRate)
        let chunk = samples
        queue.async { self.accept(self.resampler.map { $0.process(chunk) } ?? chunk) }
    }

    /// Кусок звука уже в 16 кГц (отладочная проверка файлом), с главного потока.
    func push(samples: [Float]) {
        measure(samples, rate: 16_000)
        queue.async { self.accept(samples) }
    }

    // MARK: - Очередь

    private var isFailed: Bool {
        if case .failed = modelState { return true }
        return false
    }

    private func setModelState(_ state: ModelState) {
        modelState = state
        onModelState?(state)
    }

    private func accept(_ samples: [Float]) {
        guard !samples.isEmpty, feeding else { return }
        enqueue(.audio(samples))
    }

    /// Громкость для волны и «есть ли голос» для «Готово» (ждать ли конца слова) и тишины 15 с.
    /// На главном потоке, rate - частота куска (до перевода в 16 кГц).
    private func measure(_ samples: [Float], rate: Double) {
        guard !samples.isEmpty else { return }
        var rms: Float = 0
        samples.withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress!, 1, &rms, vDSP_Length(samples.count)) }
        let db = 20 * log10(max(rms, 1e-6))
        let seconds = Double(samples.count) / max(rate, 1)
        // уровень шума: с первого куска записи, дальше быстро вниз и медленно вверх (2 дБ в секунду)
        if noiseFloor.isNaN || db < noiseFloor {
            noiseFloor = max(db, -90)
        } else {
            noiseFloor += 2 * Float(seconds)
        }
        let speaking = db > max(noiseFloor + 10, -55)
        let level = min(1, max(0, (db + 58) / 40))
        // журнал: дошёл ли звук и какой (около -90 дБ - тишина, звук с микрофона не доходит)
        if !heardFirst {
            heardFirst = true
            log.info("voice: первый звук, \(Int(db)) дБ")
        }
        meterSeconds += seconds
        meterPeak = max(meterPeak, db)
        if meterSeconds >= 5 {
            log.info("voice: звук за 5 с: пик \(Int(self.meterPeak)) дБ, шум \(Int(self.noiseFloor)) дБ")
            meterSeconds = 0
            meterPeak = -120
        }
        onLevel?(level, speaking)
    }

    private func enqueue(_ item: Item) {
        switch item {
        case .start:
            feeding = true
            if case .failed = state { state = .unloaded }  // новая запись - новая попытка загрузить движок
        case .finish(let restart, _):
            feeding = restart != nil
        case .audio:
            break
        }
        switch state {
        case .ready where backlog.isEmpty:
            run(item)
        case .failed:
            if case .finish(_, let done) = item, let done { DispatchQueue.main.async(execute: done) }
        default:
            backlog.append(item)
            if case .audio(let samples) = item {
                backlogSamples += samples.count
                trimBacklog()
            }
        }
    }

    /// Старый звук сверх предела выбрасывается (команды остаются).
    private func trimBacklog() {
        while backlogSamples > Self.maxBacklogSamples,
              let i = backlog.firstIndex(where: { if case .audio = $0 { return true } else { return false } }) {
            if case .audio(let samples) = backlog[i] { backlogSamples -= samples.count }
            backlog.remove(at: i)
        }
    }

    /// Движок готов: накопленное догоняется по порядку.
    private func drainBacklog() {
        let items = backlog
        backlog = []
        backlogSamples = 0
        if !items.isEmpty { log.info("voice: догоняю \(items.count) кусков") }
        for item in items { run(item) }
    }

    /// Движок не загрузится: «Готово», ждущие разбора, получают ответ, звук выбрасывается.
    private func flushBacklog() {
        for case .finish(_, let done) in backlog {
            if let done { DispatchQueue.main.async(execute: done) }
        }
        backlog = []
        backlogSamples = 0
    }

    private func run(_ item: Item) {
        switch item {
        case .start(let language):
            openSession(language)
        case .audio(let samples):
            feed(samples)
        case .finish(let restart, let done):
            closeSession()
            if let restart { openSession(restart) }
            if let done { DispatchQueue.main.async(execute: done) }
        }
    }

    // MARK: - tinyasr

    private func loadModels() {
        guard state != .ready else { return drainBacklog() }
        state = .loading
        let started = ProcessInfo.processInfo.systemUptime
        let before = SwipeStats.footprintMB()
        var reason = "нет файлов движка"
        #if canImport(CTinyASR)
        if let folder = VoiceModel.folder {
            do {
                let asr = try Data(contentsOf: folder.appendingPathComponent(VoiceModel.asr.name), options: .alwaysMapped)
                let vad = try Data(contentsOf: folder.appendingPathComponent(VoiceModel.vad.name), options: .alwaysMapped)
                let errLength = 512
                var err = [CChar](repeating: 0, count: errLength)
                // tinyasr копирует файлы к себе: отображённые в память Data после загрузки отпускаются
                models = asr.withUnsafeBytes { a in
                    vad.withUnsafeBytes { v in
                        tinyasr_load(a.bindMemory(to: UInt8.self).baseAddress, a.count,
                                     v.bindMemory(to: UInt8.self).baseAddress, v.count, &err, errLength)
                    }
                }
                if models == nil { reason = String(cString: err) }
            } catch {
                reason = error.localizedDescription
            }
        }
        if let models {
            tinyasr_set_threads(models, UInt32(Self.performanceCores))
        }
        #else
        reason = "tinyasr не собран: ThirdParty/TinyASR/fetch.sh"
        #endif
        guard models != nil else {
            log.error("voice: движок не загрузился: \(reason, privacy: .public)")
            state = .failed(reason)
            flushBacklog()
            DispatchQueue.main.async { self.setModelState(.failed(reason)) }
            return
        }
        let ms = (ProcessInfo.processInfo.systemUptime - started) * 1000
        log.info("voice: движок загружен за \(Int(ms)) мс, потоков \(Self.performanceCores), память \(Int(before)) -> \(Int(SwipeStats.footprintMB())) МБ")
        state = .ready
        DispatchQueue.main.async { self.setModelState(.ready) }
        drainBacklog()
    }

    private func openSession(_ language: KeyboardLanguage) {
        dropSession()
        self.language = language
        sessionCommits = 0
        #if canImport(CTinyASR)
        guard let models else { return }
        session = tinyasr_session_new(models, language.rawValue, language.rawValue, voiceClock, 0, 0)
        #endif
    }

    private func feed(_ samples: [Float]) {
        #if canImport(CTinyASR)
        guard let session else { return }
        let started = ProcessInfo.processInfo.systemUptime
        let json: String? = samples.withUnsafeBufferPointer { buffer in
            tinyasr_session_push(session, buffer.baseAddress, buffer.count).map { String(cString: $0) }
        }
        let busy = ProcessInfo.processInfo.systemUptime - started
        if let json { emit(json) }
        // раз в 5 с звука - сколько движок тратит на секунду звука и память
        statSeconds += Double(samples.count) / 16_000
        statBusy += busy
        if statSeconds >= statNext {
            statNext = statSeconds + 5
            log.info("voice: \(Int(self.statSeconds)) с звука, разбор \(Int(self.statBusy / self.statSeconds * 1000)) мс на секунду, память \(Int(SwipeStats.footprintMB())) МБ")
        }
        #endif
    }

    /// Конец предложения: tinyasr отдаёт последние слова; сеанс освобождается.
    private func closeSession() {
        #if canImport(CTinyASR)
        guard let session else { return }
        if let json = tinyasr_session_finish(session) { emit(String(cString: json)) }
        tinyasr_session_free(session)
        self.session = nil
        #endif
    }

    /// Сеанс без разбора остатка (выгрузка движка).
    private func dropSession() {
        #if canImport(CTinyASR)
        if let session { tinyasr_session_free(session) }
        session = nil
        #endif
    }

    private struct RawEvent: Decodable {
        struct Word: Decodable {
            let text: String
            init(from decoder: Decoder) throws {
                if let container = try? decoder.container(keyedBy: Key.self),
                   let text = try? container.decode(String.self, forKey: .text) {
                    self.text = text
                } else {
                    text = try decoder.singleValueContainer().decode(String.self)
                }
            }
            enum Key: String, CodingKey { case text }
        }
        let type: String
        let words: [Word]?
        let open: [Word]?
        let tail: [Word]?
    }

    private func emit(_ json: String) {
        guard json != "[]", let data = json.data(using: .utf8) else { return }
        guard let raw = try? JSONDecoder().decode([RawEvent].self, from: data) else {
            log.error("voice: не разобрал ответ tinyasr: \(json, privacy: .public)")
            return
        }
        var events: [VoiceEvent] = []
        for event in raw {
            switch event.type {
            case "partial":
                let open = (event.open ?? []).map(\.text)
                let tail = (event.tail ?? []).map(\.text)
                // «...» на последнем слове: говорящий продолжит, в панели не показываем
                if tail.isEmpty {
                    events.append(.partial(open: VoiceTextRules.strippingCutOff(open), tail: []))
                } else {
                    events.append(.partial(open: open, tail: VoiceTextRules.strippingCutOff(tail)))
                }
            case "commit":
                let words = VoiceTextRules.strippingCutOff((event.words ?? []).map(\.text))
                guard !words.isEmpty else { continue }
                var fixed: [String] = []
                var firstCanLower = false
                for (i, word) in words.enumerated() {
                    let language = self.language
                    let result = VoiceTextRules.respell(word) { [spelling] in spelling?($0, language) }
                    fixed.append(result.word)
                    if i == 0 { firstCanLower = result.knownLower }
                }
                events.append(.commit(words: fixed, firstCanLower: firstCanLower, sessionStart: sessionCommits == 0))
                sessionCommits += 1
            default:
                break  // language, eou: клавиатуре не нужны
            }
        }
        guard !events.isEmpty else { return }
        DispatchQueue.main.async { self.onEvents?(events) }
    }

    /// Производительные ядра: на них tinyasr делит большие шаги (так советует tinyasr.h для Apple).
    private static let performanceCores: Int = {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &value, &size, nil, 0) == 0, value > 0 { return Int(value) }
        return max(1, ProcessInfo.processInfo.activeProcessorCount / 2)
    }()
}

/// Часы для tinyasr: монотонные секунды.
private func voiceClock() -> Double { ProcessInfo.processInfo.systemUptime }

/// Звук из окна WebKit (обычно 48 кГц) в 16 кГц для tinyasr: AVAudioConverter с фильтром от наложения частот.
/// Состояние фильтра живёт между кусками, поэтому стыков между ними нет.
final class VoiceResampler {
    private let converter: AVAudioConverter
    private let input: AVAudioFormat
    private let output: AVAudioFormat
    private let ratio: Double

    init?(from rate: Double) {
        guard rate > 0,
              let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input, to: output) else { return nil }
        converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        self.converter = converter
        self.input = input
        self.output = output
        ratio = 16_000 / rate
    }

    func process(_ samples: [Float]) -> [Float] {
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return [] }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        let capacity = AVAudioFrameCount(Double(samples.count) * ratio) + 256
        guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return [] }
        var given = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if given {
                inputStatus.pointee = .noDataNow  // не конец потока: фильтр ждёт следующий кусок
                return nil
            }
            given = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, let data = out.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
    }
}
