import AppKit
import OCRCore

/// 預覽視窗下方的對話框：上面是模型名稱和「翻成繁中」，中間是對話紀錄，下面是輸入框。
/// 只負責畫面；送出後誰去問模型由 ChatController 決定
final class ChatView: NSView {
    var onSend: ((_ question: String, _ shownAs: String) -> Void)?
    var onCopyAnswer: ((String) -> Void)?
    var onEscape: (() -> Void)?
    /// 內容高度變了，請面板重新算大小
    var onResize: (() -> Void)?

    static let translateLabel = "翻成繁中"
    private let contentWidth: CGFloat
    private let maxHistoryHeight: CGFloat = 300

    private let history = NSStackView()
    private let historyScroll = NSScrollView()
    private var historyHeight: NSLayoutConstraint!
    private let input = ChatTextView()
    private let translateButton: NSButton
    private(set) var busy = false

    init(width: CGFloat, modelName: String, isLocal: Bool, placeholder: String) {
        contentWidth = width
        translateButton = NSButton(title: Self.translateLabel, target: nil, action: nil)
        super.init(frame: .zero)

        // 上方：模型名稱＋本機／雲端標籤，右邊是快捷按鈕
        let name = NSTextField(labelWithString: modelName)
        name.font = .systemFont(ofSize: 11, weight: .medium)
        name.textColor = .secondaryLabelColor
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let badge = Self.badge(isLocal ? "本機" : "雲端", color: isLocal ? .systemGreen : .systemOrange)
        badge.toolTip = isLocal ? "截圖不會離開這台 Mac" : "截圖會送到網路上的模型"

        translateButton.target = self
        translateButton.action = #selector(translate)
        translateButton.bezelStyle = .recessed
        translateButton.controlSize = .small
        translateButton.font = .systemFont(ofSize: 11)
        translateButton.image = NSImage(systemSymbolName: "character.bubble", accessibilityDescription: nil)
        translateButton.imagePosition = .imageLeading
        translateButton.refusesFirstResponder = true
        translateButton.toolTip = "把截圖裡的文字翻成繁體中文"

        let header = NSStackView(views: [name, badge, NSView(), translateButton])
        header.spacing = 6

        // 中間：對話紀錄，超過 maxHistoryHeight 就在裡面捲動
        history.orientation = .vertical
        history.alignment = .leading
        history.spacing = 8
        history.edgeInsets = NSEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)
        let document = FlippedView()
        document.addSubview(history)
        history.translatesAutoresizingMaskIntoConstraints = false
        historyScroll.documentView = document
        historyScroll.drawsBackground = false
        historyScroll.hasVerticalScroller = true
        historyScroll.autohidesScrollers = true
        historyScroll.scrollerStyle = .overlay
        document.translatesAutoresizingMaskIntoConstraints = false

        // 下方：輸入框
        input.placeholder = placeholder
        input.onSubmit = { [weak self] in self?.submit() }
        input.onEscape = { [weak self] in self?.onEscape?() }
        let inputScroll = NSScrollView()
        inputScroll.documentView = input
        inputScroll.hasVerticalScroller = true
        inputScroll.autohidesScrollers = true
        inputScroll.borderType = .noBorder
        inputScroll.drawsBackground = false
        // 外框用 NSBox 畫：layer 的 cgColor 不會跟著深淺色切換，深色模式下框線幾乎看不見
        let inputBox = NSBox()
        inputBox.boxType = .custom
        inputBox.cornerRadius = 7
        inputBox.borderWidth = 1
        inputBox.borderColor = .tertiaryLabelColor
        inputBox.fillColor = .controlBackgroundColor
        inputBox.contentViewMargins = .zero
        inputBox.contentView = inputScroll
        input.minSize = NSSize(width: 0, height: 0)
        input.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        input.isVerticallyResizable = true
        input.autoresizingMask = [.width]
        input.textContainer?.widthTracksTextView = true
        input.textContainerInset = NSSize(width: 4, height: 6)
        input.font = .systemFont(ofSize: 13)
        input.isRichText = false
        input.allowsUndo = true
        input.drawsBackground = false
        input.isAutomaticQuoteSubstitutionEnabled = false

