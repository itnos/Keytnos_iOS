import SwiftUI

/// Приложение-контейнер клавиатуры: как включить, поле для пробы, «О программе» с лицензиями.
/// Сама клавиатура - расширение KeyboardExtension, приложение её только везёт.
@main
struct KeyboardApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
