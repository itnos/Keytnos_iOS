import UIKit

/// Язык клавиатуры: раскладка букв и словарь свайпа. Переключается свайпом по пробелу.
enum KeyboardLanguage: String, CaseIterable {
    case russian = "ru"
    case english = "en"

    /// Надпись на пробеле - название языка на нём самом.
    var displayName: String {
        switch self {
        case .russian: return "Русский"
        case .english: return "English"
        }
    }

    /// Надпись клавиши возврата со страницы цифр к буквам.
    var lettersPageLabel: String {
        switch self {
        case .russian: return "АБВ"
        case .english: return "ABC"
        }
    }

    /// Имя файла словаря в расширении (собирает фаза «Словари» из ThirdParty/AOSPDictionary).
    var dictionaryName: String {
        switch self {
        case .russian: return "ru_aosp"
        case .english: return "en_aosp"
        }
    }

    /// Буквенные ряды и сколько клавиш помещается в ряд.
    /// Русская - как на iPhone: 11, 11 и 9 букв; совпадает с раскладкой «East Slavic» FUTO.
    /// Английская - QWERTY 10, 9 и 7; совпадает с en_qwerty FUTO (q = 0,05, a = 0,10, z = 0,20).
    fileprivate var letterRows: (rows: [String], rowUnits: CGFloat, functionWidth: CGFloat) {
        switch self {
        case .russian: return (["йцукенгшщзх", "фывапролджэ", "ячсмитьбю"], 11, 1)
        case .english: return (["qwertyuiop", "asdfghjkl", "zxcvbnm"], 10, 1.5)
        }
    }

    /// Буквы по долгому нажатию - из таблицы AOSP (KeyAlternates.swift, tools/build_alternates.py).
    fileprivate var alternates: [String: KeyAlternatives] {
        KeyAlternatesTable.table[rawValue] ?? [:]
    }

    /// Следующий язык при свайпе по пробелу (direction: 1 - вправо, -1 - влево).
    func switched(_ direction: Int) -> KeyboardLanguage {
        let all = Self.allCases
        let index = all.firstIndex(of: self) ?? 0
        return all[(index + (direction >= 0 ? 1 : all.count - 1)) % all.count]
    }
}

/// Что делает клавиша.
enum KeyAction: Equatable {
    case letter(String)   // буква: печатается нажатием и участвует в свайпе
    case symbol(String)   // цифра или знак: только нажатие
    case shift
    case backspace
    case space
    case returnKey
    case globe            // нажатие - смена языка, удержание - меню глобуса (GlobeMenuItem)
    case page(KeyboardPage)
}

enum KeyboardPage {
    case letters
    case symbols      // «123»: цифры и частые знаки
    case moreSymbols  // «#+=»: скобки, математика, валюты
}

/// Меню глобуса по удержанию: значки в ряд над глобусом,
/// сразу выбраны настройки; палец ведут вбок по значкам, при отпускании срабатывает выбранный.
enum GlobeMenuItem: CaseIterable {
    case settings      // открыть приложение Keytnos с настройками
    case hideKeyboard  // свернуть клавиатуру
    case nextKeyboard  // закрыть: переключиться на следующую клавиатуру iPhone

    /// Значок SF Symbols: шестерёнка, клавиатура со стрелкой вниз, крестик в круге.
    var symbolName: String {
        switch self {
        case .settings: return "gearshape.fill"
        case .hideKeyboard: return "keyboard.chevron.compact.down"
        case .nextKeyboard: return "xmark.circle"
        }
    }
}

struct Key {
    let action: KeyAction
    /// Ширина в «клавишах» раскладки: 1 - буква. Ширина ряда - KeyboardLayout.rowUnits.
    let width: CGFloat
    /// Буквы и знаки по долгому нажатию: [ё, е] на «е», [a, à, á, …] на «a», [; / ( ) # … ! ?] на точке.
    /// В свайпе ё и ъ заменяют «е» и «ь».
    var alternatives: KeyAlternatives?

    var letter: String? {
        if case .letter(let s) = action { return s }
        return nil
    }
}

/// Раскладка страницы: ряды клавиш. Ряд короче rowUnits ставится по центру
/// (средний ряд английской раскладки, как на iPhone).
struct KeyboardLayout {
    let page: KeyboardPage
    let language: KeyboardLanguage
    /// Сколько буквенных клавиш помещается в ряд.
    let rowUnits: CGFloat
    let rows: [[Key]]

    static func letters(_ language: KeyboardLanguage) -> KeyboardLayout {
        let (letterRows, units, functionWidth) = language.letterRows
        let alternates = language.alternates
        func letterRow(_ letters: String) -> [Key] {
            letters.map { Key(action: .letter(String($0)), width: 1, alternatives: alternates[String($0)]) }
        }
        let third = [Key(action: .shift, width: functionWidth)] + letterRow(letterRows[2])
            + [Key(action: .backspace, width: functionWidth)]
        let rows = [letterRow(letterRows[0]), letterRow(letterRows[1]), third,
                    bottomRow(page: .letters, units: units)]
        return KeyboardLayout(page: .letters, language: language, rowUnits: units, rows: rows)
    }

