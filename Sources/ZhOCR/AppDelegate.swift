import AppKit
import Carbon
import OCRCore
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var hotKey: HotKey?
    private var busy = false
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

    // MARK: - 生命週期

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "text.viewfinder", accessibilityDescription: "截字")
        rebuildMenu()

        // ⌃⇧⌘O
        hotKey = HotKey(keyCode: UInt32(kVK_ANSI_O), modifiers: UInt32(cmdKey | shiftKey | controlKey), id: 1) {
            [weak self] in self?.capture()
        }

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }

        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
        }
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        menu.addItem(item("截取文字", key: "o", modifiers: [.command, .shift, .control], action: #selector(captureFromMenu)))
        menu.addItem(.separator())

        menu.addItem(item("智慧合併換行", checked: joinMode == .smart, action: #selector(setSmart)))
        menu.addItem(item("保留原本換行", checked: joinMode == .keepLines, action: #selector(setKeepLines)))
        menu.addItem(.separator())
        menu.addItem(item("自動校正全形／半形標點", checked: normalizePunctuation, action: #selector(togglePunctuation)))
        menu.addItem(item("簡體中文優先", checked: simplifiedFirst, action: #selector(toggleSimplified)))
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

    @objc private func captureFromMenu() { capture() }
    @objc private func setSmart() { joinMode = .smart; rebuildMenu() }
    @objc private func setKeepLines() { joinMode = .keepLines; rebuildMenu() }
    @objc private func togglePunctuation() { normalizePunctuation.toggle(); rebuildMenu() }
    @objc private func toggleSimplified() { simplifiedFirst.toggle(); rebuildMenu() }

    // MARK: - 截圖 → 辨識 → 剪貼簿

    private func capture() {
        // Shottr 也有同樣的防連按（"OCR is still running"）
        guard !busy else { return }
        guard CGPreflightScreenCaptureAccess() else {
            notify("需要「螢幕錄製」權限", "請到「系統設定 › 隱私權與安全性 › 螢幕與系統錄音」打開截字，然後重新啟動 App。")
            CGRequestScreenCaptureAccess()
            return
        }
        busy = true

        // 用系統內建的框選介面，省去自己畫選取框
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zhocr-\(UUID().uuidString).png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-x", url.path]
        process.terminationHandler = { [weak self] _ in
            self?.recognize(at: url)
        }
        do {
            try process.run()
        } catch {
            busy = false
            notify("無法啟動截圖", error.localizedDescription)
        }
    }

    private func recognize(at url: URL) {
        defer {
            try? FileManager.default.removeItem(at: url)
            DispatchQueue.main.async { self.busy = false }
        }
        // 按 Esc 取消時不會產生檔案
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return }

        let settings = DispatchQueue.main.sync {
            OCRSettings(languages: simplifiedFirst ? OCRSettings.simplifiedFirst : OCRSettings.traditionalFirst,
                        assemble: AssembleOptions(joinMode: joinMode, normalizePunctuation: normalizePunctuation),
                        scale: NSScreen.main?.backingScaleFactor ?? 2)
        }
        do {
            let result = try OCREngine.recognize(image, settings: settings)
            DispatchQueue.main.async { self.deliver(result) }
        } catch {
            DispatchQueue.main.async { self.notify("辨識失敗", error.localizedDescription) }
        }
    }

    private func deliver(_ result: OCRResult) {
        guard !result.text.isEmpty else {
            NSSound.beep()
            notify("沒有找到文字", "試著框大一點，或換個字比較清楚的地方。")
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(result.text, forType: .string)
        let title = result.kind == .qrCode ? "已複製 QR Code 內容" : "已複製 \(result.text.count) 個字"
        notify(title, String(result.text.prefix(80)))
    }

    private func notify(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
