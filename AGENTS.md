# 截字（ZhOCR）

macOS 選單列小工具，用來**完全取代 Shottr**。Swift Package，無 Xcode 專案檔。

## 使用者與需求（2026-10-14 確認）

- 使用者 Kai：台灣的產品經理，非工程背景；解釋請用繁體中文和生活比喻
- 只用 Shottr 的兩個功能，截字只做這兩件事：
  - **⌃1 區域截圖** → 預覽小視窗出現在框選結束的角落外側（放不下就翻到另一側），下方只要「複製／儲存／OCR」三顆按鈕（⌘C／⌘S／⌘T，Esc 關閉）。截完自動複製；自動存檔預設關閉，按「儲存」存到「下載」資料夾；存檔預設縮成 1x（剪貼簿維持原解析度）
  - **⌘O 文字辨識** → 框選 → 文字進剪貼簿，畫面上方 Toast 顯示字數。框到條碼時條碼優先：書背 ISBN（EAN-13 開頭 978／979）只複製 ISBN 數字，也讀 QR 與一般商品條碼
- 不需要：釘選、上傳、捲動截圖
- **截圖標註**（2026-12-01 加入）：預覽視窗第四顆按鈕「標註」（⌘E）開編輯視窗，箭頭／方框／文字／螢光筆／馬賽克。複製／儲存用標註後的圖，OCR 與 AI 對話看原圖。設計決定在 `docs/annotation.md`
- **截圖 AI 對話**（2026-10-29 加入）：預覽視窗下方常駐對話框，對截圖提問／翻譯。模型來源 Apple 本機（預設）／Apple 雲端（透過捷徑）／OpenAI 相容。所有設計決定與理由在 `docs/ai-chat.md`，改之前先看
- 回饋一律用 App 內 `Toast`／預覽視窗上的提示，不用系統通知（ad-hoc 時代通知完全沒顯示）

## 現況

- v0.1.0 已安裝在 `/Applications/截字.app`，使用者日常在用；單元測試涵蓋排版、條碼、辨識語言、AI 對話提示與 Markdown、標註幾何與合成
- 可能的下一步（使用者還沒要求，別主動做）：中英之間自動加空白、簡轉繁、自訂快捷鍵、拖曳預覽圖到其他 App

## 指令

- 測試：`./scripts/test.sh`（swift-testing，不是 XCTest）。不要直接 `swift test`：只有 Command Line Tools 時常報 `TestingMacros plugin not found`，腳本會補上外掛路徑
- 用 App 實際流程重現 ⌘O：`.build/debug/ZhOCR --simulate-ocr <圖片>`，結果看 `~/Library/Caches/local.kai.ZhOCR/last-ocr.{png,txt}`
- 看設定視窗版面：`.build/debug/ZhOCR --render-settings <輸出.png> [-settingsPane capture|ocr|chat|general]`（左側欄＋右側頁面；離屏畫的圖沒有側欄毛玻璃，以實機為準）
- 看標註編輯視窗：`.build/debug/ZhOCR --render-annotator <圖片> <輸出.png> [--scale 2]`（五種工具各放一個示範，另存合成後的 `<輸出>.result.png`）
- 看預覽視窗版面：`.build/debug/ZhOCR --render-preview <圖片> <輸出.png> [--demo-chat]`（加 `--demo-chat` 放一段假對話）
- 測試 AI 連線（同設定視窗的「測試連線」）：`.build/debug/ZhOCR --test-connection [--backend …]`。debug 執行檔讀得到安裝版存在鑰匙圈的 API Key，會真的打到使用者設定的服務
- 不開 UI 問 AI：`.build/debug/ZhOCR --ask <圖片> <問題> [--then <追問>]… [--backend appleLocal|appleShortcut|openAICompatible]`。debug 執行檔的設定在 `defaults` 網域 `ZhOCR`（不是安裝版的 `local.kai.ZhOCR`），測完記得 `defaults delete ZhOCR`
- 打包：`./scripts/build-app.sh` → `build/截字.app`；安裝：`./scripts/install.sh` → `/Applications/截字.app`（會結束舊版並重開；改完程式要讓使用者實測就跑這個）
- 圖示：`./scripts/make-icon.sh` 依 `scripts/make-icon.swift` 重畫 `Resources/AppIcon.icns`（選單列的 text.viewfinder 放大＋藍紫漸層）
- 不開 UI 驗證辨識：`build/截字.app/Contents/MacOS/ZhOCR --file <圖片> [--lang chinese|japanese|korean|auto]`

