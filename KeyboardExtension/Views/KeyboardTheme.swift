import UIKit

/// Цвета клавиатуры для светлой и тёмной темы.
/// Тёмная: клавиши тёмно-серые,
/// служебные почти того же цвета, клавиша ввода синяя; фон - системный фон клавиатуры (#202020).
/// Светлая - по образцу системной клавиатуры iPhone.
struct KeyboardTheme {
    let letterKey: UIColor
    let letterKeyPressed: UIColor
    let functionKey: UIColor
    let functionKeyPressed: UIColor
    let returnKey: UIColor
    let returnKeyPressed: UIColor
    let returnKeyLabel: UIColor
    let keyLabel: UIColor
    let keyShadow: UIColor
    let trail: UIColor
    /// Окошко над нажатой клавишей (увеличенная буква, дополнительные буквы) и подсветка выбранной в нём.
    let balloon: UIColor
    let popupSelected: UIColor
    let suggestionText: UIColor
    let suggestionCurrent: UIColor
    let separator: UIColor
    let hint: UIColor

    static func make(dark: Bool) -> KeyboardTheme {
        if dark {
            return KeyboardTheme(
                letterKey: rgb(66, 63, 64),           // #423F40
                letterKeyPressed: rgb(98, 95, 96),
                functionKey: rgb(61, 61, 63),         // #3D3D3F
                functionKeyPressed: rgb(98, 95, 96),
                returnKey: rgb(76, 100, 254),         // #4C64FE
                returnKeyPressed: rgb(110, 130, 255),
                returnKeyLabel: .white,
                keyLabel: .white,
                keyShadow: UIColor(white: 0, alpha: 0.35),
                trail: UIColor(red: 0.45, green: 0.66, blue: 1.0, alpha: 0.9),
                balloon: rgb(59, 57, 58),             // #3B393A, окошко чуть темнее клавиш
                popupSelected: rgb(0, 131, 253),      // #0083FD
                suggestionText: .white,
                suggestionCurrent: .white,
                separator: UIColor(white: 1, alpha: 0.18),
                hint: UIColor(white: 1, alpha: 0.45))
        }
        return KeyboardTheme(
            letterKey: .white,
            letterKeyPressed: UIColor(red: 0.82, green: 0.84, blue: 0.86, alpha: 1),
            functionKey: UIColor(red: 0.67, green: 0.70, blue: 0.74, alpha: 1),
            functionKeyPressed: .white,
            returnKey: UIColor(red: 0.67, green: 0.70, blue: 0.74, alpha: 1),
            returnKeyPressed: .white,
            returnKeyLabel: .black,
            keyLabel: .black,
            keyShadow: UIColor(red: 0.54, green: 0.54, blue: 0.56, alpha: 1),
            trail: UIColor(red: 0.20, green: 0.47, blue: 1.0, alpha: 0.85),
            balloon: .white,
            popupSelected: .systemBlue,
            suggestionText: .black,
            suggestionCurrent: .black,
            separator: UIColor(white: 0, alpha: 0.15),
            hint: UIColor(white: 0, alpha: 0.4))
    }

    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> UIColor {
        UIColor(red: r / 255, green: g / 255, blue: b / 255, alpha: 1)
    }
}
