import AppKit
import OCRCore

// 標註編輯視窗：預覽視窗按「標註」（⌘E）打開。設計理由見 docs/annotation.md

extension AnnotationTool {
    var title: String {
        switch self {
        case .arrow: "箭頭"
        case .rectangle: "方框"
        case .text: "文字"
        case .highlight: "螢光筆"
        case .mosaic: "馬賽克"
        }
    }

    var symbol: String {
        switch self {
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .text: "textformat"
        case .highlight: "highlighter"
        case .mosaic: "checkerboard.rectangle"
        }
    }

    /// 單鍵切換工具（取工具英文名稱的字母：Arrow、Rect、Text、Highlight、Mosaic）
    var key: String {
        switch self {
        case .arrow: "a"
        case .rectangle: "r"
        case .text: "t"
        case .highlight: "h"
        case .mosaic: "m"
        }
    }
}

extension AnnotationColor {
    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
}

final class AnnotationEditor: NSWindowController, NSWindowDelegate {
    /// 視窗關掉（完成、Esc、紅色關閉鈕）時把目前的標註交回去；關掉一律保留，不想要就 ⌘Z
    var onFinish: (([Annotation]) -> Void)?

    let canvas: AnnotationCanvas
    private let tools: NSSegmentedControl
    private var swatches: [(color: AnnotationColor, button: NSButton)] = []
    private let undoButton: NSButton
    private let redoButton: NSButton
    private var finished = false
    /// 箭頭／方框／文字共用一個顏色；螢光筆另外記，預設黃色
    private var drawColor = AnnotationColor.red
    private var highlightColor = AnnotationColor.yellow

    private static let palette: [(AnnotationColor, String)] = [
        (.red, "紅"), (.yellow, "黃"), (.green, "綠"), (.blue, "藍"), (.black, "黑"), (.white, "白"),
    ]

    init(base: CGImage, scale: CGFloat, annotations: [Annotation], screen: NSScreen?) {
        canvas = AnnotationCanvas(base: base, scale: scale, annotations: annotations)
        tools = NSSegmentedControl(labels: AnnotationTool.allCases.map(\.title), trackingMode: .selectOne,
                                   target: nil, action: nil)
        undoButton = NSButton(image: NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: "復原")!,
                              target: nil, action: nil)
        redoButton = NSButton(image: NSImage(systemSymbolName: "arrow.uturn.forward", accessibilityDescription: "重做")!,
                              target: nil, action: nil)

