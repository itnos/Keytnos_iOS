import SwiftUI

/// «О приложении»: версия, «Как включить» и открытые компоненты с лицензиями.
/// Строка «работает на технологии FUTO Swipe» обязательна по лицензии весов модели
/// (FUTO Model Weights License 1.0, ThirdParty/FutoSwipeModel/LICENSE.md): её нельзя убирать.
struct AboutView: View {
    private struct Component: Identifiable {
        let id = UUID()
        let name: String
        let role: String
        let license: String
        let url: String
    }

    private let components = [
        Component(name: "FUTO Swipe", role: "движок распознавания свайпа (C++)",
                  license: "GPL-3.0-or-later", url: "https://gitlab.futo.org/keyboard/swipe-library"),
        Component(name: "Модель FUTO Swipe honorable_sturgeon", role: "нейросеть, переводящая жест в буквы",
                  license: "FUTO Model Weights License 1.0", url: "https://huggingface.co/futo-org/futo-swipe"),
        Component(name: "ExecuTorch", role: "запуск модели на телефоне",
                  license: "BSD-3-Clause", url: "https://github.com/pytorch/executorch"),
        Component(name: "Словари AOSP LatinIME", role: "русские и английские слова с частотами",
                  license: "Apache License 2.0",
                  url: "https://android.googlesource.com/platform/packages/inputmethods/LatinIME/+/refs/heads/main/dictionaries/"),
        Component(name: "tinyasr", role: "распознавание речи для голосового ввода (Rust), модель en-ru-uk",
                  license: "GPL-3.0-or-later", url: "https://github.com/dkaraush/tinyasr"),
        Component(name: "Silero VAD", role: "поиск речи в звуке, внутри tinyasr",
                  license: "MIT", url: "https://github.com/snakers4/silero-vad"),
        Component(name: "Unicode Emoji и CLDR", role: "список смайликов, их порядок и названия для поиска",
                  license: "Unicode License v3, © 1991-2026 Unicode, Inc.", url: "https://www.unicode.org/license.txt"),
    ]

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Версия", value: version)
                Text("Свайп работает на технологии FUTO Swipe.")
                    .font(.headline)
            }
            Section {
                NavigationLink("Как включить", value: SettingsPage.setup)
            }
            Section {
                ForEach(components) { component in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(component.name).font(.body.weight(.semibold))
                        Text(component.role).font(.subheadline).foregroundStyle(.secondary)
                        Text(component.license).font(.footnote)
                        if let url = URL(string: component.url) {
                            Link(component.url, destination: url).font(.footnote).lineLimit(1)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("Открытые компоненты")
            }
        }
        .navigationTitle("О приложении")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack { AboutView() }
}
