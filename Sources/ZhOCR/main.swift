import Combine
import AppKit
import SwiftUI
import OCRCore

// 命令列模式：ZhOCR --file 圖片路徑 [--keep-lines] [--raw-punct] [--hans] [--lang chinese|japanese|korean|auto]
// 方便不開 UI 直接測辨識結果
let args = CommandLine.arguments
if let i = args.firstIndex(of: "--file"), i + 1 < args.count {
    exit(CLI.run(path: args[i + 1], args: args))
}

// 開發用：把預覽視窗畫成 PNG，檢查版面。加 --demo-chat 會放一段假對話
if let i = args.firstIndex(of: "--render-preview"), i + 2 < args.count,
   let image = NSImage(contentsOfFile: args[i + 1]) {
    _ = NSApplication.shared
    var chat: ChatView?
    if args.contains("--demo-chat") {
        let view = ChatView(width: PreviewPanel.contentWidth(for: image, chat: true), modelName: "Apple 本機",
                            isLocal: true, placeholder: "問問這張截圖…（Enter 送出）")
        view.appendQuestion(ChatView.translateLabel)
        let row = view.beginAnswer()
        row.update("截字測試：繁體中文辨識\n書名：被討厭的勇氣\n定價新台幣 300 元，ISBN 978-986-137-195-3")
        row.finish()
        view.appendQuestion("打 79 折是多少？")
        view.beginAnswer().fail("Apple 模型忙碌中，請稍後再試", canRetry: true)
        chat = view
    }
    let panel = PreviewPanel(image: image, chat: chat)
    if let view = panel.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.layoutSubtreeIfNeeded()
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 2]))
    }
    exit(0)
}

// 開發用：ZhOCR --render-settings 輸出.png [-settingsPane capture|ocr|chat|general]
// 把設定視窗（含標題列與側欄）畫成圖檢查版面；-settingsPane 走 UserDefaults 參數網域，不會存進設定
if let i = args.firstIndex(of: "--render-settings"), i + 1 < args.count {
    _ = NSApplication.shared
    let out = URL(fileURLWithPath: args[i + 1])
    guard let window = SettingsWindowController.shared.window else { exit(1) }
    window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
    window.orderFrontRegardless()
    // 等 SwiftUI 跑完版面與工具列再拍
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
        let view = window.contentView?.superview ?? window.contentView!
        view.layoutSubtreeIfNeeded()
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: out)
        }
        exit(0)
    }
    NSApp.run()
}

// 開發用：ZhOCR --ask 圖片 問題 [--then 追問]… [--backend appleLocal|appleShortcut|openAICompatible]
// 不開 UI，走跟預覽對話框一樣的流程（OCR → 模型），每題的答案印到 stdout、耗時與提示印到 stderr
if let i = args.firstIndex(of: "--ask"), i + 2 < args.count {
    if let j = args.firstIndex(of: "--backend"), j + 1 < args.count {
        UserDefaults.standard.set(args[j + 1], forKey: "chatBackend")
    }
    let path = args[i + 1]
    let questions = [args[i + 2]] + args.indices.filter { args[$0] == "--then" && $0 + 1 < args.count }.map { args[$0 + 1] }
    Task { @MainActor in exit(await CLI.ask(path: path, questions: questions)) }
    dispatchMain()
}

// 開發用：ZhOCR --test-connection [--backend …]，跟設定視窗的「測試連線」按鈕同一段程式
if args.contains("--test-connection") {
    if let j = args.firstIndex(of: "--backend"), j + 1 < args.count {
        UserDefaults.standard.set(args[j + 1], forKey: "chatBackend")
    }
    let model = SettingsModel()
    let watch = model.$test.sink { state in
        switch state {
        case .passed(let s): print("✓ " + s); exit(0)
        case .failed(let s): print("✗ " + s); exit(1)
        default: break
        }
    }
    model.testConnection()
    withExtendedLifetime(watch) { dispatchMain() }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory) // 只出現在選單列，不佔 Dock
app.run()

enum CLI {
    @MainActor static func ask(path: String, questions: [String]) async -> Int32 {
        guard let backend = ChatSettings.makeBackend() else {
            FileHandle.standardError.write(Data("AI 對話關閉中，或這台 Mac 用不了所選的模型\n".utf8))
            return 1
        }
        guard let png = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let src = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            FileHandle.standardError.write(Data("讀不到圖片：\(path)\n".utf8))
            return 1
        }
        var settings = OCRSettings(language: .chinese, simplifiedFirst: false, assemble: AssembleOptions(), scale: 1)
        settings.minimumTextPoints = 0
        let ocr = try? OCREngine.recognize(image, settings: settings)
        FileHandle.standardError.write(Data("模型：\(backend.displayName)（\(backend.isLocal ? "本機" : "雲端")）\n".utf8))
        var history: [ChatMessage] = []
        for question in questions {
            history.append(ChatMessage(.user, question))
            let start = Date()
            do {
                var streamed = 0
                let answer = try await backend.reply(
                    ChatInput(history: history, ocrText: ocr?.text, image: image, png: png),
                    onText: { _ in streamed += 1 },
                    onNotice: { FileHandle.standardError.write(Data("提示：\($0)\n".utf8)) })
                FileHandle.standardError.write(Data(String(format: "「%@」%.1f 秒，更新畫面 %d 次\n", question, Date().timeIntervalSince(start), streamed).utf8))
                print(answer)
                history.append(ChatMessage(.assistant, answer))
            } catch {
                FileHandle.standardError.write(Data("錯誤：\(error.localizedDescription)\n".utf8))
                return 1
            }
        }
        return 0
    }

    static func run(path: String, args: [String]) -> Int32 {
        let url = URL(fileURLWithPath: path)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            FileHandle.standardError.write(Data("讀不到圖片：\(path)\n".utf8))
            return 1
        }
        let language = args.firstIndex(of: "--lang").flatMap { $0 + 1 < args.count ? RecognitionLanguage(rawValue: args[$0 + 1]) : nil }
        var settings = OCRSettings(
            language: language ?? .chinese, simplifiedFirst: args.contains("--hans"),
            assemble: AssembleOptions(joinMode: args.contains("--keep-lines") ? .keepLines : .smart,
                                      normalizePunctuation: !args.contains("--raw-punct")),
            scale: 1)
        settings.minimumTextPoints = 0
        do {
            let result = try OCREngine.recognize(image, settings: settings)
            print(result.text)
            return 0
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            return 1
        }
    }
}
