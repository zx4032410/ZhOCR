import AppKit

/// 截圖後出現在框選終點旁的預覽小視窗（參考 Shottr 的預覽視窗）。
/// 用不搶焦點的面板：跳出來時你原本在打字的 App 不會失去焦點，
/// 點一下面板後就能用 ⌘C／⌘S／⌘T／⌘E，Esc 關閉。
/// 有設定 AI 模型時，按鈕下方多一個對話框（ChatView，見 docs/ai-chat.md）。
final class PreviewPanel: NSPanel {
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onOCR: (() -> Void)?
    var onAnnotate: (() -> Void)?

    private let imageView = NSImageView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let statusPill = NSView() // 包住 statusLabel 的深色膠囊，文字才能上下置中
    private var statusHide: DispatchWorkItem?
    let chat: ChatView?

    /// 有對話框時面板加寬，回答才不會擠成一長條
    static func contentWidth(for image: NSImage, chat: Bool) -> CGFloat {
        max(fittedSize(for: image.size).width, chat ? 320 : 300)
    }

    init(image: NSImage, chat: ChatView? = nil) {
        self.chat = chat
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
        let width = Self.contentWidth(for: image, chat: chat != nil) + 24

        // 背景
        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        // 圓角用 maskImage 而不是 layer.cornerRadius：
        // 後者只裁掉內容，視窗本身還是方的，四個角會露出直角的邊線和陰影
        background.maskImage = Self.roundedMask(radius: 14)

        // 上方：關閉鈕
        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "關閉")!,
                             target: self, action: #selector(closePanel))
        close.isBordered = false
        close.contentTintColor = .secondaryLabelColor
        close.toolTip = "關閉（Esc）"
        close.refusesFirstResponder = true // 不要一跳出來就被藍色焦點框標亮

        // 中間：縮圖
        imageView.image = image
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 6
        imageView.layer?.masksToBounds = true
        imageView.layer?.borderWidth = 0.5
        imageView.layer?.borderColor = NSColor.separatorColor.cgColor

