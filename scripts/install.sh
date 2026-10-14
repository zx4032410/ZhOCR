#!/bin/zsh
# 打包並安裝到 /Applications（固定位置，螢幕錄製權限與自動啟動才不會亂掉）
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build-app.sh
pkill -x ZhOCR 2>/dev/null || true
rm -rf "/Applications/截字.app"
cp -R "build/截字.app" /Applications/
open "/Applications/截字.app"
echo "已安裝並啟動：/Applications/截字.app"