        for v in [header, historyScroll, inputBox] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        historyHeight = historyScroll.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 22),

            historyScroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            historyScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            historyScroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            historyHeight,

            document.leadingAnchor.constraint(equalTo: historyScroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: historyScroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: historyScroll.contentView.topAnchor),
            history.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            history.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            history.topAnchor.constraint(equalTo: document.topAnchor),
            history.bottomAnchor.constraint(equalTo: document.bottomAnchor),

            inputBox.topAnchor.constraint(equalTo: historyScroll.bottomAnchor, constant: 8),
            inputBox.leadingAnchor.constraint(equalTo: leadingAnchor),
            inputBox.trailingAnchor.constraint(equalTo: trailingAnchor),
            inputBox.heightAnchor.constraint(equalToConstant: 46),
            inputBox.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 有沒有送出過訊息（送出過之後，按複製／儲存就不自動關閉預覽）
    var started: Bool { !history.arrangedSubviews.isEmpty }

    func setBusy(_ busy: Bool) {
        self.busy = busy
        translateButton.isEnabled = !busy
    }

    // MARK: - 對話紀錄

    func appendQuestion(_ text: String) {
        let label = Self.wrapping(text, width: contentWidth - 16, size: 12, color: .labelColor)
        let bubble = NSView()
        bubble.wantsLayer = true
        bubble.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.12).cgColor
        bubble.layer?.cornerRadius = 7
        bubble.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 5),
            label.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -5),
        ])
        append(bubble)
    }

    /// 開始一則回答，回傳的 row 之後用來更新文字或顯示錯誤
    func beginAnswer() -> AnswerRow {
        let row = AnswerRow(width: contentWidth)
        row.onCopy = { [weak self] text in self?.onCopyAnswer?(text) }
        row.onChange = { [weak self] in self?.contentChanged() }
        append(row)
        return row
    }

    /// 灰色小字提示（例如「這個模型不看圖，已改送文字」）
    func appendNotice(_ text: String) {
        append(Self.wrapping(text, width: contentWidth, size: 11, color: .tertiaryLabelColor))
    }

    func remove(_ row: NSView) {
        history.removeArrangedSubview(row)
        row.removeFromSuperview()
        contentChanged()
    }

    private func append(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        history.addArrangedSubview(view)
        view.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        contentChanged()
    }

    private func contentChanged() {
        history.layoutSubtreeIfNeeded()
        historyHeight.constant = min(history.fittingSize.height, maxHistoryHeight)
        onResize?()
        // 新內容在最下面
        if let document = historyScroll.documentView {
            document.scroll(NSPoint(x: 0, y: max(document.bounds.height - historyScroll.contentView.bounds.height, 0)))
        }
    }

    // MARK: - 送出

    func focusInput() { window?.makeFirstResponder(input) }

    private func submit() {
        let text = input.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !text.isEmpty else { return }
        input.string = ""
        input.needsDisplay = true
        onSend?(text, text)
    }

    @objc private func translate() {
        guard !busy else { return }
        onSend?(ChatPrompt.translate, Self.translateLabel)
    }

    // MARK: - 元件

    static func wrapping(_ text: String, width: CGFloat, size: CGFloat, color: NSColor) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: size)
        label.textColor = color
        label.isSelectable = true
        label.preferredMaxLayoutWidth = width
        return label
    }

    private static func badge(_ text: String, color: NSColor) -> NSView {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 10, weight: .semibold)
        label.textColor = color
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 4
        box.layer?.borderWidth = 1
        box.layer?.borderColor = color.withAlphaComponent(0.6).cgColor
        box.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            box.heightAnchor.constraint(equalToConstant: 16),
        ])
        return box
    }
}

