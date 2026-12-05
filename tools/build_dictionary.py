#!/usr/bin/env python3
"""Собирает словарь клавиатуры: из текстового списка слов AOSP (.combined или .combined.gz)
делает бинарное дерево букв (.trie), которое расширение открывает через mmap.

Зачем свой формат. Встроенное дерево FUTO Swipe (swipe_decoder::Trie) держит 48 ссылок
на детей в каждом узле, около 210 байт на узел. Русский словарь AOSP даёт сотни тысяч
узлов, это больше сотни мегабайт - больше лимита памяти расширения клавиатуры.
Здесь узел занимает 12 байт и лежит в файле, а не в куче: страницы файла чистые
и в расход памяти расширения не идут.

Путь по дереву - «буквенная форма» слова: строчные буквы раскладки, ё -> е, ъ -> ь,
буквы с надстрочными знаками -> основная буква (café -> cafe), без дефисов, апострофов
и прочих знаков. Так «всё» и «все» лежат в одном узле, а жест по «е» находит слова с «ё».
В узле хранятся все написания слова по убыванию частоты: первое движок отдаёт как слово,
остальные клавиатура показывает в подсказках.

Формат (little-endian), версия 1:
  0   8 байт  "KBTRIE01"
  8   u32     число узлов
  12  u32     размер блока строк
  16  u32     длина алфавита в байтах UTF-8
  20  u32     число слов (узлов со словом)
  24  u32     смещение узлов
  28  u32     смещение строк
  32  алфавит UTF-8, дополнен нулями до кратного 4
  узлы, по 12 байт:
      u32 first_child  индекс первого ребёнка, дети идут подряд (нумерация в ширину)
      u32 surfaces     смещение написаний в блоке строк или 0xFFFFFFFF, если узел не слово
      u8  child_count
      u8  char_idx     индекс буквы в алфавите (у корня 0xFF)
      u8  depth        длина буквенной формы
      u8  freq         частота 0..255 из f= словаря
  строки: написания одного слова через '\\0', список кончается вторым '\\0'
Узел 0 - корень.

Запуск (так же зовёт фаза «Словари» в Keyboard.xcodeproj):
  python3 tools/build_dictionary.py ThirdParty/AOSPDictionary/ru_wordlist.combined.gz ru_aosp.trie
  python3 tools/build_dictionary.py ThirdParty/AOSPDictionary/en_US_wordlist.combined.gz en_aosp.trie --alphabet en
Работает на системном /usr/bin/python3 (3.9), им же пользуется сборка в Xcode.
"""

from __future__ import annotations

import argparse
import gzip
import re
import struct
import sys
import unicodedata
from collections import deque

# Буквы раскладок в порядке индексов движка: русская - как раскладка "East Slavic" из FUTO Swipe
# (models/layouts/ru_east_slavic.json), английская - как en_qwerty (по алфавиту).
ALPHABETS = {
    "ru": "абвгдежзийклмнопрстуфхцчшщыьэюя",
    "en": "abcdefghijklmnopqrstuvwxyz",
}
FOLD = {"ё": "е", "ъ": "ь"}
MAGIC = b"KBTRIE01"
NO_WORD = 0xFFFFFFFF
LINE_RE = re.compile(r"^\s*word=([^,]+),(.*)$")


def fold_letter(ch: str, letters: set) -> str | None:
    """Буква раскладки для символа слова: сама буква, замена из FOLD или буква без надстрочного знака."""
    if ch in letters:
        return ch
    if FOLD.get(ch) in letters:
        return FOLD[ch]
    base = unicodedata.normalize("NFD", ch)[0]
    return base if base in letters else None


def alpha_form(word: str, letters: set) -> str | None:
    """Буквенная форма слова или None, если в слове есть буквы не из раскладки."""
    out = []
    for ch in word.lower():
        folded = fold_letter(ch, letters)
        if folded is not None:
            out.append(folded)
        elif ch.isalpha():
            return None
        # дефис, апостроф и прочие знаки в путь не входят
    return "".join(out) or None


