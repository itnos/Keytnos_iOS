import Compression
import CryptoKit
import Foundation
import os

/// Голосовой движок tinyasr: файлы модели, где они лежат, скачаны ли.
/// Модель не входит в сборку: она качается при первом включении голосового ввода из релиза нашего репозитория
/// (копия моделей tinyasr с зафиксированного коммита, файлы без изменений) и сверяется по размеру и SHA-256. Лежит в общей папке App Group,
/// чтобы её видели и приложение, и клавиатура (клавиатуре для этого нужен полный доступ).
/// Это единственное место, где клавиатура ходит в сеть.
enum VoiceModel {
    struct File {
        /// Имя файла после распаковки.
        let name: String
        /// Размер и SHA-256 после распаковки.
        let size: Int64
        let sha256: String
        /// Размер .gz в релизе: по нему считается загрузка.
        let gzipSize: Int64
        var url: URL { URL(string: VoiceModel.baseURL + name + ".gz")! }
    }

    /// Коммит tinyasr, с которого взяты модели; тот же, что в ThirdParty/TinyASR/fetch.sh.
    static let commit = "074a32767c4e9a1088355399156372b38ee09354"
    /// Релиз voice-model-<7 знаков коммита> в github.com/itnos/Keytnos_iOS: файлы .gz из models/ tinyasr этого коммита.
    /// Новый коммит - новый релиз с его моделями, иначе загрузка не найдёт файлы.
    static let baseURL = "https://github.com/itnos/Keytnos_iOS/releases/download/voice-model-\(commit.prefix(7))/"
    /// Распознавание: английский, русский, украинский, int4.
    static let asr = File(name: "en-ru-uk.tzf", size: 38_257_705,
                          sha256: "78ab8bfdf294829dcc804ec9403283bb9ce4e69483ea59812c49ea5934b7ee69",
                          gzipSize: 33_400_935)
    /// Silero VAD: где речь, где тишина.
    static let vad = File(name: "silero_vad.onnx", size: 2_204_103,
                          sha256: "f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31",
                          gzipSize: 1_936_861)
    /// Маленький первым: обрыв на нём дешевле.
    static let files = [vad, asr]
    static var downloadSize: Int64 { files.reduce(0) { $0 + $1.gzipSize } }

