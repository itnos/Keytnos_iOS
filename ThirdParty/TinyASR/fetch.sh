#!/bin/bash
# Собирает библиотеку распознавания речи tinyasr (Rust, C API) для голосового ввода. Исходники берутся из нашей копии
# github.com/itnos/tinyasr (форк github.com/dkaraush/tinyasr), если её нет - из исходного репозитория. Результат:
# lib/iphoneos/libtinyasr.a (iPhone), lib/iphonesimulator/libtinyasr.a (симулятор на Apple Silicon),
# include/tinyasr.h, LICENSE и COMMIT; include/module.modulemap (модуль CTinyASR для Swift) пишет сам скрипт.
# Библиотеки (около 21 МБ каждая) в git не лежат (.gitignore): после клонирования проекта запустить этот скрипт.
# Расширение линкует библиотеку своей платформы (OTHER_LDFLAGS) и видит модуль через SWIFT_INCLUDE_PATHS.
# Лицензия tinyasr и её моделей GPL-3.0-or-later, как у движка FUTO Swipe: исходники клавиатуры открыты.
# Модели в сборку не входят: клавиатура качает их при первом включении голоса (Shared/VoiceModel.swift) из релиза
# voice-model-<7 знаков COMMIT> репозитория Keytnos_iOS - там копия моделей с того же коммита. Формат файла модели
# привязан к версии библиотеки: COMMIT менять только вместе с VoiceModel.swift и новым релизом с моделями
# (форк itnos/tinyasr перед этим обновить кнопкой Sync fork на GitHub).
# Нужны git, сеть и Rust: brew install rustup; rustup default stable; rustup target add aarch64-apple-ios aarch64-apple-ios-sim
# Запуск: ThirdParty/TinyASR/fetch.sh (из любой папки).
set -euo pipefail
COMMIT=074a32767c4e9a1088355399156372b38ee09354
HERE="$(cd "$(dirname "$0")" && pwd)"
export PATH="/opt/homebrew/opt/rustup/bin:$HOME/.cargo/bin:$PATH"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
git init --quiet "$TMP/tinyasr"
git -C "$TMP/tinyasr" fetch --quiet --depth 1 https://github.com/itnos/tinyasr.git "$COMMIT" \
  || git -C "$TMP/tinyasr" fetch --quiet --depth 1 https://github.com/dkaraush/tinyasr.git "$COMMIT"
git -C "$TMP/tinyasr" checkout --quiet FETCH_HEAD
export IPHONEOS_DEPLOYMENT_TARGET=17.0
for pair in aarch64-apple-ios:iphoneos aarch64-apple-ios-sim:iphonesimulator; do
  target=${pair%%:*}; platform=${pair##*:}
  cargo build --quiet --manifest-path "$TMP/tinyasr/Cargo.toml" --release --features c-api --target "$target"
  mkdir -p "$HERE/lib/$platform"
  cp "$TMP/tinyasr/target/$target/release/libtinyasr.a" "$HERE/lib/$platform/"
done
mkdir -p "$HERE/include"
cp "$TMP/tinyasr/include/tinyasr.h" "$HERE/include/"
cp "$TMP/tinyasr/LICENSE" "$HERE/LICENSE"
cat > "$HERE/include/module.modulemap" <<'MAP'
// Модуль для Swift: import CTinyASR (KeyboardExtension/Voice/VoiceEngine.swift). Пишет ThirdParty/TinyASR/fetch.sh.
module CTinyASR {
    header "tinyasr.h"
    export *
}
MAP
echo "$COMMIT" > "$HERE/COMMIT"
echo "tinyasr $COMMIT:"; ls -la "$HERE"/lib/*/libtinyasr.a
