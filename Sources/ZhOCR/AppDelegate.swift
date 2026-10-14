import AppKit
import Carbon
import OCRCore
import ServiceManagement
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate {
    private enum Mode { case screenshot, ocr }

    private var statusItem: NSStatusItem!
    private var hotKeys: [HotKey] = []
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

    /// 截圖後複製到剪貼簿（對應 Shottr 的 afterGrabCopy）
    private var copyAfterCapture: Bool {
        get { defaults.object(forKey: "copyAfterCapture") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "copyAfterCapture") }
    }

    /// 截圖後存成檔案（對應 Shottr 的 afterGrabSave）
    private var saveAfterCapture: Bool {
        get { defaults.object(forKey: "saveAfterCapture") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "saveAfterCapture") }
    }

    private var saveFolder: URL {
        get {
            defaults.url(forKey: "saveFolder")
                ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        }
        set { defaults.set(newValue, forKey: "saveFolder") }
    }

    // MARK: - 生命週期

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "text.viewfinder", accessibilityDescription: "截字")
        rebuildMenu()

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }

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
            notify("快捷鍵被佔用", "⌃1 或 ⌘O 已被其他 App 使用（例如 Shottr）。請先結束那個 App，再重新開啟截字。")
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

        menu.addItem(header("截圖之後"))
        menu.addItem(item("複製到剪貼簿", checked: copyAfterCapture, action: #selector(toggleCopy)))
        menu.addItem(item("存成檔案", checked: saveAfterCapture, action: #selector(toggleSave)))
        menu.addItem(item("存檔位置：\(saveFolder.lastPathComponent)…", action: #selector(chooseFolder)))
        menu.addItem(item("打開存檔資料夾", action: #selector(openFolder)))
        menu.addItem(.separator())

        menu.addItem(header("文字辨識"))
        menu.addItem(item("智慧合併換行", checked: joinMode == .smart, action: #selector(setSmart)))
        menu.addItem(item("保留原本換行", checked: joinMode == .keepLines, action: #selector(setKeepLines)))
        menu.addItem(item("自動校正全形／半形標點", checked: normalizePunctuation, action: #selector(togglePunctuation)))
        menu.addItem(item("簡體中文優先", checked: simplifiedFirst, action: #selector(toggleSimplified)))
        menu.addItem(.separator())
        menu.addItem(item("登入時自動啟動", checked: SMAppService.mainApp.status == .enabled, action: #selector(toggleLaunchAtLogin)))
        menu.addItem(item("結束", key: "q", action: #selector(NSApplication.terminate(_:)), target: NSApp))
        statusItem.menu = menu
    }

    private func header(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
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
    @objc private func toggleCopy() { copyAfterCapture.toggle(); rebuildMenu() }
    @objc private func toggleSave() { saveAfterCapture.toggle(); rebuildMenu() }
    @objc private func setSmart() { joinMode = .smart; rebuildMenu() }
    @objc private func setKeepLines() { joinMode = .keepLines; rebuildMenu() }
    @objc private func togglePunctuation() { normalizePunctuation.toggle(); rebuildMenu() }
    @objc private func toggleSimplified() { simplifiedFirst.toggle(); rebuildMenu() }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            notify("無法設定自動啟動", error.localizedDescription)
        }
        rebuildMenu()
    }

    @objc private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "選擇"
        panel.directoryURL = saveFolder
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            saveFolder = url
            rebuildMenu()
        }
    }

    @objc private func openFolder() {
        NSWorkspace.shared.open(saveFolder)
    }

    // MARK: - 框選

    private func capture(_ mode: Mode) {
        // Shottr 也有同樣的防連按（"OCR is still running"）
        guard !busy else { return }
        guard CGPreflightScreenCaptureAccess() else {
            notify("需要「螢幕錄製」權限", "請到「系統設定 › 隱私權與安全性 › 螢幕與系統錄音」打開截字，然後重新啟動 App。")
            CGRequestScreenCaptureAccess()
            return
        }
        busy = true

        // 用系統內建的框選介面：拖曳選範圍，按空白鍵可切換成選取視窗，Esc 取消
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zhocr-\(UUID().uuidString).png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-x", url.path]
        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            switch mode {
            case .screenshot: self.handleScreenshot(at: url)
            case .ocr: self.recognize(at: url)
            }
        }
        do {
            try process.run()
        } catch {
            busy = false
            notify("無法啟動截圖", error.localizedDescription)
        }
    }

    // MARK: - 區域截圖

    private func handleScreenshot(at url: URL) {
        defer { DispatchQueue.main.async { self.busy = false } }
        // 按 Esc 取消時不會產生檔案
        guard let data = try? Data(contentsOf: url) else { return }

        DispatchQueue.main.async {
            defer { try? FileManager.default.removeItem(at: url) }
            var done: [String] = []

            if self.copyAfterCapture {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                // 同時放 PNG 和 TIFF：有些 App 只認其中一種
                pasteboard.setData(data, forType: .png)
                if let tiff = NSImage(data: data)?.tiffRepresentation {
                    pasteboard.setData(tiff, forType: .tiff)
                }
                done.append("已複製")
            }

            if self.saveAfterCapture {
                let dest = self.uniqueURL(in: self.saveFolder, name: Self.fileName(for: Date()))
                do {
                    try data.write(to: dest)
                    done.append("已存到「\(self.saveFolder.lastPathComponent)」")
                } catch {
                    self.notify("存檔失敗", error.localizedDescription)
                }
            }

            if !done.isEmpty {
                self.notify("截圖完成", done.joined(separator: "，"))
            }
        }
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
