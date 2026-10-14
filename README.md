# 截字（ZhOCR）

macOS 選單列小工具，取代 Shottr 最常用的兩個功能：區域截圖、文字辨識（OCR）。
針對繁體中文排版調整過，靈感來自拆解 Shottr 的 OCR（見 [docs/shottr-ocr-analysis.md](docs/shottr-ocr-analysis.md)）。

## 功能

- **⌃1 區域截圖**：框選範圍（按空白鍵可改選視窗），自動複製到剪貼簿，右下角跳出預覽小視窗，可再按「複製／儲存／OCR」（存檔預設在「下載」，可在選單換資料夾）
- **⌘O 文字辨識**：框選範圍 → 文字自動複製
- 中文接行不插空白，英文接行自動補空白，英文斷字自動接回
- 自動判斷段落（行距、縮排、句末標點）
- 標點依前後文校正全形／半形
- 框到 QR Code 時直接複製內容
- 完全在本機辨識（蘋果 Vision），不連網

## 安裝

需求：macOS 14 以上、Xcode Command Line Tools（不需要完整 Xcode）。

```bash
./scripts/create-signing-cert.sh   # 第一次：建立本機簽章憑證
./scripts/install.sh
```

會打包並安裝到 `/Applications/截字.app`，然後啟動。

1. 先結束 Shottr（或關掉它的快捷鍵），否則 ⌃1、⌘O 會被它搶走，截字會跳出「快捷鍵被佔用」。
2. 第一次執行會要求「螢幕錄製」權限：到「系統設定 › 隱私權與安全性 › 螢幕與系統錄音」打開「截字」，再重新開啟 App。
3. 第一次存檔時，macOS 會詢問能否存取「下載」資料夾，按允許。
4. 想開機自動啟動：選單列圖示 › 登入時自動啟動。

> ⌘O 是全域快捷鍵，所有 App 裡的「打開檔案」（⌘O）都會變成文字辨識。

> 有跑過 `create-signing-cert.sh` 的話，之後重新打包不用重新授權；沒跑的話每次打包後都要再授權一次。

## 命令列測試

不開 UI，直接辨識一張圖片：

```bash
build/截字.app/Contents/MacOS/ZhOCR --file 圖片.png
```

選項：`--keep-lines` 保留原換行、`--raw-punct` 不校正標點、`--hans` 簡體優先。

## 開發

```bash
./scripts/test.sh   # 排版邏輯的單元測試
```

- `Sources/OCRCore/`：Vision 呼叫（`OCREngine`）與中文排版（`TextAssembler`），不依賴 UI
- `Sources/ZhOCR/`：選單列 App、快捷鍵、截圖存檔、命令列模式