        // 縮圖上的狀態提示：「已複製」「已儲存」
        statusLabel.font = .systemFont(ofSize: 13, weight: .medium)
        statusLabel.textColor = .white
        statusLabel.alignment = .center
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusPill.wantsLayer = true
        statusPill.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.7).cgColor
        statusPill.layer?.cornerRadius = 14
        statusPill.addSubview(statusLabel)
        statusPill.isHidden = true

        // 下方：三個按鈕
        let buttons = NSStackView(views: [
            Self.button("複製", symbol: "doc.on.doc", tip: "複製到剪貼簿（⌘C）", target: self, action: #selector(copyImage)),
            Self.button("儲存", symbol: "square.and.arrow.down", tip: "存到存檔資料夾（⌘S）", target: self, action: #selector(saveImage)),
            Self.button("OCR", symbol: "text.viewfinder", tip: "辨識文字並複製（⌘T）", target: self, action: #selector(ocrImage)),
            Self.button("標註", symbol: "pencil.tip.crop.circle", tip: "畫箭頭、方框、文字、螢光筆、馬賽克（⌘E）", target: self, action: #selector(annotateImage)),
        ])
        buttons.distribution = .fillEqually
        buttons.spacing = 6

        let separator = NSBox()
        separator.boxType = .separator

        for v in [close, imageView, statusPill, buttons] + (chat != nil ? [separator, chat!] : []) as [NSView] {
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

            statusPill.centerXAnchor.constraint(equalTo: imageView.centerXAnchor),
            statusPill.bottomAnchor.constraint(equalTo: imageView.bottomAnchor, constant: -10),
            statusPill.widthAnchor.constraint(lessThanOrEqualTo: imageView.widthAnchor, constant: -16),
            statusPill.widthAnchor.constraint(greaterThanOrEqualToConstant: 96),
            statusPill.heightAnchor.constraint(equalToConstant: 28),
            statusLabel.centerYAnchor.constraint(equalTo: statusPill.centerYAnchor),
            statusLabel.centerXAnchor.constraint(equalTo: statusPill.centerXAnchor),
            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: statusPill.leadingAnchor, constant: 14),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: statusPill.trailingAnchor, constant: -14),

            buttons.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 10),
            buttons.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 12),
            buttons.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -12),
            buttons.heightAnchor.constraint(equalToConstant: 32),
        ])
        if let chat {
            NSLayoutConstraint.activate([
                separator.topAnchor.constraint(equalTo: buttons.bottomAnchor, constant: 10),
                separator.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 12),
                separator.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -12),

                chat.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 8),
                chat.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 12),
                chat.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -12),
            ])
            chat.onResize = { [weak self] in self?.fitContent() }
            chat.onEscape = { [weak self] in self?.close() }
        } else {
            buttons.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -12).isActive = true
        }

        contentView = background
        setContentSize(background.fittingSize)
        invalidateShadow() // 讓系統照圓角形狀重算陰影
    }

    override var canBecomeKey: Bool { true }

    /// 擺在框選結束的那個角落外側，眼睛不用飄到螢幕角落。
    /// `end` 是放開滑鼠的位置；`dragStart` 是按下的位置，用來判斷往哪個方向拖，
    /// 讓視窗落在選取框外面、不擋住剛截的內容。放不下就翻到另一側，最後再夾回螢幕內。
    func present(near end: NSPoint, dragStart: NSPoint?) {
        let screen = NSScreen.screens.first { $0.frame.contains(end) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            setFrameOrigin(Self.origin(for: frame.size, end: end, start: dragStart ?? end, in: visible))
        }
        orderFrontRegardless()
    }

    static func origin(for size: NSSize, end: NSPoint, start: NSPoint, in visible: NSRect) -> NSPoint {
        let gap: CGFloat = 12
        // 往右拖（或只是點一下）→ 放右邊；往左拖 → 放左邊
        let right = end.x + gap
        let left = end.x - gap - size.width
        var x = end.x >= start.x ? right : left
        if x + size.width > visible.maxX { x = left }
        if x < visible.minX { x = right }
        // 座標是左下為原點：往下拖 → 視窗頂端貼著終點往下長；往上拖 → 往上長
        let below = end.y - gap - size.height
        let above = end.y + gap
        var y = end.y <= start.y ? below : above
        if y < visible.minY { y = above }
        if y + size.height > visible.maxY { y = below }
        x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        y = min(max(y, visible.minY + 8), visible.maxY - size.height - 8)
        return NSPoint(x: x, y: y)
    }

    /// 對話變長時重算高度：頂端固定不動往下長，碰到螢幕底就整個往上推
    private func fitContent() {
        guard let content = contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        guard abs(size.height - frame.height) > 0.5 else { return }
        var rect = NSRect(x: frame.minX, y: frame.maxY - size.height, width: frame.width, height: size.height)
        if let visible = screen?.visibleFrame {
            if rect.minY < visible.minY + 8 { rect.origin.y = visible.minY + 8 }
            if rect.maxY > visible.maxY - 8 { rect.origin.y = max(visible.maxY - 8 - rect.height, visible.minY + 8) }
        }
        setFrame(rect, display: true)
        invalidateShadow()
    }

    /// 標註完換成標註後的縮圖（大小不變）
    func updateImage(_ image: NSImage) { imageView.image = image }

    /// 在縮圖上短暫顯示一句提示
    func flash(_ text: String) {
        statusHide?.cancel()
        statusLabel.stringValue = text
        statusPill.isHidden = false
        let work = DispatchWorkItem { [weak self] in self?.statusPill.isHidden = true }
        statusHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    // MARK: - 鍵盤

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { closePanel(); return } // Esc
        super.keyDown(with: event)
    }

    /// 選取回答文字時焦點在文字欄位上，Esc 會走到這裡
    override func cancelOperation(_ sender: Any?) { closePanel() }

    /// 目前焦點所在的文字區（對話輸入框，或被選取的回答）
    private var focusedText: NSTextView? { firstResponder as? NSTextView }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        // 選單列 App 沒有「編輯」選單，貼上／剪下／全選／還原要自己接給文字區
        if let text = focusedText {
            switch event.charactersIgnoringModifiers {
            case "c" where text.selectedRange().length > 0: text.copy(nil); return true
            case "v" where text.isEditable: text.paste(nil); return true
            case "x" where text.isEditable: text.cut(nil); return true
            case "a": text.selectAll(nil); return true
            case "z" where text.isEditable: text.undoManager?.undo(); return true
            default: break
            }
        }
        switch event.charactersIgnoringModifiers {
        case "c": copyImage(); return true
        case "s": saveImage(); return true
        case "t": ocrImage(); return true
        case "e": annotateImage(); return true
        case "w": closePanel(); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    // MARK: - 動作

    @objc private func copyImage() { onCopy?() }
    @objc private func saveImage() { onSave?() }
    @objc private func ocrImage() { onOCR?() }
    @objc private func annotateImage() { onAnnotate?() }
    @objc private func closePanel() { close() }

    // MARK: - 版面

    /// 縮圖最大 320×220 點，維持比例
    static func fittedSize(for size: NSSize) -> NSSize {
        guard size.width > 0, size.height > 0 else { return NSSize(width: 240, height: 140) }
        let scale = min(320 / size.width, 220 / size.height, 1)
        return NSSize(width: max(size.width * scale, 40), height: max(size.height * scale, 30))
    }

    /// 可伸縮的圓角遮罩：四角固定、中間拉伸，任何視窗大小都適用
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    private static func button(_ title: String, symbol: String, tip: String,
                               target: AnyObject, action: Selector) -> NSButton {
        let b = NSButton(title: title, image: NSImage(systemSymbolName: symbol, accessibilityDescription: title)!,
                         target: target, action: action)
        b.imagePosition = .imageLeading
        b.imageHugsTitle = true
        b.bezelStyle = .recessed
        b.controlSize = .large
        b.translatesAutoresizingMaskIntoConstraints = false
        b.heightAnchor.constraint(equalToConstant: 32).isActive = true
        b.toolTip = tip
        b.refusesFirstResponder = true
        return b
    }
}
