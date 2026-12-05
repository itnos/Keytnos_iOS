#!/bin/bash
# Скачивает KeyboardTextsTable.java из AOSP LatinIME (Apache License 2.0, NOTICE) - таблицу «дополнительных букв»
# по языкам (morekeys_a: à,á,â...; morekeys_cyrillic_ie: ё и т.д.), которые клавиатура Android показывает
# по долгому нажатию. Из неё tools/build_alternates.py делает KeyboardExtension/Layout/KeyAlternates.swift.
# Коммит тот же, что у словарей (ThirdParty/AOSPDictionary/fetch.sh).
set -euo pipefail
COMMIT=127336e9f29d69607eab55982324b210279ae8c5
SHA256=c423485e756a6045571034347c57d90d18366c7f6ccedf815a8cb4caa79966b0
BASE="https://android.googlesource.com/platform/packages/inputmethods/LatinIME/+/$COMMIT"
HERE="$(cd "$(dirname "$0")" && pwd)"
# gitiles отдаёт файлы в base64 при ?format=TEXT
curl -fsSL "$BASE/java/src/com/android/inputmethod/keyboard/internal/KeyboardTextsTable.java?format=TEXT" | base64 -d > "$HERE/KeyboardTextsTable.java"
curl -fsSL "$BASE/NOTICE?format=TEXT" | base64 -d > "$HERE/NOTICE"
echo "$SHA256  $HERE/KeyboardTextsTable.java" | shasum -a 256 -c -
