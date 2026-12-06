import SwiftUI
import UIKit

struct ContentView: View {
    /// Экраны, на которые ведёт главный.
    private enum Page: Hashable {
        case voice, ownWords, personalization, backup, about
    }

    @State private var text = ""
    @FocusState private var editing: Bool
    @State private var path: [Page] = []
    /// «Ряд цифр над буквами» (файл `settings` в общей папке, его читает клавиатура).
    @State private var numberRow = false

    /// Перед переходом на другой экран клавиатура убирается. Иначе при возврате iOS открывает её снова,
    /// а список не получает отступ под неё: низ списка остаётся под клавиатурой и не прокручивается.
    private var navigationPath: Binding<[Page]> {
        Binding(get: { path }, set: { newPath in
            if newPath.count > path.count {
                editing = false
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
            path = newPath
        })
    }

    /// Файл настроек пишется, только когда выключатель переключил человек; клавиатура меняется сразу.
    private var numberRowBinding: Binding<Bool> {
        Binding(get: { numberRow }, set: { value in
            numberRow = value
            guard let folder = UserWordsFiles.sharedFolder else { return }
            var settings = UserWordsFiles.readSettings(folder)
            settings.numberRow = value
            try? UserWordsFiles.writeSettings(settings, folder)
        })
    }

    var body: some View {
        NavigationStack(path: navigationPath) {
            Form {
                Section {
                    Text("1. Откройте **Настройки → Основные → Клавиатура → Клавиатуры → Новая клавиатура** и в разделе «Сторонние клавиатуры» выберите **Keytnos**.")
                    Text("2. В любом поле ввода нажмите и удерживайте глобус под клавиатурой и выберите Keytnos.")
                    Text("3. Ведите пальцем по буквам, не отрывая его, и отпустите: слово появится в тексте. Если клавиатура ошиблась, нажмите другой вариант в строке над клавишами.")
                    Text("4. Язык (русский или английский) меняется глобусом слева от запятой или если провести пальцем по пробелу влево или вправо. Если глобус удерживать, над ним откроется меню: настройки (это приложение), свернуть клавиатуру и закрыть - переключиться на другую клавиатуру.")
                    Text("5. Чтобы клавиатура запоминала ваши слова и показывала их здесь, в «Персонализации», включите там же **Keytnos → «Разрешить полный доступ»**. Слова остаются на телефоне: в интернет клавиатура выходит только один раз, чтобы скачать движок голосового ввода.")
                    Text("6. Голос: удерживайте значок микрофона справа на пробеле и говорите. Нужны полный доступ и разрешение на микрофон в разделе «Голос».")
                    Button("Открыть настройки") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                } header: {
                    Text("Как включить")
                }

                Section {
                    TextEditor(text: $text)
                        .focused($editing)
                        .frame(minHeight: 140)
                    if !text.isEmpty {
                        Button("Очистить", role: .destructive) { text = "" }
                    }
                } header: {
                    Text("Проверка")
                } footer: {
                    Text("Поле для пробы клавиатуры. Текст никуда не отправляется и не сохраняется.")
                }

                Section {
                    Toggle("Ряд цифр над буквами", isOn: numberRowBinding)
                } header: {
                    Text("Настройки")
                } footer: {
                    Text("Цифры 1-0 всегда видны над буквами, без перехода на «123».")
                }

                Section {
                    NavigationLink("Голос", value: Page.voice)
                } footer: {
                    Text("Речь распознаётся прямо на телефоне движком tinyasr, текст появляется сразу и правится по ходу.")
                }

                Section {
                    NavigationLink("Мои слова", value: Page.ownWords)
                    NavigationLink("Персонализация", value: Page.personalization)
                } footer: {
                    Text("«Мои слова» - то, что вы добавили сами: имена, названия, фразы, email; они подставляются первыми. «Персонализация» - слова, которые клавиатура собрала из вашего набора; частые поднимаются в подсказках и свайпе.")
                }

                Section {
                    NavigationLink("Перенос и очистка данных", value: Page.backup)
                } footer: {
                    Text("Выгрузить слова, историю смайликов и настройки в файл и загрузить их обратно, например на другом телефоне, или очистить.")
                }

                Section {
                    NavigationLink("О программе", value: Page.about)
                }
            }
            // Клавиатуру можно убрать, потянув список вниз.
            .scrollDismissesKeyboard(.interactively)
            // настройку могли поменять загрузкой из файла («Перенос и очистка данных»)
            .onAppear { numberRow = UserWordsFiles.sharedFolder.map(UserWordsFiles.readSettings)?.numberRow ?? false }
            .navigationTitle("Keytnos")
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .voice: VoiceSettingsView()
                case .ownWords: OwnWordsView()
                case .personalization: PersonalizationView()
                case .backup: BackupView()
                case .about: AboutView()
                }
            }
        }
    }
}

#Preview {
    ContentView()
}
