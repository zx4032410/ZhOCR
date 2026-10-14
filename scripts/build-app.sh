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
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns" # 圖示由 scripts/make-icon.sh 產生

# 有本機憑證就用它簽（scripts/create-signing-cert.sh 建立），螢幕錄製權限不會因重新打包而失效；
# 沒有就退回 ad-hoc，每次打包後要重新授權。
IDENTITY="ZhOCR Local Signing"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
    codesign --force --sign "$IDENTITY" "$APP"
else
    echo "提醒：找不到「$IDENTITY」憑證，改用 ad-hoc 簽章（先跑 scripts/create-signing-cert.sh 可避免重複授權）"
    codesign --force --sign - "$APP"
fi

echo "完成：$APP"
