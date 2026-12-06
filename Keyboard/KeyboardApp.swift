import SwiftUI

/// Приложение-контейнер клавиатуры: разделы настроек, поле для пробы, «О приложении» с лицензиями.
/// Сама клавиатура - расширение KeyboardExtension, приложение её только везёт.
@main
struct KeyboardApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