def read_words(path: str):
    opener = gzip.open if path.endswith(".gz") else open
    with opener(path, "rt", encoding="utf-8") as f:
        for line in f:
            m = LINE_RE.match(line)
            if not m:
                continue  # шапка dictionary=, строки shortcut= и пустые
            word, rest = m.group(1), m.group(2)
            attrs = dict(p.split("=", 1) for p in rest.split(",") if "=" in p)
            if attrs.get("not_a_word") == "true":
                continue  # заготовки автозамены AOSP вроде «втечение» -> «в течение»
            try:
                freq = int(attrs.get("f", "0"))
            except ValueError:
                continue
            yield word, max(0, min(255, freq))


def build(words, alphabet: str):
    letters = set(alphabet)
    index = {ch: i for i, ch in enumerate(alphabet)}
    # узел: [дети {char_idx: узел}, написания {слово: частота}]
    root = [{}, None]
    total = skipped = 0
    for word, freq in words:
        total += 1
        alpha = alpha_form(word, letters)
        if alpha is None or len(alpha) > 255:
            skipped += 1
            continue
        node = root
        for ch in alpha:
            node = node[0].setdefault(index[ch], [{}, None])
        if node[1] is None:
            node[1] = {}
        if freq > node[1].get(word, -1):
            node[1][word] = freq

    # нумерация в ширину: дети каждого узла получают соседние номера
    order = [root]
    meta = {id(root): (0xFF, 0)}  # char_idx, depth
    first_child = []
    queue = deque([root])
    next_index = 1
    while queue:
        node = queue.popleft()
        kids = sorted(node[0].items())
        first_child.append(next_index if kids else 0)
        _, depth = meta[id(node)]
        for ci, kid in kids:
            meta[id(kid)] = (ci, depth + 1)
            order.append(kid)
            queue.append(kid)
        next_index += len(kids)

    strings = bytearray()
    nodes = bytearray()
    word_count = 0
    for i, node in enumerate(order):
        ci, depth = meta[id(node)]
        surfaces = NO_WORD
        freq = 0
        if node[1]:
            word_count += 1
            ranked = sorted(node[1].items(), key=lambda kv: (-kv[1], kv[0] != kv[0].lower(), kv[0]))
            freq = ranked[0][1]
            surfaces = len(strings)
            for surface, _ in ranked:
                strings += surface.encode("utf-8") + b"\0"
            strings += b"\0"
        nodes += struct.pack("<IIBBBB", first_child[i], surfaces, len(node[0]), ci, depth, freq)

    alpha_bytes = alphabet.encode("utf-8")
    alpha_bytes += b"\0" * (-len(alpha_bytes) % 4)
    nodes_offset = 32 + len(alpha_bytes)
    strings_offset = nodes_offset + len(nodes)
    header = MAGIC + struct.pack(
        "<IIIIII", len(order), len(strings), len(alphabet.encode("utf-8")),
        word_count, nodes_offset, strings_offset)
    blob = header + alpha_bytes + nodes + strings
    return blob, {"lines": total, "skipped": skipped, "nodes": len(order),
                  "words": word_count, "bytes": len(blob)}


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("source", help="список слов AOSP .combined или .combined.gz")
    ap.add_argument("output", help="куда записать .trie")
    ap.add_argument("--alphabet", default="ru",
                    help="ru, en или сами буквы раскладки в порядке индексов движка")
    args = ap.parse_args()
    alphabet = ALPHABETS.get(args.alphabet, args.alphabet)
    blob, stats = build(read_words(args.source), alphabet)
    with open(args.output, "wb") as f:
        f.write(blob)
    print("dictionary: {lines} слов в файле, пропущено {skipped}, "
          "в дереве {words} слов и {nodes} узлов, {bytes} байт".format(**stats), file=sys.stderr)


if __name__ == "__main__":
    main()
