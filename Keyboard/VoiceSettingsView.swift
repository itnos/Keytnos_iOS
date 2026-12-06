import AVFAudio
import SwiftUI
import UIKit

/// «Голосовой ввод» (раздел «Жесты и голос»): как пользоваться, разрешение на микрофон (его спрашивает приложение, клавиатура пользуется им),
/// движок распознавания tinyasr (скачан ли, скачать заранее, удалить).
struct VoiceSettingsView: View {
    @StateObject private var model = VoiceSettingsModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Form {
            Section {
                Text("Удерживайте значок микрофона справа на пробеле и говорите. Отпустили сразу - запись идёт без рук, пока не нажмёте «Готово». Держите дольше - запись до отпускания пальца, как рация.")
                Text("«Пауза» дослушивает ещё секунду, потом звук в текст не идёт: можно подумать или переждать шум. Нажмите на слово в панели, чтобы заменить его или стереть.")
                Text("Речь распознаётся прямо на телефоне движком tinyasr и никуда не отправляется. Язык записи - как на клавиатуре: русский или английский.")
            } header: {
                Text("Как пользоваться")
            }

            Section {
                HStack {
                    Text("Микрофон")
                    Spacer()
                    Text(model.micStatus).foregroundStyle(.secondary)
                }
                switch model.mic {
                case .undetermined:
                    Button("Разрешить микрофон") { model.requestMicrophone() }
                case .denied:
                    Button("Открыть настройки") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                default:
                    EmptyView()
                }
            } header: {
                Text("Микрофон")
            } footer: {
                Text("Ещё голосу нужен полный доступ: Настройки → Основные → Клавиатура → Клавиатуры → Keytnos → «Разрешить полный доступ».")
            }

            Section {
                HStack {
                    Text("Движок")
                    Spacer()
                    Text(model.engineStatus).foregroundStyle(.secondary)
                }
                if model.downloading {
                    ProgressView(value: model.progress) {
                        Text(model.progressText).font(.footnote)
                    }
                    Button("Остановить") { model.cancel() }
                } else if !model.installed {
                    Button("Скачать сейчас, \(model.downloadMegabytes) МБ") { model.download() }
                } else {
                    Button("Удалить движок", role: .destructive) { model.remove() }
                }
                if let error = model.error {
                    Text(error).foregroundStyle(.red).font(.footnote)
                }
            } header: {
                Text("Движок распознавания")
            } footer: {
                Text("Скачивается один раз при первом включении голоса, около \(model.downloadMegabytes) МБ, со страницы Keytnos на GitHub; файлы сверяются по контрольной сумме. Можно скачать заранее здесь, например по Wi-Fi. Интернет клавиатуре нужен только для этого.")
            }
        }
        .navigationTitle("Голосовой ввод")
        .onAppear { model.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.refresh() }  // вернулись из Настроек: разрешение могло поменяться
        }
    }
}

final class VoiceSettingsModel: ObservableObject {
    @Published var mic: AVAudioApplication.recordPermission = .undetermined
    @Published var installed = false
    @Published var usedBytes: Int64 = 0
    @Published var downloading = false
    @Published var progress = 0.0
    @Published var progressText = ""
    @Published var error: String?
    private var downloader: VoiceModelDownloader?

    var downloadMegabytes: Int { Self.megabytes(VoiceModel.downloadSize) }

    var micStatus: String {
        switch mic {
        case .granted: return "Разрешён"
        case .denied: return "Запрещён"
        default: return "Не спрашивали"
        }
    }

    var engineStatus: String {
        if downloading { return "Загрузка" }
        return installed ? "Скачан, \(Self.megabytes(usedBytes)) МБ" : "Не скачан"
    }

    func refresh() {
        mic = AVAudioApplication.shared.recordPermission
        installed = VoiceModel.isInstalled
        usedBytes = VoiceModel.usedBytes
    }

    func requestMicrophone() {
        AVAudioApplication.requestRecordPermission { _ in
            DispatchQueue.main.async { self.refresh() }
        }
    }

    func download() {
        error = nil
        let downloader = VoiceModelDownloader()
        downloader.onProgress = { [weak self] p in
            guard let self else { return }
            self.progress = Double(p.received) / Double(max(1, p.total))
            if p.installing {
                self.progressText = "Распаковка и проверка…"
            } else {
                var text = "\(Self.megabytes(p.received)) из \(Self.megabytes(p.total)) МБ"
                if let left = p.secondsLeft { text += " · ещё \(max(1, Int(left.rounded(.up)))) с" }
                self.progressText = text
            }
        }
        downloader.onFinish = { [weak self] result in
            guard let self else { return }
            self.downloading = false
            if case .failure(let failure) = result {
                if let voice = failure as? VoiceModel.Failure, case .cancelled = voice {
                    self.error = nil
                } else {
                    self.error = failure.localizedDescription
                }
            }
            self.downloader = nil
            self.refresh()
        }
        self.downloader = downloader
        downloading = true
        progress = 0
        progressText = "0 из \(downloadMegabytes) МБ"
        downloader.start()
    }

    func cancel() {
        downloader?.cancel()
    }

    func remove() {
        do {
            try VoiceModel.remove()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        refresh()
    }

    private static func megabytes(_ bytes: Int64) -> Int {
        Int((Double(bytes) / 1_048_576).rounded())
    }
}
