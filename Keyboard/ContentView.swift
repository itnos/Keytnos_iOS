import SwiftUI
import UIKit

/// Главный экран: строка «Включите Keytnos» (пока клавиатура не добавлена в Настройках), поле «Проверка»
/// и разделы настроек со значками, как в «Настройках» iOS; у каждого раздела свой экран (SettingsSections.swift).
/// Поиск ищет по названиям настроек и открывает раздел, где настройка лежит.
struct ContentView: View {
    @State private var text = ""
    @FocusState private var editing: Bool
    @State private var path: [SettingsPage] = []
    @State private var query = ""
    /// Клавиатура есть в списке клавиатур iOS (nil - не известно); проверяется при каждом возврате в приложение.
    @State private var keyboardAdded: Bool? = true
    @Environment(\.scenePhase) private var scenePhase

    /// Перед переходом на другой экран клавиатура убирается. Иначе при возврате iOS открывает её снова,
    /// а список не получает отступ под неё: низ списка остаётся под клавиатурой и не прокручивается.
    private var navigationPath: Binding<[SettingsPage]> {
        Binding(get: { path }, set: { newPath in
            if newPath.count > path.count {
                editing = false
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
            path = newPath
        })
    }

    var body: some View {
        NavigationStack(path: navigationPath) {
            List {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    if keyboardAdded == false {
                        Section {
                            NavigationLink(value: SettingsPage.setup) {
                                SettingsRow(symbol: "keyboard", color: .orange, title: "Включите Keytnos",
                                            subtitle: "Клавиатура ещё не добавлена в Настройках", subtitleColor: .orange)
                            }
                        }
                    }

                    Section {
                        TextEditor(text: $text)
                            .focused($editing)
                            .frame(minHeight: 88)
                            .overlay(alignment: .topLeading) {
                                if text.isEmpty {
                                    Text("Попробуйте клавиатуру здесь")
                                        .foregroundStyle(.tertiary)
                                        .padding(.top, 8)
                                        .padding(.leading, 5)
                                        .allowsHitTesting(false)
                                }
                            }
                        if !text.isEmpty {
                            Button("Очистить", role: .destructive) { text = "" }
                        }
                    } header: {
                        Text("Проверка")
                    }

                    Section {
                        ForEach(SettingsSection.all) { section in
                            NavigationLink(value: section.page) {
                                SettingsRow(symbol: section.symbol, color: section.color, title: section.title, subtitle: section.subtitle)
                            }
                        }
                    }
                } else {
                    SettingsSearchResults(query: query)
                }
            }
            // Клавиатуру можно убрать, потянув список вниз.
            .scrollDismissesKeyboard(.interactively)
            .searchable(text: $query, prompt: "Поиск")
            .navigationTitle("Keytnos")
            .navigationDestination(for: SettingsPage.self) { page in
                page.destination
                    .navigationBarTitleDisplayMode(.inline)
            }
            .onAppear { keyboardAdded = KeyboardSetup.isAdded }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { keyboardAdded = KeyboardSetup.isAdded }  // вернулись из Настроек
            }
        }
    }
}

#Preview {
    ContentView()
}
