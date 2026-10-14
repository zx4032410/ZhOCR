#!/bin/zsh
# 跑單元測試。只裝 Command Line Tools 時，SwiftPM 有時找不到 swift-testing 的巨集外掛
# （TestingMacros plugin not found），所以明確指定外掛路徑。
set -euo pipefail
cd "$(dirname "$0")/.."
swift test -Xswiftc -plugin-path -Xswiftc "$(xcode-select -p)/usr/lib/swift/host/plugins/testing" "$@"