## 結構

- `OCRCore`：純邏輯，所有排版規則都在 `TextAssembler`，改規則先加測試
- `ZhOCR`：AppKit 選單列 App，截圖借用系統 `/usr/sbin/screencapture -i`
  - `AppDelegate`：選單（只留截圖／OCR／打開存檔資料夾／設定…／結束）、截圖→預覽、OCR 流程
  - `SettingsWindow`：SwiftUI 設定視窗（⌘,），用 `@AppStorage` 跟 AppDelegate 共用同一組 UserDefaults 鍵
  - `PreviewPanel`：截圖預覽小視窗（不搶焦點的 NSPanel）
  - `AnnotationEditor`：標註編輯視窗與畫布；標註資料、幾何、合成的純邏輯在 `OCRCore/Annotation`
  - `Toast`：螢幕上方的短暫提示
  - `HotKey`：Carbon 全域快捷鍵
  - `ChatView`／`ChatController`／`ChatBackends`：AI 對話的畫面、單一預覽的對話狀態、三種模型來源與鑰匙圈；提示與 OpenAI 格式的純邏輯在 `OCRCore/ChatCore`

## 注意

- SwiftUI 不能用 `@State`／`@Observable` 等巨集：只有 Command Line Tools 時找不到 SwiftUIMacros 外掛會編譯失敗，改用 `ObservableObject` + `@ObservedObject`

- Vision 只看語言清單的**第一個**語言：日文排第二對假名毫無幫助，中文排第一時韓文整段空白。設定視窗的「辨識語言」（預設中文）就是換第一順位；自動偵測讀得到中日韓，但中英混排會變差（iPhone→¡Phone），所以不當預設
- 中文模式（預設）會先用自動偵測讀一次，依讀出的字是韓文／假名／其他，改用韓文／日文／中文正式讀（`RecognitionLanguage.detect`），多花約 0.1 秒；新版程式第一次辨識要先準備模型，可能慢到十幾秒，之後就正常
- App 長時間開著時，系統可能清掉 `~/Library/Caches/local.kai.ZhOCR/com.apple.e5rt.e5bundlecache`（Vision 編好的模型），之後該程序每次辨識都報 `e5rtError 13`，重試沒用；`OCREngine.recognizeLines` 遇錯會改用 CPU 重跑並沿用到程序結束（第一次約慢 14 秒）。辨識錯誤會寫進 `last-ocr.txt`
- 多個開了自動偵測的 Vision 請求同時跑會卡死，所以 `RecognitionLanguageTests` 標成 `.serialized`
- 韓文不算 `TextAssembler.isCJK`：它像英文一樣用空白分詞、用半形標點
- 從暫存檔讀圖一律用 `loadImageIntoMemory`（完整解碼後才刪檔），CGImageSource 預設延遲解碼，提早刪檔會讓 OCR 拿到殘缺的圖
- 快捷鍵 ⌃1／⌘O 是使用者在 Shottr 的習慣按法，刻意沿用，不要改成別的；和 Shottr 同時執行會註冊失敗
- Apple 本機模型直接用 FoundationModels（macOS 27），不走 `fm serve`；Apple 雲端（PCC）第三方 App 要 Apple 核發權限，自簽憑證用不了，所以繞道捷徑（`shortcuts run`）
- 預覽面板是選單列 App 的視窗，沒有「編輯」選單：輸入框的 ⌘V／⌘X／⌘A／⌘Z 由 `PreviewPanel.performKeyEquivalent` 自己接；輸入框遇到注音選字（marked text）時 Enter／Esc 要交給輸入法
- 只支援 macOS（Vision、Carbon、ScreenCaptureKit 權限），沒有 Windows 版
- 用鑰匙圈裡的「ZhOCR Local Signing」自簽憑證簽名（`scripts/create-signing-cert.sh`），designated requirement 固定，重新打包不會讓螢幕錄製權限失效；沒有憑證時 build-app.sh 退回 ad-hoc
- 逆向工程用 REA MCP + Ghidra（brew 版 12.1.4）；Shottr 是 universal binary，要先 `lipo -thin arm64` 才能給 Ghidra 分析
- 設計依據與 Shottr 的差異記在 `docs/shottr-ocr-analysis.md`；不要複製 Shottr 的程式碼，只參考行為