    /// App Group/Library/Application Support/Voice: всё голосовое, в том числе старые версии движка.
    static var rootFolder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: UserWords.appGroup)?
            .appendingPathComponent("Library/Application Support/Voice", isDirectory: true)
    }

    /// Папка этой версии движка. nil - общей папки нет (у клавиатуры без полного доступа).
    static var folder: URL? {
        rootFolder?.appendingPathComponent(String(commit.prefix(7)), isDirectory: true)
    }

    static func url(of file: File) -> URL? { folder?.appendingPathComponent(file.name) }

    static func isInstalled(_ file: File) -> Bool {
        guard let url = url(of: file) else { return false }
        return fileSize(url) == file.size
    }

    /// Движок скачан: оба файла на месте и нужного размера (SHA-256 сверяется при установке).
    static var isInstalled: Bool { files.allSatisfy { isInstalled($0) } }

    /// Сколько места занимает всё голосовое (движок и недокачанное).
    static var usedBytes: Int64 {
        guard let root = rootFolder,
              let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey])
        else { return 0 }
        var total: Int64 = 0
        for case let url as URL in items {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }

    /// Удалить движок и недокачанное («Голосовой ввод» в приложении). Скачается снова при следующем включении.
    static func remove() throws {
        guard let root = rootFolder, FileManager.default.fileExists(atPath: root.path) else { return }
        try FileManager.default.removeItem(at: root)
    }

    static func fileSize(_ url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else { return nil }
        return size.int64Value
    }

    // MARK: - Распаковка

    enum Failure: LocalizedError {
        case noFolder
        case network(String)
        case badFile(String)
        case disk(String)
        case cancelled

        var errorDescription: String? {
            switch self {
            case .noFolder: return "Нет общей папки: включите полный доступ"
            case .network(let text): return "Нет сети: \(text)"
            case .badFile(let text): return "Файл движка повреждён: \(text)"
            case .disk(let text): return "Не хватает места: \(text)"
            case .cancelled: return "Загрузка прервана"
            }
        }
    }

    /// Длина заголовка gzip (RFC 1952): дальше идёт обычный deflate, его распаковывает zlib из Compression.
    static func gzipHeaderLength(_ data: Data) throws -> Int {
        let b = [UInt8](data)
        guard b.count >= 10, b[0] == 0x1f, b[1] == 0x8b, b[2] == 8 else { throw Failure.badFile("не gzip") }
        let flags = b[3]
        var i = 10
        if flags & 4 != 0 {  // FEXTRA
            guard b.count >= i + 2 else { throw Failure.badFile("заголовок gzip") }
            i += 2 + (Int(b[i]) | Int(b[i + 1]) << 8)
        }
        if flags & 8 != 0 {  // FNAME
            while i < b.count, b[i] != 0 { i += 1 }
            i += 1
        }
        if flags & 16 != 0 {  // FCOMMENT
            while i < b.count, b[i] != 0 { i += 1 }
            i += 1
        }
        if flags & 2 != 0 { i += 2 }  // FHCRC
        guard i < b.count else { throw Failure.badFile("заголовок gzip") }
        return i
    }

    /// Распаковывает .gz в destination кусками по 256 КБ (в памяти не держит весь файл: клавиатуре памяти мало),
    /// по ходу считает SHA-256 и сверяет размер и сумму с file.
    static func gunzip(_ source: URL, to destination: URL, expecting file: File) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let total = try input.seekToEnd()
        try input.seek(toOffset: 0)
        let start = UInt64(try gzipHeaderLength(try input.read(upToCount: 1024) ?? Data()))
        guard total > start + 8 else { throw Failure.badFile("короткий файл") }
        let end = total - 8  // в конце gzip - CRC32 и размер, их не распаковываем
        try input.seek(toOffset: start)

        try? FileManager.default.removeItem(at: destination)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw Failure.disk("не создать \(destination.lastPathComponent)")
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var hasher = SHA256()
        var written: Int64 = 0
        let filter = try OutputFilter(.decompress, using: .zlib, bufferCapacity: 1 << 16) { (data: Data?) in
            guard let data, !data.isEmpty else { return }
            try output.write(contentsOf: data)
            hasher.update(data: data)
            written += Int64(data.count)
        }
        var offset = start
        while offset < end {
            let count = Int(min(UInt64(1 << 18), end - offset))
            guard let chunk = try input.read(upToCount: count), !chunk.isEmpty else { break }
            try filter.write(chunk)
            offset += UInt64(chunk.count)
        }
        try filter.finalize()
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard written == file.size, digest == file.sha256 else {
            throw Failure.badFile("\(file.name): \(written) байт, сумма не та")
        }
    }
}

/// Скачивает и ставит движок. .gz пишется на диск по мере прихода и докачивается после обрыва (Range),
/// распаковка и проверка - когда файл пришёл целиком. Готовые файлы переименовываются на место атомарно.
/// Обратные вызовы - на главном потоке.
final class VoiceModelDownloader: NSObject, URLSessionDataDelegate {
    struct Progress {
        let received: Int64
        let total: Int64
        /// Сколько ещё секунд, если скорость уже известна.
        let secondsLeft: Double?
        /// Скачано, идёт распаковка и проверка.
        let installing: Bool
    }

    var onProgress: ((Progress) -> Void)?
    var onFinish: ((Result<Void, Error>) -> Void)?
    /// Только на главном потоке.
    private(set) var isRunning = false

    private let work = DispatchQueue(label: "net.sit30.keytnos.voice-model", qos: .userInitiated)
    private let log = Logger(subsystem: "net.sit30.keytnos", category: "voice")
    // дальше - только на work
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var current: VoiceModel.File?
    private var handle: FileHandle?
    private var partURL: URL?
    private var received: Int64 = 0
    private var doneBytes: Int64 = 0
    private var speed: Double = 0
    private var lastTick: (time: TimeInterval, bytes: Int64)?
    private var failure: Error?

    func start() {
        guard !isRunning else { return }
        isRunning = true
        work.async { self.begin() }
    }

    func cancel() {
        work.async {
            self.failure = VoiceModel.Failure.cancelled
            self.task?.cancel()
        }
    }

    private func begin() {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.underlyingQueue = work
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        speed = 0
        lastTick = nil
        failure = nil
        next()
    }

