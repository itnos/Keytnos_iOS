#!/bin/bash
# Копирует исходники движка FUTO Swipe (gitlab.futo.org/keyboard/swipe-library, C++) в эту папку:
# include/, src/, LICENSE и include/generated/scoring.json (его в FUTO делает CMake из models/scoring.json).
# Xcode собирает их прямо в расширение клавиатуры, ExecuTorch приходит пакетом SPM (Packages/ExecuTorchApple).
# Лицензия движка GPL-3.0-or-later. Исходники в git лежат как есть, без правок: менять их только через новый коммит FUTO.
# Коммит тот, что проверен сборкой под iPhone 04.12.2026; после него в master FUTO до e8ade0e
# только CI и параметр JNI, src/ и include/ не менялись.
# Запуск: ThirdParty/FutoSwipe/fetch.sh (из любой папки). Нужен git и сеть.
# Полный git clone с gitlab.futo.org 04.12.2026 висел, поэтому берётся только нужный коммит (--depth 1);
# если официальный сервер полминуты почти ничего не отдаёт - тот же коммит с зеркала на GitHub.
set -euo pipefail
COMMIT=1b13f2c85d6b347f6ea3fbc4b3aaf01fce42429a
REPOS=(https://gitlab.futo.org/keyboard/swipe-library.git https://github.com/ungarn/futo-swipe-library.git)
HERE="$(cd "$(dirname "$0")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
git init --quiet "$TMP/swipe"
for repo in "${REPOS[@]}"; do
  if git -C "$TMP/swipe" -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=30 \
       fetch --quiet --depth 1 "$repo" "$COMMIT"; then
    echo "Источник: $repo"; break
  fi
done
git -C "$TMP/swipe" checkout --quiet FETCH_HEAD
rm -rf "$HERE/include" "$HERE/src"
cp -R "$TMP/swipe/include" "$TMP/swipe/src" "$HERE/"
cp "$TMP/swipe/LICENSE" "$HERE/LICENSE"
# Как make_includable() в CMakeLists.txt FUTO: файл становится сырой строкой C++ для engine.cpp
mkdir -p "$HERE/include/generated"
{ printf 'R"for_c++_include(\n'; cat "$TMP/swipe/models/scoring.json"; printf ')for_c++_include"'; } > "$HERE/include/generated/scoring.json"
echo "$COMMIT" > "$HERE/COMMIT"
echo "FUTO Swipe $COMMIT:"; ls "$HERE/src"