        let window = EditorWindow(contentRect: .zero, styleMask: [.titled, .closable, .resizable],
                                  backing: .buffered, defer: false)
        window.title = "標註"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 600, height: 320)
        super.init(window: window)
        window.editor = self
        window.delegate = self

        // 工具列
        for (i, tool) in AnnotationTool.allCases.enumerated() {
            tools.setImage(NSImage(systemSymbolName: tool.symbol, accessibilityDescription: tool.title), forSegment: i)
            tools.setToolTip("\(tool.title)（\(tool.key.uppercased())）", forSegment: i)
        }
        tools.target = self
        tools.action = #selector(toolClicked)
        tools.selectedSegment = 0

        for (color, name) in Self.palette {
            let b = NSButton(image: NSImage(), target: self, action: #selector(colorClicked))
            b.isBordered = false
            b.toolTip = name
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: 22).isActive = true
            b.heightAnchor.constraint(equalToConstant: 22).isActive = true
            swatches.append((color, b))
        }
        let colorStack = NSStackView(views: swatches.map(\.button))
        colorStack.spacing = 4

        undoButton.target = self; undoButton.action = #selector(undo)
        undoButton.toolTip = "復原（⌘Z）"
        redoButton.target = self; redoButton.action = #selector(redo)
        redoButton.toolTip = "重做（⇧⌘Z）"
        for b in [undoButton, redoButton] { b.bezelStyle = .rounded; b.refusesFirstResponder = true }

        let done = NSButton(title: "完成", target: self, action: #selector(finish))
        done.bezelStyle = .rounded
        done.bezelColor = .controlAccentColor
        done.toolTip = "回到預覽（Enter／Esc）"
        done.refusesFirstResponder = true
        tools.refusesFirstResponder = true

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let bar = NSStackView(views: [tools, colorStack, spacer, undoButton, redoButton, done])
        bar.spacing = 14
        bar.setCustomSpacing(4, after: undoButton)
        bar.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)

        let separator = NSBox()
        separator.boxType = .separator

        let content = NSView()
        for v in [bar, separator, canvas] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: content.topAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            separator.topAnchor.constraint(equalTo: bar.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            canvas.topAnchor.constraint(equalTo: separator.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window.contentView = content

        canvas.onChange = { [weak self] in self?.updateButtons() }
        canvas.onFinish = { [weak self] in self?.finish() }
        canvas.onToolShortcut = { [weak self] tool in self?.select(tool) }
        canvas.onUndo = { [weak self] in self?.undo() }
        canvas.onRedo = { [weak self] in self?.redo() }
        select(.arrow)
        updateButtons()

        // 截圖用實際大小顯示，放不下就縮到螢幕的 90%
        let toolbarHeight = bar.fittingSize.height + 1
        let imageSize = NSSize(width: CGFloat(base.width) / scale, height: CGFloat(base.height) / scale)
        let visible = (screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(
            width: min(max(imageSize.width + 2 * AnnotationCanvas.margin, window.minSize.width, bar.fittingSize.width),
                       visible.width * 0.9),
            height: min(max(imageSize.height + 2 * AnnotationCanvas.margin + toolbarHeight, window.minSize.height),
                        visible.height * 0.9))
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: visible.midX - window.frame.width / 2,
                                      y: visible.midY - window.frame.height / 2))
    }

    required init?(coder: NSCoder) { fatalError() }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(canvas)
    }

    func windowWillClose(_ notification: Notification) {
        canvas.commitText()
        guard !finished else { return }
        finished = true
        onFinish?(canvas.history.items)
    }

    // MARK: - 動作

    @objc func finish() { window?.close() }

    @objc func undo() { canvas.undo() }
    @objc func redo() { canvas.redo() }

    @objc private func toolClicked() {
        select(AnnotationTool.allCases[tools.selectedSegment])
    }

    @objc private func colorClicked(_ sender: NSButton) {
        guard let color = swatches.first(where: { $0.button === sender })?.color else { return }
        if canvas.tool == .highlight { highlightColor = color } else { drawColor = color }
        canvas.color = color
        updateSwatches()
    }

    func select(_ tool: AnnotationTool) {
        canvas.tool = tool
        tools.selectedSegment = AnnotationTool.allCases.firstIndex(of: tool) ?? 0
        canvas.color = tool == .highlight ? highlightColor : drawColor
        updateSwatches()
    }

    private func updateButtons() {
        undoButton.isEnabled = canvas.history.canUndo
        redoButton.isEnabled = canvas.history.canRedo
    }

    /// 選中的顏色外面加一圈；馬賽克不用顏色，色票變淡
    private func updateSwatches() {
        let enabled = canvas.tool != .mosaic
        for (color, button) in swatches {
            let selected = enabled && color == canvas.color
            button.image = NSImage(size: NSSize(width: 22, height: 22), flipped: false) { rect in
                if selected {
                    NSColor.controlAccentColor.setStroke()
                    let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
                    ring.lineWidth = 2
                    ring.stroke()
                }
                let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 4.5, dy: 4.5))
                color.nsColor.setFill()
                dot.fill()
                NSColor.separatorColor.setStroke()
                dot.lineWidth = 0.5
                dot.stroke()
                return true
            }
            button.isEnabled = enabled
            button.alphaValue = enabled ? 1 : 0.35
        }
    }
}

/// 選單列 App 沒有「編輯」選單：⌘Z、文字輸入時的 ⌘V／⌘C 等都要自己接
private final class EditorWindow: NSWindow {
    weak var editor: AnnotationEditor?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == .command, let text = firstResponder as? NSTextView {
            switch key {
            case "c": text.copy(nil); return true
            case "v": text.paste(nil); return true
            case "x": text.cut(nil); return true
            case "a": text.selectAll(nil); return true
            case "z": text.undoManager?.undo(); return true
            default: break
            }
        }
        switch (flags, key) {
        case (.command, "z"): editor?.undo(); return true
        case ([.command, .shift], "z"): editor?.redo(); return true
        case (.command, "w"): editor?.finish(); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }
}

/// 畫布：截圖置中顯示，滑鼠拖曳畫標註。畫面直接呼叫 AnnotationRenderer，跟輸出的圖同一套畫法
final class AnnotationCanvas: NSView, NSTextFieldDelegate {
    static let margin: CGFloat = 16

    let base: CGImage
    let scale: CGFloat
    private(set) var history: AnnotationHistory

    var tool: AnnotationTool = .arrow {
        didSet {
            commitText()
            window?.invalidateCursorRects(for: self)
        }
    }
    var color: AnnotationColor = .red {
        didSet { textField?.textColor = color.nsColor }
    }

