#!/usr/bin/env python3
"""Делает KeyboardExtension/Layout/KeyAlternates.swift - буквы по долгому нажатию для раскладок клавиатуры -
из таблицы AOSP LatinIME (ThirdParty/AOSPKeyboardTexts/KeyboardTextsTable.java, Apache 2.0).

В таблице AOSP для каждого языка (TEXTS_ru, TEXTS_en, ...) строки вида
    /* morekeys_a */ "\\u00E0,\\u00E1,..."
- это буквы, которые клавиатура Android показывает по долгому нажатию на «a». Берём только записи
для букв (morekeys_<латинская буква> и morekeys_cyrillic_*), без служебной разметки «!text/», «!fixedColumnOrder!».

Порядок в окошке:
- кириллица (своя буква языка, ради неё и держат): сначала дополнительные, они выбраны сразу, потом основная - [ё, е];
- латиница (чужие надстрочные знаки): сначала основная, выбрана сразу, потом варианты - [g, ǵ].

Запуск из папки Keytnos_iOS:
  python3 tools/build_alternates.py ThirdParty/AOSPKeyboardTexts/KeyboardTextsTable.java KeyboardExtension/Layout/KeyAlternates.swift
Работает на системном /usr/bin/python3 (3.9).
"""

from __future__ import annotations

import re
import sys

# Языки клавиатуры: код в KeyboardLanguage -> имя таблицы в AOSP
LANGUAGES = {"ru": "TEXTS_ru", "en": "TEXTS_en"}

# Кириллические записи AOSP -> буква клавиши, к которой они относятся
CYRILLIC_KEYS = {
    "morekeys_cyrillic_ie": "е",
    "morekeys_cyrillic_soft_sign": "ь",
    "morekeys_cyrillic_u": "у",
    "morekeys_cyrillic_ka": "к",
    "morekeys_cyrillic_en": "н",
    "morekeys_cyrillic_ghe": "г",
    "morekeys_cyrillic_o": "о",
    "morekeys_cyrillic_i": "и",
    "morekeys_cyrillic_a": "а",
}

ENTRY_RE = re.compile(r'/\*\s*(\w+)\s*\*/\s*"((?:[^"\\]|\\.)*)"')


def decode(value: str) -> str:
    return re.sub(r"\\u([0-9A-Fa-f]{4})", lambda m: chr(int(m.group(1), 16)), value)


def table_entries(source: str, table: str) -> dict:
    start = source.find(f"private static final String[] {table} = {{")
    if start < 0:
        raise SystemExit(f"нет таблицы {table}")
    end = source.find("\n    };", start)
    entries = {}
    for name, value in ENTRY_RE.findall(source[start:end]):
        entries[name] = decode(value)
    return entries


def alternates_for(entries: dict) -> dict:
    result = {}
    for name, value in entries.items():
        if "!" in value or not value:
            continue  # ссылки на другие тексты и разметка AOSP - не буквы
        options = [v for v in value.split(",") if v]
        latin = re.fullmatch(r"morekeys_([a-z])", name)
        if latin:
            base = latin.group(1)
            result[base] = ([base] + options, 0)
        elif name in CYRILLIC_KEYS:
            base = CYRILLIC_KEYS[name]
            result[base] = (options + [base], 0)
    return result


def swift_string(s: str) -> str:
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    source = open(sys.argv[1], encoding="utf-8").read()
    lines = [
        "// Создан tools/build_alternates.py из AOSP LatinIME KeyboardTextsTable.java",
        "// (ThirdParty/AOSPKeyboardTexts, Apache License 2.0). Руками не править - перегенерировать.",
        "",
        "/// Буквы по долгому нажатию: варианты в порядке показа и какой выбран сразу.",
        "struct KeyAlternatives {",
        "    let options: [String]",
        "    let selected: Int",
        "}",
        "",
        "enum KeyAlternatesTable {",
        "    /// Код языка (KeyboardLanguage.rawValue) -> буква клавиши -> варианты.",
        "    static let table: [String: [String: KeyAlternatives]] = [",
    ]
    for code, table in LANGUAGES.items():
        alternates = alternates_for(table_entries(source, table))
        lines.append(f"        {swift_string(code)}: [")
        for base in sorted(alternates):
            options, selected = alternates[base]
            items = ", ".join(swift_string(o) for o in options)
            lines.append(f"            {swift_string(base)}: KeyAlternatives(options: [{items}], selected: {selected}),")
        lines.append("        ],")
    lines += ["    ]", "}", ""]
    with open(sys.argv[2], "w", encoding="utf-8") as f:
        f.write("\n".join(lines))
    print(f"{sys.argv[2]}: " + ", ".join(
        f"{code} {len(alternates_for(table_entries(source, t)))}" for code, t in LANGUAGES.items()), file=sys.stderr)


if __name__ == "__main__":
    main()