/// 一則 AI 回答：文字＋右上角「複製」；失敗時改成紅字＋「重試」
final class AnswerRow: NSView {
    var onCopy: ((String) -> Void)?
    var onRetry: (() -> Void)?
    var onChange: (() -> Void)?

    private let label: NSTextField
    private let copyButton: NSButton
    private let retryButton: NSButton
    private(set) var text = ""

    init(width: CGFloat) {
        label = ChatView.wrapping("…", width: width - 26, size: 13, color: .secondaryLabelColor)
        copyButton = NSButton(image: NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "複製回答")!,
                              target: nil, action: nil)
        retryButton = NSButton(title: "重試", target: nil, action: nil)
        super.init(frame: .zero)

        copyButton.target = self
        copyButton.action = #selector(copy(_:))
        copyButton.isBordered = false
        copyButton.contentTintColor = .secondaryLabelColor
        copyButton.toolTip = "複製這則回答"
        copyButton.refusesFirstResponder = true
        copyButton.isHidden = true

        retryButton.target = self
        retryButton.action = #selector(retry)
        retryButton.bezelStyle = .recessed
        retryButton.controlSize = .small
        retryButton.refusesFirstResponder = true
        retryButton.isHidden = true

        for v in [label, copyButton, retryButton] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -26),
            copyButton.topAnchor.constraint(equalTo: topAnchor),
            copyButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            copyButton.widthAnchor.constraint(equalToConstant: 18),
            copyButton.heightAnchor.constraint(equalToConstant: 18),
            retryButton.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 4),
            retryButton.leadingAnchor.constraint(equalTo: leadingAnchor),
        ])
        // 有「重試」時底部接在按鈕下面，沒有時接在文字下面
        bottomToLabel = label.bottomAnchor.constraint(equalTo: bottomAnchor)
        bottomToRetry = retryButton.bottomAnchor.constraint(equalTo: bottomAnchor)
        bottomToLabel.isActive = true
    }

    private var bottomToLabel: NSLayoutConstraint!
    private var bottomToRetry: NSLayoutConstraint!

    required init?(coder: NSCoder) { fatalError() }

    func update(_ text: String) {
        self.text = text
        label.textColor = .labelColor
        label.stringValue = text.isEmpty ? "…" : text
        onChange?()
    }

    func finish() {
        copyButton.isHidden = text.isEmpty
    }

    func fail(_ message: String, canRetry: Bool) {
        label.textColor = .systemRed
        label.stringValue = message
        copyButton.isHidden = true
        retryButton.isHidden = !canRetry
        bottomToLabel.isActive = !canRetry
        bottomToRetry.isActive = canRetry
        onChange?()
    }

    @objc private func copy(_ sender: Any?) { onCopy?(text) }
    @objc private func retry() { onRetry?() }
}

/// 對話紀錄由上往下排
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// 輸入框：Enter 送出、Shift／Option+Enter 換行、Esc 關閉預覽。
/// 注音／倉頡選字中（有 marked text）的 Enter 和 Esc 交給輸入法，不能攔
final class ChatTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onEscape: (() -> Void)?
    var placeholder = ""

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText() {
            if event.keyCode == 53 { onEscape?(); return }
            if event.keyCode == 36 || event.keyCode == 76 { // Return、數字鍵盤 Enter
                if event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.option) {
                    insertNewlineIgnoringFieldEditor(nil)
                } else {
                    onSubmit?()
                }
                return
            }
        }
        super.keyDown(with: event)
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText() else { return }
        let padding = textContainer?.lineFragmentPadding ?? 5
        let origin = NSPoint(x: textContainerOrigin.x + padding, y: textContainerOrigin.y)
        (placeholder as NSString).draw(at: origin, withAttributes: [
            .font: font ?? .systemFont(ofSize: 13), .foregroundColor: NSColor.placeholderTextColor,
        ])
    }
}
