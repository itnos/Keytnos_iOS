// Создан tools/build_alternates.py из AOSP LatinIME KeyboardTextsTable.java
// (ThirdParty/AOSPKeyboardTexts, Apache License 2.0). Руками не править - перегенерировать.

/// Буквы по долгому нажатию: варианты в порядке показа и какой выбран сразу.
struct KeyAlternatives {
    let options: [String]
    let selected: Int
}

enum KeyAlternatesTable {
    /// Код языка (KeyboardLanguage.rawValue) -> буква клавиши -> варианты.
    static let table: [String: [String: KeyAlternatives]] = [
        "ru": [
            "е": KeyAlternatives(options: ["ё", "е"], selected: 0),
            "ь": KeyAlternatives(options: ["ъ", "ь"], selected: 0),
        ],
        "en": [
            "a": KeyAlternatives(options: ["a", "à", "á", "â", "ä", "æ", "ã", "å", "ā"], selected: 0),
            "c": KeyAlternatives(options: ["c", "ç"], selected: 0),
            "e": KeyAlternatives(options: ["e", "é", "è", "ê", "ë", "ē"], selected: 0),
            "i": KeyAlternatives(options: ["i", "í", "î", "ï", "ī", "ì"], selected: 0),
            "n": KeyAlternatives(options: ["n", "ñ"], selected: 0),
            "o": KeyAlternatives(options: ["o", "ó", "ô", "ö", "ò", "œ", "ø", "ō", "õ"], selected: 0),
            "s": KeyAlternatives(options: ["s", "ß"], selected: 0),
            "u": KeyAlternatives(options: ["u", "ú", "û", "ü", "ù", "ū"], selected: 0),
        ],
    ]
}
