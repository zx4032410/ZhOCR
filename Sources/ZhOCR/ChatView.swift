import AppKit
import QuartzCore
import OCRCore

/// 對齊《UI 動畫與微互動選型指南（transitions.dev）》的 Motion Tokens
enum MotionTokens {
    /// 150ms Quick：狀態還原／關閉（遵守「開關不對稱原則」：還原比開啟快）
    static let quick: CFTimeInterval = 0.15
    /// 250ms Fast：圖示切換（Icon swap）、完成打勾（Success check）
    static let fast: CFTimeInterval = 0.25

    /// cubic-bezier(0.22, 1, 0.36, 1) Smooth ease out
    static var smoothEaseOut: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
    }
    /// ease-in-out：圖示切換還原
    static var easeInOut: CAMediaTimingFunction {
        CAMediaTimingFunction(name: .easeInEaseOut)
    }
    /// cubic-bezier(0.34, 1.36, 0.64, 1) Bouncy overshoot：成功打勾、點擊彈出回饋
    static var bouncyOvershoot: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.34, 1.36, 0.64, 1)
    }

    /// 無障礙檢查：對應 @media (prefers-reduced-motion: reduce)
    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// 繞視圖中心點的縮放矩陣（不改動 anchorPoint，避免干擾 AppKit 版面定位）
    static func centerScale(_ bounds: NSRect, scale: CGFloat) -> CATransform3D {
        let cx = bounds.midX
        let cy = bounds.midY
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, cx, cy, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        t = CATransform3DTranslate(t, -cx, -cy, 0)
        return t
    }

    /// Icon swap 動畫：pop = true 用於點擊觸發（250ms + Bouncy overshoot），pop = false 用於狀態還原（150ms + Ease in out）
    static func animateIconSwap(on view: NSView, pop: Bool) {
        guard !reduceMotion else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        layer.removeAnimation(forKey: "iconSwap")

        let duration = pop ? fast : quick
        let timing = pop ? bouncyOvershoot : easeInOut
        let startScale: CGFloat = pop ? 0.74 : 0.90

        let scaleAnim = CABasicAnimation(keyPath: "transform")
        scaleAnim.fromValue = NSValue(caTransform3D: centerScale(view.bounds, scale: startScale))
        scaleAnim.toValue = NSValue(caTransform3D: CATransform3DIdentity)

        let fadeAnim = CABasicAnimation(keyPath: "opacity")
        fadeAnim.fromValue = pop ? 0.35 : 0.55
        fadeAnim.toValue = 1.0

        let group = CAAnimationGroup()
        group.animations = [scaleAnim, fadeAnim]
        group.duration = duration
        group.timingFunction = timing
        layer.add(group, forKey: "iconSwap")
    }

    /// 翻譯進行中的微光脈動（Linear 呼吸循環），無障礙模式下不閃爍
    static func startPulse(on view: NSView) {
        guard !reduceMotion else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1.0
        pulse.toValue = 0.45
        pulse.duration = 0.6
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .linear)
        layer.add(pulse, forKey: "busyPulse")
    }

    static func stopPulse(on view: NSView) {
        view.layer?.removeAnimation(forKey: "busyPulse")
        view.layer?.opacity = 1.0
    }
}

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
    private var inputHeight: NSLayoutConstraint!
    private let input = ChatTextView()
    private let translateButton: NSButton
    private var isTranslating = false
    private(set) var busy = false

    private static var translateSymbol: NSImage {
        NSImage(systemSymbolName: "translate", accessibilityDescription: translateLabel)
            ?? NSImage(systemSymbolName: "character.bubble", accessibilityDescription: translateLabel)!
    }

    private static var translatingSymbol: NSImage {
        NSImage(systemSymbolName: "ellipsis.bubble", accessibilityDescription: "翻譯中")
            ?? translateSymbol
    }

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

        translateButton.title = ""
        translateButton.image = Self.translateSymbol
        translateButton.imagePosition = .imageOnly
        translateButton.target = self
        translateButton.action = #selector(translate)
        translateButton.bezelStyle = .recessed
        translateButton.controlSize = .small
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
        input.onTextChange = { [weak self] in self?.updateInputHeight() }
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
        inputHeight = inputBox.heightAnchor.constraint(equalToConstant: 30)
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
            inputHeight,
            inputBox.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 有沒有送出過訊息（送出過之後，按複製／儲存就不自動關閉預覽）
    var started: Bool { !history.arrangedSubviews.isEmpty }

    func setBusy(_ busy: Bool) {
        self.busy = busy
        if busy {
            if isTranslating {
                // 翻譯進行中：維持亮起與呼吸脈動回饋，不讓 isEnabled = false 把圖示洗成死灰
                translateButton.image = Self.translatingSymbol
                translateButton.contentTintColor = .controlAccentColor
                MotionTokens.startPulse(on: translateButton)
            } else {
                translateButton.isEnabled = false
            }
        } else {
            translateButton.isEnabled = true
            if isTranslating {
                isTranslating = false
                MotionTokens.stopPulse(on: translateButton)
                translateButton.image = Self.translateSymbol
                translateButton.contentTintColor = nil
                MotionTokens.animateIconSwap(on: translateButton, pop: false)
            }
        }
    }

    // MARK: - 對話紀錄

    func appendQuestion(_ text: String) {
        let font = NSFont.systemFont(ofSize: 12)
        let maxTextWidth = contentWidth - 48
        let measuredWidth = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        let label = Self.wrapping(text, width: min(measuredWidth + 2, maxTextWidth), size: 12, color: .labelColor)

        let bubble = NSBox()
        bubble.boxType = .custom
        bubble.cornerRadius = 10
        bubble.borderWidth = 0
        bubble.fillColor = .quaternaryLabelColor
        bubble.contentViewMargins = .zero
        bubble.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false

        let row = NSView()
        row.addSubview(bubble)
        bubble.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 5),
            label.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -5),

            bubble.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            bubble.leadingAnchor.constraint(greaterThanOrEqualTo: row.leadingAnchor, constant: 28),
            bubble.topAnchor.constraint(equalTo: row.topAnchor),
            bubble.bottomAnchor.constraint(equalTo: row.bottomAnchor),
        ])
        append(row)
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
        updateInputHeight()
        onSend?(text, text)
    }

    private func updateInputHeight() {
        guard !input.string.isEmpty,
              let layoutManager = input.layoutManager,
              let container = input.textContainer else {
            if abs(inputHeight.constant - 30) > 0.5 {
                inputHeight.constant = 30
                onResize?()
            }
            return
        }
        layoutManager.ensureLayout(for: container)
        let used = layoutManager.usedRect(for: container).height
        let target = min(max(ceil(used + input.textContainerInset.height * 2 + 2), 30), 82)
        if abs(inputHeight.constant - target) > 0.5 {
            inputHeight.constant = target
            onResize?()
        }
    }

    @objc private func translate() {
        guard !busy else { return }
        isTranslating = true
        MotionTokens.animateIconSwap(on: translateButton, pop: true)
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

/// 一則 AI 回答：文字吃滿整行寬度（支援輕量 Markdown 粗體與圓點清單）。
/// 短單行回答的「複製」直接接在句尾不換行；多行回答則放在右下角；失敗時改成紅字＋「重試」
final class AnswerRow: NSView {
    var onCopy: ((String) -> Void)?
    var onRetry: (() -> Void)?
    var onChange: (() -> Void)?

    private let rowWidth: CGFloat
    private let label: NSTextField
    private let copyButton: NSButton
    private let retryButton: NSButton
    private var copyResetWork: DispatchWorkItem?
    private(set) var text = ""

    private static var copySymbol: NSImage {
        NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "複製回答")!
    }

    private static var checkSymbol: NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .bold)
        return NSImage(systemSymbolName: "checkmark", accessibilityDescription: "已複製")?
            .withSymbolConfiguration(config) ?? copySymbol
    }

    private var labelFullTrailing: NSLayoutConstraint!
    private var copyInlineLeading: NSLayoutConstraint!
    private var copyInlineCenterY: NSLayoutConstraint!
    private var copyBelowTop: NSLayoutConstraint!
    private var copyBelowTrailing: NSLayoutConstraint!
    private var bottomToLabel: NSLayoutConstraint!
    private var bottomToCopy: NSLayoutConstraint!
    private var bottomToRetry: NSLayoutConstraint!

    init(width: CGFloat) {
        rowWidth = width
        label = ChatView.wrapping("…", width: width, size: 13, color: .secondaryLabelColor)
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
        labelFullTrailing = label.trailingAnchor.constraint(equalTo: trailingAnchor)
        copyInlineLeading = copyButton.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 6)
        copyInlineCenterY = copyButton.centerYAnchor.constraint(equalTo: label.centerYAnchor)
        copyBelowTop = copyButton.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 2)
        copyBelowTrailing = copyButton.trailingAnchor.constraint(equalTo: trailingAnchor)

        bottomToLabel = label.bottomAnchor.constraint(equalTo: bottomAnchor)
        bottomToCopy = copyButton.bottomAnchor.constraint(equalTo: bottomAnchor)
        bottomToRetry = retryButton.bottomAnchor.constraint(equalTo: bottomAnchor)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            labelFullTrailing,
            copyButton.widthAnchor.constraint(equalToConstant: 18),
            copyButton.heightAnchor.constraint(equalToConstant: 18),
            retryButton.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 4),
            retryButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomToLabel,
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(_ text: String) {
        self.text = text
        label.preferredMaxLayoutWidth = rowWidth
        labelFullTrailing.isActive = true
        if text.isEmpty {
            label.textColor = .secondaryLabelColor
            label.stringValue = "…"
        } else {
            label.attributedStringValue = Self.formatMarkdown(text)
        }
        onChange?()
    }

    func finish() {
        let hasText = !text.isEmpty
        copyButton.isHidden = !hasText
        bottomToRetry.isActive = false
        guard hasText else {
            bottomToCopy.isActive = false
            bottomToLabel.isActive = true
            onChange?()
            return
        }
        let singleLineWidth = ceil(label.attributedStringValue.size().width)
        let isShortSingleLine = !text.contains("\n") && singleLineWidth <= rowWidth - 26
        if isShortSingleLine {
            label.preferredMaxLayoutWidth = singleLineWidth + 2
            labelFullTrailing.isActive = false
            copyBelowTop.isActive = false
            copyBelowTrailing.isActive = false
            copyInlineLeading.isActive = true
            copyInlineCenterY.isActive = true
            bottomToCopy.isActive = false
            bottomToLabel.isActive = true
        } else {
            label.preferredMaxLayoutWidth = rowWidth
            labelFullTrailing.isActive = true
            copyInlineLeading.isActive = false
            copyInlineCenterY.isActive = false
            copyBelowTop.isActive = true
            copyBelowTrailing.isActive = true
            bottomToLabel.isActive = false
            bottomToCopy.isActive = true
        }
        onChange?()
    }

    func fail(_ message: String, canRetry: Bool) {
        label.preferredMaxLayoutWidth = rowWidth
        labelFullTrailing.isActive = true
        label.textColor = .systemRed
        label.stringValue = message
        copyButton.isHidden = true
        retryButton.isHidden = !canRetry
        copyInlineLeading.isActive = false
        copyInlineCenterY.isActive = false
        copyBelowTop.isActive = false
        copyBelowTrailing.isActive = false
        bottomToCopy.isActive = false
        bottomToLabel.isActive = !canRetry
        bottomToRetry.isActive = canRetry
        onChange?()
    }

    private static func formatMarkdown(_ raw: String) -> NSAttributedString {
        let regular = NSFont.systemFont(ofSize: 13)
        let bold = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let result = NSMutableAttributedString()
        for span in ChatMarkdown.parse(raw) {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: span.isBold ? bold : regular,
                .foregroundColor: NSColor.labelColor,
            ]
            result.append(NSAttributedString(string: span.text, attributes: attrs))
        }
        return result
    }

    @objc private func copy(_ sender: Any?) {
        onCopy?(text)
        copyResetWork?.cancel()
        copyButton.image = Self.checkSymbol
        copyButton.contentTintColor = .systemGreen
        MotionTokens.animateIconSwap(on: copyButton, pop: true)

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.copyButton.image = Self.copySymbol
            self.copyButton.contentTintColor = .secondaryLabelColor
            MotionTokens.animateIconSwap(on: self.copyButton, pop: false)
        }
        copyResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }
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
    var onTextChange: (() -> Void)?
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
        onTextChange?()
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
