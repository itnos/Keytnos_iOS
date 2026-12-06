import AVFoundation
import SwiftUI
import UIKit

/// Экраны приложения. Главный (ContentView) ведёт к разделам, разделы - к прежним экранам слов, голоса и переноса.
enum SettingsPage: Hashable {
    case setup, languages, sounds, keys, gestures, personalization, about
    case voice, ownWords, learnedWords, backup

    @ViewBuilder var destination: some View {
        switch self {
        case .setup: SetupView()
        case .languages: LanguagesSettingsView()
        case .sounds: SoundsSettingsView()
        case .keys: KeysSettingsView()
        case .gestures: GesturesSettingsView()
        case .personalization: PersonalizationSettingsView()
        case .about: AboutView()
        case .voice: VoiceSettingsView()
        case .ownWords: OwnWordsView()
        case .learnedWords: LearnedWordsView()
        case .backup: BackupView()
        }
    }

    /// Раздел главного экрана, где лежит экран: подпись в результатах поиска.
    var sectionTitle: String {
        switch self {
        case .languages: "Языки"
        case .sounds: "Звуки и вибрации"
        case .keys: "Кнопки"
        case .gestures, .voice: "Жесты и голос"
        case .personalization, .ownWords, .learnedWords, .backup: "Персонализация"
        case .setup, .about: "О приложении"
        }
    }
}

/// Раздел на главном экране: значок в цветном квадрате, название, пояснение.
struct SettingsSection: Identifiable {
    let page: SettingsPage
    let symbol: String
    let color: Color
    let title: String
    let subtitle: String?
    var id: SettingsPage { page }

    static let all: [SettingsSection] = [
        SettingsSection(page: .languages, symbol: "globe", color: .indigo, title: "Языки", subtitle: "Русский, English"),
        SettingsSection(page: .sounds, symbol: "speaker.wave.2.fill", color: .indigo, title: "Звуки и вибрации", subtitle: nil),
        SettingsSection(page: .keys, symbol: "keyboard", color: .indigo, title: "Кнопки",
                        subtitle: "Ряд цифр, дополнительные символы"),
        SettingsSection(page: .gestures, symbol: "hand.point.up.left.fill", color: .indigo, title: "Жесты и голос",
                        subtitle: "Свайп, курсор, голосовой ввод"),
        SettingsSection(page: .personalization, symbol: "lock.shield.fill", color: .indigo, title: "Персонализация",
                        subtitle: "Мои слова, обучение, перенос данных"),
        SettingsSection(page: .about, symbol: "info", color: Color(.systemGray), title: "О приложении",
                        subtitle: "Версия, как включить, лицензии"),
    ]
}

/// Строка раздела, как в «Настройках» iOS: белый значок в цветном квадрате, название, пояснение серым.
struct SettingsRow: View {
    let symbol: String
    var color: Color = .indigo
    let title: String
    var subtitle: String? = nil
    var subtitleColor: Color = .secondary

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(subtitleColor)
                }
            }
        }
        .padding(.vertical, 3)
    }
}

