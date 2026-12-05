#!/bin/bash
# Скачивает списки слов AOSP LatinIME (Apache License 2.0, NOTICE):
#   ru_wordlist.combined.gz    - 220 492 русских слова с частотами 0..255 (f=), имена собственные с большой буквы, ё и ъ как есть;
#   en_US_wordlist.combined.gz - 160 668 английских слов (американский вариант), с апострофами и надстрочными знаками.
# Из них при сборке расширения tools/build_dictionary.py делает ru_aosp.trie и en_aosp.trie (фаза
# «Словари: ru_aosp.trie, en_aosp.trie» в Keyboard.xcodeproj); сами .trie в git не лежат.
# Коммит LatinIME закреплён, файлы на нём совпали по sha256 с main на 04.12.2026.
set -euo pipefail
COMMIT=127336e9f29d69607eab55982324b210279ae8c5
BASE="https://android.googlesource.com/platform/packages/inputmethods/LatinIME/+/$COMMIT"
HERE="$(cd "$(dirname "$0")" && pwd)"
# gitiles отдаёт файлы в base64 при ?format=TEXT
fetch() { curl -fsSL "$BASE/$1?format=TEXT" | base64 -d > "$HERE/$2"; }
fetch dictionaries/ru_wordlist.combined.gz ru_wordlist.combined.gz
fetch dictionaries/en_US_wordlist.combined.gz en_US_wordlist.combined.gz
fetch NOTICE NOTICE
shasum -a 256 -c - <<EOF
8ef73a234018d23f5ca9ccc6cb65adecfd5667e87a8b6c6f1ed13ab86abad16e  $HERE/ru_wordlist.combined.gz
0f78dd455b532be169a23f233227b811fabced4b5bd7fc9c40cc05839793bcbd  $HERE/en_US_wordlist.combined.gz
EOF
