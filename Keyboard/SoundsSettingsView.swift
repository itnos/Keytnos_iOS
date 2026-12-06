import SwiftUI

/// «Звуки и вибрации»: звук и виброотклик нажатия клавиш, сила виброотклика. Значения - в файле `settings`
/// общей папки; клавиатура перечитывает его при открытии и по сигналу приложения. Включённый звук
/// и вибрацию сразу слышно и чувствуется: проба та же, что у клавиш (Shared/KeyFeedback.swift).
struct SoundsSettingsView: View {
    @State private var settings = UserWordsSettings()
    @State private var feedback = KeyFeedback()
    /// Сила последней пробы, пока двигают ползунок: вибрация пробуется на каждом шаге 0,1.
    @State private var triedStrength: Double?

    var body: some View {
        Form {
            Section {
                Toggle("Звуки", isOn: toggle(\.sound) { feedback.play(.input) })
                Toggle("Виброотклик клавиш", isOn: toggle(\.haptics) { feedback.vibrate(strength: settings.hapticStrength) })
                VStack(alignment: .leading, spacing: 10) {
                    Text("Сила виброотклика")
                        .foregroundStyle(settings.haptics ? .primary : .secondary)
                    Slider(value: strength, in: 0...1, onEditingChanged: { editing in
                        guard !editing else { return }
                        triedStrength = nil
                        feedback.vibrate(strength: settings.hapticStrength)
                        save()
                    })
                    .accessibilityLabel("Сила виброотклика")
                }
                .padding(.vertical, 4)
                .disabled(!settings.haptics)
            } footer: {
                Text("Звук и вибрация - в момент касания клавиши. iPhone даёт их клавиатуре только с полным доступом: Настройки → Основные → Клавиатура → Клавиатуры → Keytnos → «Разрешить полный доступ». В беззвучном режиме звука нет.")
            }
        }
        .navigationTitle("Звуки и вибрации")
        // настройки могли поменять загрузкой из файла («Перенос и очистка данных»)
        .onAppear { settings = UserWordsFiles.sharedFolder.map(UserWordsFiles.readSettings) ?? UserWordsSettings() }
    }

    /// Выключатель пишет файл сразу; включили - звук или вибрация пробуется.
    private func toggle(_ key: WritableKeyPath<UserWordsSettings, Bool>, tryOut: @escaping () -> Void) -> Binding<Bool> {
        Binding(get: { settings[keyPath: key] }, set: { value in
            settings[keyPath: key] = value
            save()
            if value { tryOut() }
        })
    }

    /// Ползунок: сила сразу пробуется, в файл попадает, когда палец отпустили.
    private var strength: Binding<Double> {
        Binding(get: { settings.hapticStrength }, set: { value in
            settings.hapticStrength = value
            if let tried = triedStrength, abs(value - tried) < 0.1 { return }
            triedStrength = value
            feedback.vibrate(strength: value)
        })
    }

    /// Файл `settings` общий с другими экранами: перед записью перечитывается, меняются только свои поля.
    private func save() {
        guard let folder = UserWordsFiles.sharedFolder else { return }
        var current = UserWordsFiles.readSettings(folder)
        current.sound = settings.sound
        current.haptics = settings.haptics
        current.hapticStrength = settings.hapticStrength
        try? UserWordsFiles.writeSettings(current, folder)
    }
}

#Preview {
    NavigationStack { SoundsSettingsView() }
}