/// Строка внутри раздела: значок цветом разделов, название и пояснение серым.
struct HintRow: View {
    let symbol: String
    let title: String
    var text: String? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 19))
                .foregroundStyle(.indigo)
                .frame(width: 28, height: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let text {
                    Text(text)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Поиск

/// Что находит поиск главного экрана: название настройки или раздела и ещё слова, по которым её ищут.
struct SettingsSearchItem: Identifiable {
    let title: String
    let page: SettingsPage
    let words: String
    var id: String { title }

    /// Где лежит: раздел или «Раздел», если это сам раздел.
    var place: String { page.sectionTitle == title ? "Раздел" : page.sectionTitle }

    static let all: [SettingsSearchItem] = [
        SettingsSearchItem(title: "Языки", page: .languages, words: "русский english английский раскладка йцукен qwerty"),
        SettingsSearchItem(title: "Звуки и вибрации", page: .sounds, words: "звук вибрация отклик"),
        SettingsSearchItem(title: "Звуки", page: .sounds, words: "звук нажатий щелчок"),
        SettingsSearchItem(title: "Виброотклик клавиш", page: .sounds, words: "вибрация отдача"),
        SettingsSearchItem(title: "Сила виброотклика", page: .sounds, words: "вибрация"),
        SettingsSearchItem(title: "Кнопки", page: .keys, words: "клавиши"),
        SettingsSearchItem(title: "Ряд цифр над буквами", page: .keys, words: "цифры 123"),
        SettingsSearchItem(title: "Дополнительные символы", page: .keys, words: "знаки долгое нажатие"),
        SettingsSearchItem(title: "Жесты и голос", page: .gestures, words: "жест"),
        SettingsSearchItem(title: "Свайп", page: .gestures, words: "непрерывный ввод провести по буквам"),
        SettingsSearchItem(title: "Курсор", page: .gestures, words: "пробел"),
        SettingsSearchItem(title: "Смена языка", page: .gestures, words: "глобус пробел переключить"),
        SettingsSearchItem(title: "Меню глобуса", page: .gestures, words: "свернуть другая клавиатура"),
        SettingsSearchItem(title: "Голосовой ввод", page: .voice, words: "голос микрофон речь диктовка движок tinyasr"),
        SettingsSearchItem(title: "Персонализация", page: .personalization, words: "словарь"),
        SettingsSearchItem(title: "Мои слова", page: .ownWords, words: "словарь добавить слово названия email"),
        SettingsSearchItem(title: "Выученные слова", page: .learnedWords, words: "словарь собранные"),
        SettingsSearchItem(title: "Учиться на моих словах", page: .personalization, words: "обучение запоминать"),
        SettingsSearchItem(title: "Нецензурные слова", page: .personalization, words: "мат грубые"),
        SettingsSearchItem(title: "Перенос и очистка данных", page: .backup,
                           words: "выгрузить загрузить файл очистить копия сохранить настройки"),
        SettingsSearchItem(title: "Как включить", page: .setup, words: "полный доступ добавить клавиатуру"),
        SettingsSearchItem(title: "О приложении", page: .about, words: "версия лицензии futo"),
    ]

    /// Сначала совпадения в названии, потом по словам; «ё» и «е» не различаются.
    static func matching(_ query: String) -> [SettingsSearchItem] {
        let q = fold(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return [] }
        let byTitle = all.filter { fold($0.title).contains(q) }
        let byWords = all.filter { !fold($0.title).contains(q) && fold($0.words).contains(q) }
        return byTitle + byWords
    }

    private static func fold(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "ё", with: "е")
    }
}

/// Найденное вместо разделов, пока в поиске есть текст; нажатие открывает раздел с этой настройкой.
struct SettingsSearchResults: View {
    let query: String

    var body: some View {
        let found = SettingsSearchItem.matching(query)
        Section {
            if found.isEmpty {
                Text("Ничего не найдено").foregroundStyle(.secondary)
            }
            ForEach(found) { item in
                NavigationLink(value: item.page) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                        Text(item.place)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            if !found.isEmpty { Text("Найдено: \(found.count)") }
        }
    }
}

// MARK: - Разделы

/// «Языки»: какие раскладки есть и как между ними переключаться.
struct LanguagesSettingsView: View {
    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Русский")
                    Text("ЙЦУКЕН").font(.subheadline).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("English")
                    Text("QWERTY").font(.subheadline).foregroundStyle(.secondary)
                }
            } header: {
                Text("Раскладки")
            } footer: {
                Text("Язык меняется глобусом слева от запятой или если провести пальцем по пробелу влево или вправо. Подсказки, свайп и голосовой ввод работают на языке клавиатуры.")
            }
        }
        .navigationTitle("Языки")
    }
}

/// «Кнопки»: ряд цифр над буквами и дополнительные символы. Файл `settings` общей папки, клавиатура меняется сразу.
struct KeysSettingsView: View {
    @State private var settings = UserWordsSettings()

    var body: some View {
        Form {
            Section {
                Toggle("Ряд цифр над буквами", isOn: binding(\.numberRow))
            } footer: {
                Text("Цифры 1-0 всегда видны над буквами, без перехода на «123».")
            }
            Section {
                Toggle("Дополнительные символы", isOn: binding(\.extraSymbols))
            } footer: {
                Text("Цифры и знаки мелко над буквами, долгое нажатие на букву ставит её знак.")
            }
        }
        .navigationTitle("Кнопки")
        // настройки могли поменять загрузкой из файла («Перенос и очистка данных»)
        .onAppear { settings = UserWordsFiles.sharedFolder.map(UserWordsFiles.readSettings) ?? UserWordsSettings() }
    }

    /// Файл `settings` общий с другими экранами: перед записью перечитывается, меняется только своё поле.
    private func binding(_ key: WritableKeyPath<UserWordsSettings, Bool>) -> Binding<Bool> {
        Binding(get: { settings[keyPath: key] }, set: { value in
            settings[keyPath: key] = value
            guard let folder = UserWordsFiles.sharedFolder else { return }
            var current = UserWordsFiles.readSettings(folder)
            current[keyPath: key] = value
            try? UserWordsFiles.writeSettings(current, folder)
        })
    }
}

