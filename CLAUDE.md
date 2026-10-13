# CLAUDE.md — 截字（ZhOCR）

macOS 選單列 OCR 小工具，Swift Package，無 Xcode 專案檔。

## 指令

- 測試：`swift test`（swift-testing，不是 XCTest；這台只有 Command Line Tools）
- 打包：`./scripts/build-app.sh` → `build/截字.app`
- 不開 UI 驗證辨識：`build/截字.app/Contents/MacOS/ZhOCR --file <圖片>`

## 結構

- `OCRCore`：純邏輯，所有排版規則都在 `TextAssembler`，改規則先加測試
- `ZhOCR`：AppKit 選單列 App，截圖借用系統 `/usr/sbin/screencapture -i`

## 注意

- 只支援 macOS（Vision、Carbon、ScreenCaptureKit 權限），沒有 Windows 版
- ad-hoc 簽章每次打包都會變，螢幕錄製權限可能要重新授權
- 設計依據與 Shottr 的差異記在 `docs/shottr-ocr-analysis.md`；不要複製 Shottr 的程式碼，只參考行為
