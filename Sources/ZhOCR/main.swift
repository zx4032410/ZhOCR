import AppKit
import OCRCore

// 命令列模式：ZhOCR --file 圖片路徑 [--keep-lines] [--raw-punct] [--hans]
// 方便不開 UI 直接測辨識結果
let args = CommandLine.arguments
if let i = args.firstIndex(of: "--file"), i + 1 < args.count {
    exit(CLI.run(path: args[i + 1], args: args))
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
        var settings = OCRSettings(
            languages: args.contains("--hans") ? OCRSettings.simplifiedFirst : OCRSettings.traditionalFirst,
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