/// «Жесты и голос»: как набирать жестами и ссылка на экран голосового ввода.
struct GesturesSettingsView: View {
    @StateObject private var voice = VoiceSettingsModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Form {
            Section {
                HintRow(symbol: "scribble", title: "Свайп",
                        text: "Ведите пальцем по буквам и отпустите: слово появится в тексте. Другой вариант - в строке над клавишами.")
                HintRow(symbol: "character.cursor.ibeam", title: "Курсор",
                        text: "Подержите пробел и водите пальцем: курсор пойдёт по тексту.")
                HintRow(symbol: "arrow.left.and.right", title: "Смена языка",
                        text: "Проведите по пробелу влево или вправо или нажмите глобус.")
                HintRow(symbol: "globe", title: "Меню глобуса",
                        text: "Подержите глобус: настройки, свернуть клавиатуру, другая клавиатура.")
            } header: {
                Text("Жесты")
            }
            Section {
                NavigationLink(value: SettingsPage.voice) {
                    HintRow(symbol: "mic.fill", title: "Голосовой ввод", text: voiceStatus)
                }
            } header: {
                Text("Голос")
            } footer: {
                Text("Подержите микрофон справа на пробеле и говорите. Речь распознаётся прямо на телефоне движком tinyasr.")
            }
        }
        .navigationTitle("Жесты и голос")
        .onAppear { voice.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { voice.refresh() }
        }
    }

    private var voiceStatus: String {
        let engine = voice.installed ? "Движок скачан" : "Движок не скачан"
        let mic: String
        switch voice.mic {
        case .granted: mic = "микрофон разрешён"
        case .denied: mic = "микрофон запрещён"
        default: mic = "микрофон не разрешали"
        }
        return engine + ", " + mic
    }
}

/// «Персонализация»: свои и выученные слова, выключатели обучения и нецензурных слов, перенос и очистка данных.
struct PersonalizationSettingsView: View {
    @StateObject private var model = UserWordsModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Form {
            Section {
                NavigationLink(value: SettingsPage.ownWords) {
                    HintRow(symbol: "book.closed", title: "Мои слова", text: "Свои слова, названия, email: подставляются первыми")
                }
                NavigationLink(value: SettingsPage.learnedWords) {
                    HintRow(symbol: "graduationcap", title: "Выученные слова", text: "Собраны из вашего набора, частые выше")
                }
            } header: {
                Text("Словарь")
            }

            Section {
                Toggle("Учиться на моих словах", isOn: $model.learning)
            } footer: {
                Text(model.learning
                     ? "Клавиатура запоминает слова, которые вы набираете, и поднимает частые в подсказках и свайпе. Слова хранятся только на этом телефоне."
                     : "Обучение выключено: новые слова не запоминаются, выученные по-прежнему подсказываются.")
            }

            Section {
                Toggle("Нецензурные слова", isOn: $model.profanity)
            } footer: {
                Text("Мат и грубые слова подсказываются и распознаются свайпом, как обычные. Выключите, если они не нужны.")
            }

            Section {
                NavigationLink(value: SettingsPage.backup) {
                    HintRow(symbol: "arrow.left.arrow.right", title: "Перенос и очистка данных")
                }
            } header: {
                Text("Данные")
            } footer: {
                Text("Слова, история смайликов и все настройки из всех разделов в одном файле: перенести на другой телефон, загрузить обратно или очистить.")
            }
        }
        .navigationTitle("Персонализация")
        .onAppear { model.reload() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.reloadIfChanged() }
        }
    }
}

/// «Как включить»: три шага; добавлена ли клавиатура и был ли у неё полный доступ, приложение видит само.
struct SetupView: View {
    @State private var added = KeyboardSetup.isAdded
    @State private var fullAccess = KeyboardSetup.hadFullAccess
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Form {
            Section {
                SetupStep(number: 1, done: added, title: "Добавьте Keytnos",
                          text: "Настройки → Основные → Клавиатура → Клавиатуры → Новая клавиатура → Keytnos")
                SetupStep(number: 2, done: fullAccess, title: "Разрешите полный доступ",
                          text: "Там же: Keytnos → «Разрешить полный доступ». Без него не работают голос и запоминание слов. Слова остаются на телефоне.")
                SetupStep(number: 3, done: fullAccess ? true : nil, title: "Выберите Keytnos",
                          text: "В любом поле удерживайте глобус под клавиатурой и выберите Keytnos.")
            } footer: {
                Text("Сделанные шаги приложение отмечает зелёной галочкой. Полный доступ отметится, когда вы откроете клавиатуру после его включения.")
            }
            Section {
                Button("Открыть настройки") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            } footer: {
                Text("В интернет клавиатура выходит только один раз: скачать движок голосового ввода.")
            }
        }
        .navigationTitle("Как включить")
        .onAppear(perform: refresh)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refresh() }  // вернулись из Настроек
        }
    }

    private func refresh() {
        added = KeyboardSetup.isAdded
        fullAccess = KeyboardSetup.hadFullAccess
    }
}

/// Шаг «Как включить»: номер в кружке (оранжевый - не сделан, серый - приложение этого не видит)
/// или зелёная галочка.
private struct SetupStep: View {
    let number: Int
    let done: Bool?
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle().fill(done == true ? Color.green : done == false ? Color.orange : Color(.systemGray))
                if done == true {
                    Image(systemName: "checkmark").font(.system(size: 13, weight: .bold))
                } else {
                    Text("\(number)").font(.subheadline.weight(.semibold))
                }
            }
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityValue(done == true ? "Сделано" : "")
    }
}

#Preview {
    NavigationStack { KeysSettingsView() }
}