    private func next() {
        if let failure { return finish(.failure(failure)) }  // остановили, пока шла распаковка
        guard let folder = VoiceModel.folder else { return finish(.failure(VoiceModel.Failure.noFolder)) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if var root = VoiceModel.rootFolder {
                var values = URLResourceValues()
                values.isExcludedFromBackup = true  // скачивается заново, в резервную копию не нужно
                try? root.setResourceValues(values)
            }
        } catch {
            return finish(.failure(VoiceModel.Failure.disk(error.localizedDescription)))
        }
        doneBytes = VoiceModel.files.filter { VoiceModel.isInstalled($0) }.reduce(0) { $0 + $1.gzipSize }
        guard let file = VoiceModel.files.first(where: { !VoiceModel.isInstalled($0) }) else {
            return finish(.success(()))
        }
        current = file
        let part = folder.appendingPathComponent(file.name + ".gz.part")
        partURL = part
        if !FileManager.default.fileExists(atPath: part.path) {
            FileManager.default.createFile(atPath: part.path, contents: nil)
        }
        received = VoiceModel.fileSize(part) ?? 0
        if received > file.gzipSize {  // чужой или испорченный хвост
            try? FileManager.default.removeItem(at: part)
            FileManager.default.createFile(atPath: part.path, contents: nil)
            received = 0
        }
        if received == file.gzipSize { return install(file) }
        do {
            let handle = try FileHandle(forWritingTo: part)
            try handle.seekToEnd()
            self.handle = handle
        } catch {
            return finish(.failure(VoiceModel.Failure.disk(error.localizedDescription)))
        }
        var request = URLRequest(url: file.url)
        if received > 0 { request.setValue("bytes=\(received)-", forHTTPHeaderField: "Range") }
        log.info("voice: качаю \(file.name, privacy: .public) с \(self.received) байт")
        report()
        task = session?.dataTask(with: request)
        task?.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            failure = VoiceModel.Failure.network("нет ответа")
            return completionHandler(.cancel)
        }
        switch http.statusCode {
        case 206:
            break
        case 200:
            if received > 0 {  // сервер не стал докачивать: начинаем файл заново
                try? handle?.truncate(atOffset: 0)
                received = 0
            }
        default:
            failure = VoiceModel.Failure.network("ответ \(http.statusCode)")
            if http.statusCode == 416, let partURL {  // недокачанный кусок не подходит серверу: заново
                try? handle?.close()
                handle = nil
                try? FileManager.default.removeItem(at: partURL)
            }
            return completionHandler(.cancel)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            try handle?.write(contentsOf: data)
        } catch {
            failure = VoiceModel.Failure.disk(error.localizedDescription)
            dataTask.cancel()
            return
        }
        received += Int64(data.count)
        report()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close()
        handle = nil
        self.task = nil
        if let failure { return finish(.failure(failure)) }
        if let error { return finish(.failure(VoiceModel.Failure.network(error.localizedDescription))) }
        guard let file = current else { return }
        guard received == file.gzipSize else {
            return finish(.failure(VoiceModel.Failure.network("пришло \(received) из \(file.gzipSize) байт")))
        }
        install(file)
    }

    /// Распаковка и проверка; хороший файл встаёт на место, плохой удаляется вместе с .gz.
    private func install(_ file: VoiceModel.File) {
        guard let partURL, let target = VoiceModel.url(of: file) else {
            return finish(.failure(VoiceModel.Failure.noFolder))
        }
        report(installing: true)
        let temporary = target.appendingPathExtension("tmp")
        let started = ProcessInfo.processInfo.systemUptime
        do {
            try VoiceModel.gunzip(partURL, to: temporary, expecting: file)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: temporary, to: target)
            try? FileManager.default.removeItem(at: partURL)
            log.info("voice: \(file.name, privacy: .public) готов, распаковка \(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)) мс")
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            if error is VoiceModel.Failure { try? FileManager.default.removeItem(at: partURL) }
            return finish(.failure(error))
        }
        next()
    }

    private func report(installing: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        let got = doneBytes + received
        if let last = lastTick {
            let dt = now - last.time
            if dt < 0.25, !installing { return }
            if dt > 0 {
                let rate = Double(got - last.bytes) / dt
                speed = speed == 0 ? rate : speed * 0.7 + rate * 0.3
            }
        }
        lastTick = (now, got)
        let total = VoiceModel.downloadSize
        let left: Double? = speed > 10_000 ? Double(max(0, total - got)) / speed : nil
        let progress = Progress(received: got, total: total, secondsLeft: left, installing: installing)
        DispatchQueue.main.async { self.onProgress?(progress) }
    }

    private func finish(_ result: Result<Void, Error>) {
        session?.finishTasksAndInvalidate()  // сессия держит делегата: отпускаем
        session = nil
        current = nil
        if case .failure(let error) = result {
            log.error("voice: загрузка не удалась: \(error.localizedDescription, privacy: .public)")
        }
        DispatchQueue.main.async {
            self.isRunning = false
            self.onFinish?(result)
        }
    }
}
