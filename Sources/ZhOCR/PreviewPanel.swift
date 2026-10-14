import AppKit

/// 截圖後出現在右下角的預覽小視窗（參考 Shottr 的預覽視窗）。
/// 用不搶焦點的面板：跳出來時你原本在打字的 App 不會失去焦點，
/// 點一下面板後就能用 ⌘C／⌘S／⌘T，Esc 關閉。
final class PreviewPanel: NSPanel {
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onOCR: (() -> Void)?

    private let statusLabel = NSTextField(labelWithString: "")
    private var statusHide: DispatchWorkItem?

    init(image: NSImage) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let imageSize = Self.fittedSize(for: image.size)
        let width = max(imageSize.width, 240) + 24

        // 背景
        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 14
        background.layer?.masksToBounds = true

        // 上方：關閉鈕
        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "關閉")!,
                             target: self, action: #selector(closePanel))
        close.isBordered = false
        close.contentTintColor = .secondaryLabelColor
        close.toolTip = "關閉（Esc）"

        // 中間：縮圖
        let imageView = NSImageView(image: image)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 6
        imageView.layer?.masksToBounds = true
        imageView.layer?.borderWidth = 0.5
        imageView.layer?.borderColor = NSColor.separatorColor.cgColor

        // 縮圖上的狀態提示：「已複製」「已儲存」
        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = .white
        statusLabel.alignment = .center
        statusLabel.wantsLayer = true
        statusLabel.drawsBackground = true
        statusLabel.backgroundColor = NSColor.black.withAlphaComponent(0.7)
        statusLabel.layer?.cornerRadius = 8
        statusLabel.layer?.masksToBounds = true
        statusLabel.isHidden = true

        // 下方：三個按鈕
        let buttons = NSStackView(views: [
            Self.button("複製", symbol: "doc.on.doc", tip: "複製到剪貼簿（⌘C）", target: self, action: #selector(copyImage)),
            Self.button("儲存", symbol: "square.and.arrow.down", tip: "存到存檔資料夾（⌘S）", target: self, action: #selector(saveImage)),
            Self.button("OCR", symbol: "text.viewfinder", tip: "辨識文字並複製（⌘T）", target: self, action: #selector(ocrImage)),
        ])
        buttons.distribution = .fillEqually
        buttons.spacing = 8

        for v in [close, imageView, statusLabel, buttons] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(v)
        }
        NSLayoutConstraint.activate([
            background.widthAnchor.constraint(equalToConstant: width),

            close.topAnchor.constraint(equalTo: background.topAnchor, constant: 8),
            close.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 10),
            close.widthAnchor.constraint(equalToConstant: 20),
            close.heightAnchor.constraint(equalToConstant: 20),

            imageView.topAnchor.constraint(equalTo: close.bottomAnchor, constant: 6),
            imageView.centerXAnchor.constraint(equalTo: background.centerXAnchor),
            imageView.widthAnchor.constraint(equalToConstant: imageSize.width),
            imageView.heightAnchor.constraint(equalToConstant: imageSize.height),

            statusLabel.centerXAnchor.constraint(equalTo: imageView.centerXAnchor),
            statusLabel.bottomAnchor.constraint(equalTo: imageView.bottomAnchor, constant: -8),
            statusLabel.widthAnchor.constraint(lessThanOrEqualTo: imageView.widthAnchor, constant: -16),
            statusLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 90),
            statusLabel.heightAnchor.constraint(equalToConstant: 22),

            buttons.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 10),
            buttons.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 12),
            buttons.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -12),
            buttons.heightAnchor.constraint(equalToConstant: 30),
            buttons.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -12),
        ])

        contentView = background
        setContentSize(background.fittingSize)
    }

    override var canBecomeKey: Bool { true }

    /// 擺到滑鼠所在螢幕的右下角
    func present() {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            setFrameOrigin(NSPoint(x: visible.maxX - frame.width - 20, y: visible.minY + 20))
        }
        orderFrontRegardless()
    }

    /// 在縮圖上短暫顯示一句提示
    func flash(_ text: String) {
        statusHide?.cancel()
        statusLabel.stringValue = text
        statusLabel.isHidden = false
        let work = DispatchWorkItem { [weak self] in self?.statusLabel.isHidden = true }
        statusHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    // MARK: - 鍵盤

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { closePanel(); return } // Esc
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers {
        case "c": copyImage(); return true
        case "s": saveImage(); return true
        case "t": ocrImage(); return true
        case "w": closePanel(); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    // MARK: - 動作

    @objc private func copyImage() { onCopy?() }
    @objc private func saveImage() { onSave?() }
    @objc private func ocrImage() { onOCR?() }
    @objc private func closePanel() { close() }

    // MARK: - 版面

    /// 縮圖最大 320×220 點，維持比例
    private static func fittedSize(for size: NSSize) -> NSSize {
        guard size.width > 0, size.height > 0 else { return NSSize(width: 240, height: 140) }
        let scale = min(320 / size.width, 220 / size.height, 1)
        return NSSize(width: max(size.width * scale, 40), height: max(size.height * scale, 30))
    }

    private static func button(_ title: String, symbol: String, tip: String,
                               target: AnyObject, action: Selector) -> NSButton {
        let b = NSButton(title: title, image: NSImage(systemSymbolName: symbol, accessibilityDescription: title)!,
                         target: target, action: action)
        b.imagePosition = .imageLeading
        b.imageHugsTitle = true
        b.bezelStyle = .recessed
        b.controlSize = .regular
        b.toolTip = tip
        return b
    }
}
