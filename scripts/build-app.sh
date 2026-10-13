#!/bin/zsh
# 編譯並打包成 build/截字.app（不需要 Xcode，只要 Command Line Tools）
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
BIN="$(swift build -c release --show-bin-path)/ZhOCR"
APP="build/截字.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ZhOCR"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# 本機自簽（ad-hoc）。注意：每次重新打包簽章都會變，
# macOS 可能會要求重新授權「螢幕錄製」。
codesign --force --sign - "$APP"

echo "完成：$APP"
