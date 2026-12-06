import Foundation

/// Включена ли клавиатура: для строки «Включите Keytnos» на главном экране и шагов «Как включить».
enum KeyboardSetup {
    /// Идентификатор расширения в списке клавиатур iOS.
    static let keyboardID = "net.sit30.keytnos.keyboard"

    /// Клавиатура добавлена в Настройках: список клавиатур iOS (`AppleKeyboards`) приложение видит
    /// в общих настройках системы. nil - списка не видно: тогда не известно, и приложение не пугает зря.
    static var isAdded: Bool? {
        guard let keyboards = UserDefaults.standard.object(forKey: "AppleKeyboards") as? [String] else { return nil }
        return keyboards.contains(keyboardID)
    }

    /// Метка в общей папке: клавиатура хоть раз открылась с полным доступом (без него ей туда не писать).
    private static var marker: URL? {
        UserWordsFiles.sharedFolder?.appendingPathComponent("full-access")
    }

    static var hadFullAccess: Bool {
        marker.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    /// Клавиатура зовёт при каждом открытии; метка пишется один раз.
    static func keyboardOpened(fullAccess: Bool) {
        guard fullAccess, let url = marker, !FileManager.default.fileExists(atPath: url.path) else { return }
        try? UserWordsFiles.write("\(Int(Date().timeIntervalSince1970))\n", to: url)
    }
}
