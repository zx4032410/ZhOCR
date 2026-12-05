import AppKit
import Carbon
import OCRCore
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    private enum Mode { case screenshot, ocr }

    private var statusItem: NSStatusItem!
    private var hotKeys: [HotKey] = []
    private var busy = false
    /// 框選時滑鼠按下的位置（拖曳起點），用來判斷預覽視窗該放在選取框哪一側
    private var dragStart: NSPoint?
    private var mouseDownMonitor: Any?
    private let defaults = UserDefaults.standard

    // MARK: - 設定

    private var joinMode: JoinMode {
        get { JoinMode(rawValue: defaults.string(forKey: "joinMode") ?? "") ?? .smart }
        set { defaults.set(newValue.rawValue, forKey: "joinMode") }
    }

    private var normalizePunctuation: Bool {
        get { defaults.object(forKey: "normalizePunctuation") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "normalizePunctuation") }
    }

    private var simplifiedFirst: Bool {
        get { defaults.bool(forKey: "simplifiedFirst") }
        set { defaults.set(newValue, forKey: "simplifiedFirst") }
    }

    private var recognitionLanguage: RecognitionLanguage {
        RecognitionLanguage(rawValue: defaults.string(forKey: "recognitionLanguage") ?? "") ?? .chinese
    }

    /// 截圖後複製到剪貼簿（對應 Shottr 的 afterGrabCopy）
    private var copyAfterCapture: Bool {
        get { defaults.object(forKey: "copyAfterCapture") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "copyAfterCapture") }
    }

    /// 截圖後自動存檔（對應 Shottr 的 afterGrabSave）。預設關閉，改在預覽視窗按「儲存」
    private var saveAfterCapture: Bool {
        get { defaults.object(forKey: "saveAfterCapture") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "saveAfterCapture") }
    }

    /// 存檔時把 Retina 的 2 倍圖縮回實際看到的大小，檔案約剩四分之一。剪貼簿維持原解析度
    private var saveAt1x: Bool {
        get { defaults.object(forKey: "saveAt1x") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "saveAt1x") }
    }

    private var saveFolder: URL {
        get {
            defaults.url(forKey: "saveFolder")
                ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        }
        set { defaults.set(newValue, forKey: "saveFolder") }
    }

    // MARK: - 生命週期

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "text.viewfinder", accessibilityDescription: "截字")
        rebuildMenu()

        // 沿用使用者在 Shottr 的按法：⌃1 區域截圖、⌘O 文字辨識
        hotKeys = [
            HotKey(keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(controlKey), id: 1) { [weak self] in
                self?.capture(.screenshot)
            },
            HotKey(keyCode: UInt32(kVK_ANSI_O), modifiers: UInt32(cmdKey), id: 2) { [weak self] in
                self?.capture(.ocr)
            },
        ]
        if hotKeys.contains(where: { !$0.registered }) {
            Toast.show("⌃1 或 ⌘O 被其他 App 佔用了（例如 Shottr），請先結束它再重開截字", symbol: "exclamationmark.triangle.fill", duration: 6)
        }

        // 開發用：ZhOCR --simulate-ocr 圖片路徑，走跟 ⌘O 完全相同的流程（複製成暫存檔 → 辨識 → 刪檔）
        if let i = CommandLine.arguments.firstIndex(of: "--simulate-ocr"), i + 1 < CommandLine.arguments.count {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("zhocr-sim-\(UUID().uuidString).png")
            try? FileManager.default.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[i + 1]), to: tmp)
            DispatchQueue.global().async { self.recognize(at: tmp) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { NSApp.terminate(nil) }
            return
        }

        // 開發用：ZhOCR --preview 圖片路徑，不截圖直接打開預覽視窗
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--preview"), i + 1 < args.count,
           let data = try? Data(contentsOf: URL(fileURLWithPath: args[i + 1])), let image = NSImage(data: data) {
            showPreview(data: data, image: image)
            return
        }

        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
        }
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        menu.addItem(item("區域截圖", key: "1", modifiers: [.control], action: #selector(screenshotFromMenu)))
        menu.addItem(item("截取文字", key: "o", modifiers: [.command], action: #selector(ocrFromMenu)))
        menu.addItem(.separator())

        menu.addItem(item("打開存檔資料夾", action: #selector(openFolder)))
        menu.addItem(item("設定…", key: ",", action: #selector(openSettings)))
        menu.addItem(.separator())
        menu.addItem(item("結束", key: "q", action: #selector(NSApplication.terminate(_:)), target: NSApp))
        statusItem.menu = menu
    }

    private func item(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = [.command],
                      checked: Bool = false, action: Selector, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = target ?? self
        item.state = checked ? .on : .off
        return item
    }

    @objc private func screenshotFromMenu() { capture(.screenshot) }
    @objc private func ocrFromMenu() { capture(.ocr) }
    @objc private func openSettings() { SettingsWindowController.shared.show() }

    @objc private func openFolder() {
        NSWorkspace.shared.open(saveFolder)
    }

    // MARK: - 框選

    private func capture(_ mode: Mode) {
        // Shottr 也有同樣的防連按（"OCR is still running"）
        guard !busy else { return }
        guard CGPreflightScreenCaptureAccess() else {
            Toast.show("需要「螢幕錄製」權限：系統設定 › 隱私權與安全性 › 螢幕與系統錄音", symbol: "exclamationmark.triangle.fill", duration: 5)
            CGRequestScreenCaptureAccess()
            return
        }
        busy = true

        // 用系統內建的框選介面：拖曳選範圍，按空白鍵可切換成選取視窗，Esc 取消
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zhocr-\(UUID().uuidString).png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-x", url.path]

        // screencapture 不會告訴我們框了哪裡，只好自己記下滑鼠按下（起點）的位置；
        // 放開（終點）就是截圖結束時的滑鼠位置
        dragStart = nil
        mouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            if self?.dragStart == nil { self?.dragStart = NSEvent.mouseLocation }
        }

        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            DispatchQueue.main.async { self.stopWatchingMouse() }
            switch mode {
            case .screenshot: self.handleScreenshot(at: url)
            case .ocr: self.recognize(at: url)
            }
        }
        do {
            try process.run()
        } catch {
            busy = false
            stopWatchingMouse()
            Toast.show("無法啟動截圖：\(error.localizedDescription)", symbol: "exclamationmark.triangle.fill", duration: 4)
        }
    }

    private func stopWatchingMouse() {
        if let monitor = mouseDownMonitor { NSEvent.removeMonitor(monitor) }
        mouseDownMonitor = nil
    }

    // MARK: - 區域截圖

    private var preview: PreviewPanel?
    private var chat: ChatController?
    private var editor: AnnotationEditor?

    private func handleScreenshot(at url: URL) {
        defer {
            try? FileManager.default.removeItem(at: url)
            DispatchQueue.main.async { self.busy = false }
        }
        // 按 Esc 取消時不會產生檔案
        guard let data = try? Data(contentsOf: url), let image = NSImage(data: data) else { return }
        // 縮圖用「點」為單位，Retina 截圖的像素是點的兩倍
        let scale = DispatchQueue.main.sync { NSScreen.main?.backingScaleFactor ?? 2 }
        if let rep = image.representations.first {
            image.size = NSSize(width: CGFloat(rep.pixelsWide) / scale, height: CGFloat(rep.pixelsHigh) / scale)
        }

        DispatchQueue.main.async { self.showPreview(data: data, image: image) }
    }

    private func showPreview(data: Data, image: NSImage) {
        editor?.close() // 標註到一半又截新圖：先把標註收回舊預覽，再一起關掉
        preview?.close()
        chat = nil
        // 像素 ÷ 點 = 截圖時的螢幕倍率（Retina 是 2）
        let pixelScale = image.representations.first.map { CGFloat($0.pixelsWide) / max(image.size.width, 1) } ?? 1
        let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        // 這張截圖的 OCR 只跑一次，AI 對話和 ⌘T 共用
        let ocr = cg.map { OCRCache(image: $0, settings: ocrSettings) }

        if let backend = ChatSettings.makeBackend(), let ocr {
            // 給模型的圖縮成 1x：Retina 原圖對辨識沒幫助，只會讓請求變大變慢
            let png = pixelScale > 1 ? Self.downscaled(data, by: pixelScale) ?? data : data
            if let src = CGImageSourceCreateWithData(png as CFData, nil),
               let small = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                chat = ChatController(backend: backend, image: small, png: png, ocr: ocr,
                                      width: PreviewPanel.contentWidth(for: image, chat: true))
            }
        }
        let panel = PreviewPanel(image: image, chat: chat?.view)
        let capture = Capture(original: data)
        // 聊過天之後按複製／儲存不關預覽，不然對話就沒了
        let chatting = { [weak self] in self?.chat?.view.started ?? false }

        // 複製／儲存完就收起預覽，提示改用畫面上方的 Toast
        panel.onCopy = { [weak self, weak panel] in
            self?.copyImage(capture.data)
            if !chatting() { panel?.close() }
            Toast.show("已複製")
        }
        panel.onSave = { [weak self, weak panel] in
            guard let self else { return }
            // 失敗時 save() 已經跳錯誤 Toast，預覽留著讓使用者改按複製
            if self.save(capture.data, pixelScale: pixelScale) != nil {
                if !chatting() { panel?.close() }
                Toast.show("已存到「\(self.folderName)」")
            }
        }
        panel.onOCR = { [weak self, weak panel] in
            guard let self, let ocr else { return }
            panel?.flash("辨識中…")
            self.runOCR(ocr) { message in panel?.flash(message) }
        }
        panel.onAnnotate = { [weak self, weak panel] in
            guard let self, let panel, let cg else { return }
            self.annotate(capture, base: cg, pixelScale: pixelScale, pointSize: image.size, panel: panel)
        }
        chat?.view.onCopyAnswer = { [weak panel] text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            panel?.flash("已複製回答")
        }

        var done: [String] = []
        if copyAfterCapture {
            copyImage(data)
            done.append("已複製")
        }
        if saveAfterCapture, save(data, pixelScale: pixelScale) != nil {
            done.append("已儲存")
        }

        panel.present(near: NSEvent.mouseLocation, dragStart: dragStart)
        if !done.isEmpty { panel.flash(done.joined(separator: "、")) }
        preview = panel
    }

    /// 標註時預覽先藏起來，編輯視窗關掉後換上新縮圖再出現
    private func annotate(_ capture: Capture, base: CGImage, pixelScale: CGFloat, pointSize: NSSize, panel: PreviewPanel) {
        guard editor == nil else { editor?.show(); return }
        let editor = AnnotationEditor(base: base, scale: pixelScale, annotations: capture.annotations, screen: panel.screen)
        editor.onFinish = { [weak self, weak panel] items in
            guard let self else { return }
            self.editor = nil
            guard let panel else { return }
            if items != capture.annotations {
                capture.annotations = items
                if items.isEmpty {
                    capture.data = capture.original
                } else if let image = AnnotationRenderer.render(items, onto: base),
                          let png = AnnotationRenderer.pngData(image) {
                    capture.data = png
                }
                if let thumb = NSImage(data: capture.data) {
                    thumb.size = pointSize
                    panel.updateImage(thumb)
                }
                // 截完已自動複製過原圖，剪貼簿要換成標註後的
                if self.copyAfterCapture {
                    self.copyImage(capture.data)
                    panel.flash(items.isEmpty ? "已複製原圖" : "已複製標註後的圖")
                }
            }
            if panel === self.preview { panel.makeKeyAndOrderFront(nil) }
        }
        self.editor = editor
        panel.orderOut(nil)
        editor.show()
    }

    private func copyImage(_ data: Data) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        // 同時放 PNG 和 TIFF：有些 App 只認其中一種
        pasteboard.setData(data, forType: .png)
        if let tiff = NSImage(data: data)?.tiffRepresentation {
            pasteboard.setData(tiff, forType: .tiff)
        }
    }

    private func save(_ data: Data, pixelScale: CGFloat) -> URL? {
        let dest = uniqueURL(in: saveFolder, name: Self.fileName(for: Date()))
        var output = data
        if saveAt1x, pixelScale > 1, let small = Self.downscaled(data, by: pixelScale) {
            output = small
        }
        do {
            try output.write(to: dest)
            return dest
        } catch {
            Toast.show("存檔失敗：\(error.localizedDescription)", symbol: "exclamationmark.triangle.fill", duration: 4)
            return nil
        }
    }

    /// 把 PNG 縮小 factor 倍（2x → 1x），用高品質內插避免字變糊
    static func downscaled(_ data: Data, by factor: CGFloat) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let width = max(Int((CGFloat(image.width) / factor).rounded()), 1)
        let height = max(Int((CGFloat(image.height) / factor).rounded()), 1)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let small = context.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, small, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// 顯示用的資料夾名稱（Downloads → 下載）
    private var folderName: String {
        FileManager.default.displayName(atPath: saveFolder.path)
    }

    /// 截圖 2026-10-14 00.45.12.png（跟 macOS 內建截圖的命名習慣一致）
    static func fileName(for date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "截圖 \(f.string(from: date)).png"
    }

    /// 同一秒截兩張時加上 (2)、(3)…
    private func uniqueURL(in folder: URL, name: String) -> URL {
        let base = (name as NSString).deletingPathExtension
        var url = folder.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) (\(n)).png")
            n += 1
        }
        return url
    }

    // MARK: - 文字辨識

    private func recognize(at url: URL) {
        defer {
            try? FileManager.default.removeItem(at: url)
            DispatchQueue.main.async { self.busy = false }
        }
        guard let image = Self.loadImageIntoMemory(url) else { return }
        DispatchQueue.main.async {
            self.runOCR(OCRCache(image: image, settings: self.ocrSettings)) { message in Toast.show(message) }
        }
    }

    /// 把圖片完整解碼進記憶體。
    /// 不能用預設的延遲讀取：下面的 defer 會先刪掉暫存檔，等真正辨識時圖片資料已經讀不到，
    /// 結果就是「沒有找到文字」（2026-10-14 的 bug）。
    static func loadImageIntoMemory(_ url: URL) -> CGImage? {
        guard let data = try? Data(contentsOf: url),
              let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        return CGImageSourceCreateImageAtIndex(src, 0, options)
    }

    private var ocrSettings: OCRSettings {
        OCRSettings(
            language: recognitionLanguage, simplifiedFirst: simplifiedFirst,
            assemble: AssembleOptions(joinMode: joinMode, normalizePunctuation: normalizePunctuation),
            scale: NSScreen.main?.backingScaleFactor ?? 2)
    }

    /// 辨識（或沿用已辨識的結果），放進剪貼簿，再把一句話的結果交給 report 顯示
    private func runOCR(_ cache: OCRCache, report: @escaping (String) -> Void) {
        cache.get { result in
            let message: String
            switch result {
            case .success(let result) where result.text.isEmpty:
                message = "沒有找到文字"
                NSSound.beep()
            case .success(let result):
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(result.text, forType: .string)
                switch result.kind {
                case .isbn: message = "已複製 ISBN \(result.text.replacingOccurrences(of: "\n", with: "、"))"
                case .qrCode: message = "已複製 QR Code 內容"
                case .barcode: message = "已複製條碼 \(result.text.replacingOccurrences(of: "\n", with: "、"))"
                case .text: message = "已複製 \(result.text.count) 個字"
                }
            case .failure(let error):
                // OCRError 自己就帶「辨識失敗：」，不要再加一次
                message = error is OCRError ? error.localizedDescription : "辨識失敗：\(error.localizedDescription)"
            }
            report(message)
        }
    }

    // MARK: - 診斷

    /// ~/Library/Caches/local.kai.ZhOCR/：留下最後一次辨識的原圖與參數，OCR 出問題時用來判斷原因
    private static var diagnosisFolder: URL {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("local.kai.ZhOCR", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    fileprivate static func keepForDiagnosis(_ image: CGImage, settings: OCRSettings) {
        let url = diagnosisFolder.appendingPathComponent("last-ocr.png")
        if let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, image, nil)
            CGImageDestinationFinalize(dest)
        }
        let log = "\(Date()) size=\(image.width)x\(image.height) scale=\(settings.scale) "
            + "minPt=\(settings.minimumTextPoints) langs=\(settings.languages) auto=\(settings.automaticallyDetectsLanguage)\n"
        try? log.write(to: diagnosisFolder.appendingPathComponent("last-ocr.txt"), atomically: true, encoding: .utf8)
    }

    fileprivate static func appendDiagnosis(_ line: String) {
        let url = diagnosisFolder.appendingPathComponent("last-ocr.txt")
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        handle.seekToEndOfFile()
        handle.write(Data((line + "\n").utf8))
        try? handle.close()
    }
}

/// 一張截圖的 OCR 只跑一次：AI 對話第一次送出時才跑，之後追問和 ⌘T 都沿用。
/// 只在主執行緒呼叫 get，辨識本身在背景跑
final class OCRCache {
    private let image: CGImage
    private let settings: OCRSettings
    private var result: Result<OCRResult, Error>?
    private var waiting: [(Result<OCRResult, Error>) -> Void] = []

    init(image: CGImage, settings: OCRSettings) {
        self.image = image
        self.settings = settings
    }

    func get(_ done: @escaping (Result<OCRResult, Error>) -> Void) {
        if let result { done(result); return }
        waiting.append(done)
        guard waiting.count == 1 else { return } // 已經在跑了，等它跑完一起通知
        let (image, settings) = (image, settings)
        DispatchQueue.global(qos: .userInitiated).async {
            AppDelegate.keepForDiagnosis(image, settings: settings)
            let result = Result { try OCREngine.recognize(image, settings: settings) }
            switch result {
            case .success(let r):
                AppDelegate.appendDiagnosis("result kind=\(r.kind) chars=\(r.text.count) detected=\(r.language.map(\.rawValue) ?? "-")")
            case .failure(let error):
                AppDelegate.appendDiagnosis("error \(error)")
            }
            DispatchQueue.main.async {
                self.result = result
                let waiting = self.waiting
                self.waiting = []
                waiting.forEach { $0(result) }
            }
        }
    }
}

/// 一張截圖目前的樣子。複製／儲存用標註後的圖；OCR 與 AI 對話一律看原圖，箭頭和馬賽克才不會干擾辨識
private final class Capture {
    let original: Data
    var data: Data
    var annotations: [Annotation] = []

    init(original: Data) {
        self.original = original
        data = original
    }
}
