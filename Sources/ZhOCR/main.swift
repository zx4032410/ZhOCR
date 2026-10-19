import AppKit
import SwiftUI
import OCRCore

// 命令列模式：ZhOCR --file 圖片路徑 [--keep-lines] [--raw-punct] [--hans] [--lang chinese|japanese|korean|auto]
// 方便不開 UI 直接測辨識結果
let args = CommandLine.arguments
if let i = args.firstIndex(of: "--file"), i + 1 < args.count {
    exit(CLI.run(path: args[i + 1], args: args))
}

// 開發用：把預覽視窗畫成 PNG，檢查版面
if let i = args.firstIndex(of: "--render-preview"), i + 2 < args.count,
   let image = NSImage(contentsOfFile: args[i + 1]) {
    _ = NSApplication.shared
    let panel = PreviewPanel(image: image)
    if let view = panel.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.layoutSubtreeIfNeeded()
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 2]))
    }
    exit(0)
}

// 開發用：ZhOCR --render-settings 輸出.png，把設定視窗畫成圖檢查版面
if let i = args.firstIndex(of: "--render-settings"), i + 1 < args.count {
    _ = NSApplication.shared
    let view = NSHostingView(rootView: SettingsView(model: SettingsModel()))
    view.frame = NSRect(origin: .zero, size: view.fittingSize)
    view.layoutSubtreeIfNeeded()
    if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 1]))
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory) // 只出現在選單列，不佔 Dock
app.run()

enum CLI {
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
