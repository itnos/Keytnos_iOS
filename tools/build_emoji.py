#!/usr/bin/env python3
"""Делает emoji.tsv - смайлики для панели клавиатуры: порядок, разделы, версия Emoji и слова для поиска -
из данных Unicode (ThirdParty/UnicodeEmoji, лицензия Unicode v3):
- emoji-test.txt (Emoji 17.0) - все смайлики в порядке CLDR, который Unicode советует для клавиатур, с группами;
- annotations/{ru,en}.xml и annotationsDerived/{ru,en}.xml из CLDR - название (tts) и ключевые слова.

Берутся только полные формы (fully-qualified) без оттенков кожи: в сетке жёлтый вариант, как у iOS.
Компоненты (оттенки, волосы) не берутся. Семьи из мужчин, женщин, мальчиков
и девочек (👨‍👩‍👦 и ещё 24) тоже не берутся: с iOS 17.4 Apple рисует их одинаковыми синими силуэтами и убрала
из своей клавиатуры, оставив 👪 и семьи из взрослых и детей (🧑‍🧑‍🧒); в панели они выглядели плитками.

Разделы - как во вкладках системной клавиатуры iOS:
смайлы и люди (две группы Unicode вместе), животные, еда, спорт, транспорт, предметы, символы, флаги.
Порядок внутри раздела - как в emoji-test.txt.

Строка файла: смайлик, номер раздела (0-7), версия Emoji (15.1 и т.п.), слова названия, ключевые слова.
Слова - строчные, «ё» как «е», через пробел; русские и английские вместе. Клавиатура по версии прячет
смайлики, которых нет в шрифте её iOS (EmojiCatalog.swift).

Запуск (из папки Keytnos_iOS, так же вызывает фаза сборки расширения «Смайлики: emoji.tsv»):
  python3 tools/build_emoji.py ThirdParty/UnicodeEmoji <путь>/emoji.tsv
Работает на системном /usr/bin/python3 (3.9).
"""

from __future__ import annotations

import os
import re
import sys
import xml.etree.ElementTree as ET

# Группы Unicode -> раздел панели
SECTIONS = {
    "Smileys & Emotion": 0,
    "People & Body": 0,
    "Animals & Nature": 1,
    "Food & Drink": 2,
    "Activities": 3,
    "Travel & Places": 4,
    "Objects": 5,
    "Symbols": 6,
    "Flags": 7,
}
SKIN_TONES = {0x1F3FB, 0x1F3FC, 0x1F3FD, 0x1F3FE, 0x1F3FF}
# мужчина, женщина, мальчик, девочка: семьи только из них iOS в клавиатуре не показывает
FAMILY_MEMBERS = {0x1F468, 0x1F469, 0x1F466, 0x1F467}
ZWJ = 0x200D
LINE_RE = re.compile(r"^([0-9A-F ]+?)\s*;\s*([a-z-]+)\s*#\s*\S+\s+E(\d+\.\d+)\s")
WORD_RE = re.compile(r"[^\W_]+", re.UNICODE)


def words(text: str) -> list:
    """Слова для поиска: строчные, «ё» -> «е», только буквы и цифры."""
    result = []
    for word in WORD_RE.findall(text.lower().replace("ё", "е")):
        if word not in result:
            result.append(word)
    return result


def load_annotations(folder: str, language: str) -> dict:
    """Смайлик без FE0F -> (название, ключевые слова) из annotations и annotationsDerived."""
    table = {}
    for sub in ("annotations", "annotationsDerived"):
        path = os.path.join(folder, sub, f"{language}.xml")
        for node in ET.parse(path).getroot().iter("annotation"):
            cp = node.get("cp")
            text = (node.text or "").strip()
            if not cp or not text or text == "↑↑↑":
                continue
            name, keywords = table.get(cp, ("", ""))
            if node.get("type") == "tts":
                name = text
            else:
                keywords = text
            table[cp] = (name, keywords)
    return table


def main() -> None:
    if len(sys.argv) != 3:
        raise SystemExit("usage: build_emoji.py ThirdParty/UnicodeEmoji emoji.tsv")
    source, output = sys.argv[1], sys.argv[2]
    annotations = {lang: load_annotations(os.path.join(source, "cldr"), lang) for lang in ("ru", "en")}
    lines = []
    missing = []
    section = None
    with open(os.path.join(source, "emoji-test.txt"), encoding="utf-8") as f:
        for raw in f:
            if raw.startswith("# group:"):
                section = SECTIONS.get(raw.split(":", 1)[1].strip())
                continue
            match = LINE_RE.match(raw)
            if not match or section is None or match.group(2) != "fully-qualified":
                continue
            codes = [int(c, 16) for c in match.group(1).split()]
            if SKIN_TONES.intersection(codes):
                continue
            people = [c for c in codes if c != ZWJ]
            if len(people) > 1 and ZWJ in codes and all(c in FAMILY_MEMBERS for c in people):
                continue
            emoji = "".join(map(chr, codes))
            key = emoji.replace("️", "")
            name_words, keyword_words = [], []
            for lang in ("ru", "en"):
                name, keywords = annotations[lang].get(key, ("", ""))
                if not name:
                    missing.append(f"{lang} {emoji}")
                for w in words(name):
                    if w not in name_words:
                        name_words.append(w)
                for w in words(keywords.replace("|", " ")):
                    if w not in name_words and w not in keyword_words:
                        keyword_words.append(w)
            lines.append(f"{emoji}\t{section}\t{match.group(3)}\t{' '.join(name_words)}\t{' '.join(keyword_words)}\n")
    # разделы по порядку панели, внутри - порядок emoji-test.txt (сортировка устойчивая)
    lines.sort(key=lambda line: int(line.split("\t")[1]))
    if missing:
        print(f"build_emoji: нет названия у {len(missing)}: {' '.join(missing[:20])}", file=sys.stderr)
    tmp = output + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write("# Смайлики для панели клавиатуры: tools/build_emoji.py из ThirdParty/UnicodeEmoji (Unicode License v3)\n")
        f.writelines(lines)
    os.replace(tmp, output)


if __name__ == "__main__":
    main()
