#!/bin/bash
# Скачивает модель-энкодер FUTO Swipe honorable_sturgeon (huggingface.co/futo-org/futo-swipe) в эту папку.
# Файлы лежат в git и попадают в расширение клавиатуры (синхронизированная папка в Keyboard.xcodeproj):
#   honorable_sturgeon.pte  - model_fp32.pte, 2,65 МБ, для любой раскладки и языка;
#   honorable_sturgeon.json - metadata.json модели; движок ищет его рядом как <имя модели>.json.
# Взята fp32, а не model_int8.pte (1 МБ): с fp32 работает и проверена библиотека FUTO (ExecuTorch 1.2),
# int8 требует ExecuTorch 1.5+, её ещё предстоит сравнить с fp32 на iPhone.
# Веса под FUTO Model Weights License 1.0 (LICENSE.md): можно и в коммерческом продукте, если пользователю
# видно «работает на технологии FUTO Swipe» (экран «О программе» в приложении). Уведомления не убирать.
# Ревизия репозитория закреплена; хеш fp32 совпадает с file_hashes в metadata.json.
set -euo pipefail
REV=0a9a44bbe4d5b8aa8d1ff579ffc40d4861ae2467
SHA256=725242bab5d14345e96ff214e8de2bfbc1f962c232d320df9c24cb82ffd1fbaf
BASE="https://huggingface.co/futo-org/futo-swipe/resolve/$REV"
HERE="$(cd "$(dirname "$0")" && pwd)"
curl -fsSL -o "$HERE/honorable_sturgeon.pte" "$BASE/honorable_sturgeon/model_fp32.pte"
curl -fsSL -o "$HERE/honorable_sturgeon.json" "$BASE/honorable_sturgeon/metadata.json"
curl -fsSL -o "$HERE/LICENSE.md" "$BASE/LICENSE.md"
echo "$SHA256  $HERE/honorable_sturgeon.pte" | shasum -a 256 -c -