    /// Две страницы знаков: «123» - цифры и частые знаки,
    /// «#+=» (more) - скобки, математика, валюты. Третий ряд у обеих одинаковый: клавиша другой страницы знаков
    /// («#+=» или «123»), . , ? ! ' и «стереть».
    static func symbols(_ language: KeyboardLanguage, more: Bool = false) -> KeyboardLayout {
        func symbolRow(_ symbols: [String], width: CGFloat) -> [Key] {
            symbols.map { Key(action: .symbol($0), width: width) }
        }
        let page: KeyboardPage = more ? .moreSymbols : .symbols
        let first = more ? ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="]
                         : ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
        let second = more ? ["_", "\\", "|", "~", "<", ">", "$", "€", "£", "·"]
                          : ["-", "/", ":", ";", "(", ")", "₽", "&", "@", "\""]
        let third = [Key(action: .page(more ? .symbols : .moreSymbols), width: 1.5)]
            + symbolRow([".", ",", "?", "!", "'"], width: 1.6) + [Key(action: .backspace, width: 1.5)]
        let rows = [symbolRow(first, width: 1.1), symbolRow(second, width: 1.1), third,
                    bottomRow(page: page, units: 11)]
        return KeyboardLayout(page: page, language: language, rowUnits: 11, rows: rows)
    }

    /// Нижний ряд один и тот же на всех раскладках и страницах: смена страницы
    /// («123» или «АБВ»), глобус, запятая, пробел, точка, ввод. Доли считаются от 11 клавиш русской,
    /// пробел забирает остаток. Глобус есть всегда, шириной с запятую.
    private static func bottomRow(page: KeyboardPage, units: CGFloat) -> [Key] {
        let scale = units / 11
        let row = [Key(action: .page(page == .letters ? .symbols : .letters), width: 1.5 * scale),
                   Key(action: .globe, width: 1 * scale),
                   Key(action: .symbol(","), width: 1 * scale), Key(action: .space, width: 0),
                   Key(action: .symbol("."), width: 1 * scale, alternatives: periodAlternatives),
                   Key(action: .returnKey, width: 2 * scale)]
        let used = row.reduce(0) { $0 + $1.width }
        return row.map { $0.action == .space ? Key(action: .space, width: units - used) : $0 }
    }

    /// Знаки долгим нажатием на точку у пробела:
    /// сразу выбран «?» - он стоит над самой точкой, палец влево выбирает другие.
    private static let periodAlternatives = KeyAlternatives(options: [";", "/", "(", ")", "#", "…", "!", "?"],
                                                            selected: 7)
}

/// Клавиша на экране: ячейка (вся зона нажатия, ячейки покрывают клавиатуру без щелей)
/// и видимая плашка внутри неё.
struct PlacedKey {
    let key: Key
    let row: Int
    let cell: CGRect
    let frame: CGRect
}

/// Геометрия клавиатуры для заданного размера.
struct KeyboardGeometry {
    let keys: [PlacedKey]
    /// Область трёх буквенных рядов. Точки жеста и центры клавиш нормируются по ней в 0..1:
    /// ширина ряда (rowUnits клавиш) -> 0..1 по x, три ряда -> 0..1 по y (как в обучении модели FUTO).
    let lettersArea: CGRect
    let unit: CGFloat

    static let sideInset: CGFloat = 3

    init(layout: KeyboardLayout, size: CGSize, compact: Bool) {
        let rowHeight = size.height / CGFloat(layout.rows.count)
        let unit = (size.width - 2 * Self.sideInset) / layout.rowUnits
        let hGap: CGFloat = 5
        let vGap: CGFloat = compact ? 7 : 11
        var placed: [PlacedKey] = []
        for (r, row) in layout.rows.enumerated() {
            let rowWidth = row.reduce(0) { $0 + $1.width }
            var x = Self.sideInset + (layout.rowUnits - rowWidth) / 2 * unit
            let y = CGFloat(r) * rowHeight
            for (i, key) in row.enumerated() {
                var cell = CGRect(x: x, y: y, width: key.width * unit, height: rowHeight)
                // крайние ячейки тянутся до краёв экрана, чтобы промах мимо края попадал в клавишу
                if i == 0 { cell.size.width += cell.minX; cell.origin.x = 0 }
                if i == row.count - 1 { cell.size.width = size.width - cell.minX }
                let frame = CGRect(x: x, y: y, width: key.width * unit, height: rowHeight)
                    .insetBy(dx: hGap / 2, dy: vGap / 2)
                placed.append(PlacedKey(key: key, row: r, cell: cell, frame: frame))
                x += key.width * unit
            }
        }
        keys = placed
        self.unit = unit
        lettersArea = CGRect(x: Self.sideInset, y: 0, width: unit * layout.rowUnits, height: rowHeight * 3)
    }

    func key(at point: CGPoint) -> PlacedKey? {
        if let hit = keys.first(where: { $0.cell.contains(point) }) { return hit }
        // выше или ниже клавиатуры: ближайшая по горизонтали клавиша крайнего ряда
        let row = point.y < 0 ? 0 : (keys.map(\.row).max() ?? 0)
        return keys.filter { $0.row == row }.min { abs($0.cell.midX - point.x) < abs($1.cell.midX - point.x) }
    }

    func normalized(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - lettersArea.minX) / lettersArea.width,
                y: (point.y - lettersArea.minY) / lettersArea.height)
    }

    /// Фактические центры буквенных клавиш в нормированных координатах.
    var letterCenters: (letters: String, x: [Float], y: [Float]) {
        var letters = "", xs: [Float] = [], ys: [Float] = []
        for placed in keys {
            guard let letter = placed.key.letter else { continue }
            let p = normalized(CGPoint(x: placed.frame.midX, y: placed.frame.midY))
            letters += letter
            xs.append(Float(p.x))
            ys.append(Float(p.y))
        }
        return (letters, xs, ys)
    }
}
