# 截字（ZhOCR）

macOS 選單列小工具：按快捷鍵框選螢幕，辨識出的文字直接進剪貼簿。
針對繁體中文排版調整過，靈感來自拆解 Shottr 的 OCR（見 [docs/shottr-ocr-analysis.md](docs/shottr-ocr-analysis.md)）。

## 功能

- **⌃⇧⌘O** 框選螢幕任一區域 → 文字自動複製
- 中文接行不插空白，英文接行自動補空白，英文斷字自動接回
- 自動判斷段落（行距、縮排、句末標點）
- 標點依前後文校正全形／半形
- 框到 QR Code 時直接複製內容
- 完全在本機辨識（蘋果 Vision），不連網

## 安裝

需求：macOS 14 以上、Xcode Command Line Tools（不需要完整 Xcode）。

```bash
./scripts/build-app.sh
open build/截字.app
```

第一次執行會要求「螢幕錄製」權限：到「系統設定 › 隱私權與安全性 › 螢幕與系統錄音」打開「截字」，再重新開啟 App。

> 每次重新打包，本機自簽的簽章都會改變，macOS 可能要你重新授權一次。

## 命令列測試

不開 UI，直接辨識一張圖片：

```bash
build/截字.app/Contents/MacOS/ZhOCR --file 圖片.png
```

選項：`--keep-lines` 保留原換行、`--raw-punct` 不校正標點、`--hans` 簡體優先。

## 開發

```bash
swift test   # 排版邏輯的單元測試
```

- `Sources/OCRCore/`：Vision 呼叫（`OCREngine`）與中文排版（`TextAssembler`），不依賴 UI
- `Sources/ZhOCR/`：選單列 App、快捷鍵、命令列模式
