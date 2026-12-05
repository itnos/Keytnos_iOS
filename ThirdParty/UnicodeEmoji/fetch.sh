#!/bin/bash
# Скачивает данные Unicode для панели смайликов (Unicode License v3, LICENSE):
#   emoji-test.txt - все смайлики Emoji 17.0 в порядке CLDR (его Unicode советует для клавиатур), с группами и версиями;
#   cldr/annotations/{ru,en}.xml и cldr/annotationsDerived/{ru,en}.xml - названия и ключевые слова смайликов
#   из CLDR 49 (для поиска в панели). Derived - составные смайлики: флаги, клавиши с цифрами, семьи, профессии.
# Из них tools/build_emoji.py делает KeyboardExtension/Emoji/emoji.tsv. После этого скрипта запустить заново:
#   python3 tools/build_emoji.py ThirdParty/UnicodeEmoji KeyboardExtension/Emoji/emoji.tsv
# Emoji 17.0 - последняя версия в шрифте iOS 26.4 (март 2026); смайлики новее iOS показала бы двумя значками,
# поэтому новую версию Emoji брать, когда она появится в iOS (и добавить её в EmojiCatalog.supportedVersion).
set -euo pipefail
EMOJI=17.0.0
CLDR=96e54b273d2da4ec6fbad350ba19ff23fa24a588  # тег release-49 (21.10.2026)
HERE="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$HERE/cldr/annotations" "$HERE/cldr/annotationsDerived"
curl -fsSL "https://www.unicode.org/Public/$EMOJI/emoji/emoji-test.txt" -o "$HERE/emoji-test.txt"
curl -fsSL "https://www.unicode.org/license.txt" -o "$HERE/LICENSE"
for dir in annotations annotationsDerived; do
  for lang in ru en; do
    curl -fsSL "https://raw.githubusercontent.com/unicode-org/cldr/$CLDR/common/$dir/$lang.xml" -o "$HERE/cldr/$dir/$lang.xml"
  done
done
shasum -a 256 -c - <<EOF
1d8a944f88d7952f7ef7c5167fef3c67995bcae24543949710231b03a201acda  $HERE/emoji-test.txt
4567afe74b0b65a1f07ce259867cd9b4b30901d56b8464be5d748873f97e792c  $HERE/cldr/annotations/ru.xml
14d0e9bb5003c085250df4ac7bd7ba1e26d92e74174d7a3a2f42dc16e07fb155  $HERE/cldr/annotations/en.xml
509fc079decc3ae19a0fbdd7426d5cdd8dfc3d3038dc473115882f052b23f5f3  $HERE/cldr/annotationsDerived/ru.xml
a4a6c1a4c341d94179cb116623c5f44c47400a5bc55da483423ef7430ecf622e  $HERE/cldr/annotationsDerived/en.xml
EOF