    var onChange: (() -> Void)?
    var onFinish: (() -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var onToolShortcut: ((AnnotationTool) -> Void)?

    /// 拖曳中、還沒放開的那一個
    private var drawing: Annotation?
    private var textField: NSTextField?
    private var textAnchor = CGPoint.zero

    init(base: CGImage, scale: CGFloat, annotations: [Annotation]) {
        self.base = base
        self.scale = scale
        history = AnnotationHistory(annotations)
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    // MARK: - 座標

    /// 截圖在畫布上的位置：放得下就用實際大小（1 點 = scale 像素），放不下等比縮小，置中
    var imageRect: CGRect {
        let pointSize = CGSize(width: CGFloat(base.width) / scale, height: CGFloat(base.height) / scale)
        let area = bounds.insetBy(dx: Self.margin, dy: Self.margin)
        let fit = max(min(1, area.width / pointSize.width, area.height / pointSize.height), 0.01)
        let size = CGSize(width: pointSize.width * fit, height: pointSize.height * fit)
        return CGRect(x: (bounds.midX - size.width / 2).rounded(), y: (bounds.midY - size.height / 2).rounded(),
                      width: size.width, height: size.height)
    }

    /// 1 個圖片像素在畫面上是幾點
    private var zoom: CGFloat { imageRect.width / CGFloat(base.width) }

    private func toImage(_ p: NSPoint) -> CGPoint {
        let r = imageRect
        return CGPoint(x: (min(max(p.x, r.minX), r.maxX) - r.minX) / zoom,
                       y: (min(max(p.y, r.minY), r.maxY) - r.minY) / zoom)
    }

    private func toView(_ p: CGPoint) -> NSPoint {
        NSPoint(x: imageRect.minX + p.x * zoom, y: imageRect.minY + p.y * zoom)
    }

    // MARK: - 繪製

    override func draw(_ dirtyRect: NSRect) {
        NSColor.underPageBackgroundColor.setFill()
        bounds.fill()
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = imageRect
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 8, color: CGColor(gray: 0, alpha: 0.3))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(r)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.clip(to: r)
        ctx.translateBy(x: r.minX, y: r.minY)
        ctx.scaleBy(x: zoom, y: zoom)
        ctx.interpolationQuality = .high
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        AnnotationRenderer.draw(history.items + (drawing.map { [$0] } ?? []), base: base, in: ctx)
        ctx.restoreGState()
    }

    override func resetCursorRects() {
        addCursorRect(imageRect, cursor: tool == .text ? .iBeam : .crosshair)
    }

    // MARK: - 滑鼠

    override func mouseDown(with event: NSEvent) {
        let wasTyping = textField != nil
        commitText()
        window?.makeFirstResponder(self)
        let p = toImage(convert(event.locationInWindow, from: nil))
        if tool == .text {
            // 打字中點別處只是結束這段文字，再點一下才開新的
            if !wasTyping { beginText(at: p) }
            return
        }
        drawing = Annotation(tool: tool, start: p, end: p, color: color, scale: scale)
    }

    override func mouseDragged(with event: NSEvent) {
        guard var d = drawing else { return }
        var p = toImage(convert(event.locationInWindow, from: nil))
        if event.modifierFlags.contains(.shift) { p = Annotation.constrained(p, from: d.start, tool: d.tool) }
        d.end = p
        drawing = d
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let d = drawing else { return }
        drawing = nil
        if d.isMeaningful {
            history.add(d)
            onChange?()
        }
        needsDisplay = true
    }

    // MARK: - 鍵盤

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        switch event.keyCode {
        case 53, 36, 76: onFinish?(); return // Esc、Return、Enter
        default: break
        }
        if flags.isEmpty, let key = event.charactersIgnoringModifiers?.lowercased(),
           let tool = AnnotationTool.allCases.first(where: { $0.key == key }) {
            onToolShortcut?(tool)
            return
        }
        super.keyDown(with: event)
    }

    func undo() {
        if textField != nil { cancelText(); return }
        drawing = nil
        history.undo()
        onChange?()
        needsDisplay = true
    }

    func redo() {
        guard textField == nil else { return }
        history.redo()
        onChange?()
        needsDisplay = true
    }

    // MARK: - 文字

    /// 用真的文字欄位打字，注音選字、⌘V 都正常；按 Enter 或點別處才畫進圖裡
    private func beginText(at p: CGPoint) {
        let field = NSTextField(string: "")
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 20 * scale * zoom, weight: .bold)
        field.textColor = color.nsColor
        field.placeholderString = "輸入文字"
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.delegate = self
        let v = toView(p)
        let height = field.intrinsicContentSize.height
        field.frame = NSRect(x: v.x - 2, y: v.y - height, width: max(imageRect.maxX - v.x + 2, 160), height: height)
        addSubview(field)
        textField = field
        textAnchor = p
        window?.makeFirstResponder(field)
    }

    func commitText() {
        guard let field = textField else { return }
        textField = nil
        let a = Annotation(tool: .text, start: textAnchor, end: textAnchor, color: color,
                           text: field.stringValue, scale: scale)
        window?.makeFirstResponder(self)
        field.removeFromSuperview()
        if a.isMeaningful {
            history.add(a)
            onChange?()
        }
        needsDisplay = true
    }

    private func cancelText() {
        guard let field = textField else { return }
        textField = nil
        window?.makeFirstResponder(self)
        field.removeFromSuperview()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): commitText(); return true
        case #selector(NSResponder.cancelOperation(_:)): cancelText(); return true
        default: return false
        }
    }

    /// 點工具列等地方讓文字欄位失去焦點時，也把字畫進去
    func controlTextDidEndEditing(_ obj: Notification) { commitText() }
}
