import CoreGraphics
import CoreText
import Foundation
import ImageIO

// 截圖標註的純邏輯：資料、幾何、合成。畫面在 ZhOCR/AnnotationEditor.swift，設計理由見 docs/annotation.md。
// 座標一律是「圖片像素、左下為原點」（Core Graphics 的慣例），Retina 截圖 1 點 = 2 像素。

public enum AnnotationTool: String, CaseIterable, Sendable {
    case arrow, rectangle, text, highlight, mosaic
}

public struct AnnotationColor: Equatable, Sendable {
    public var red: CGFloat, green: CGFloat, blue: CGFloat

    public init(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) {
        self.red = red; self.green = green; self.blue = blue
    }

    public static let red = AnnotationColor(1, 0.23, 0.19)
    public static let yellow = AnnotationColor(1, 0.84, 0.04)
    public static let green = AnnotationColor(0.2, 0.78, 0.35)
    public static let blue = AnnotationColor(0, 0.48, 1)
    public static let black = AnnotationColor(0.1, 0.1, 0.1)
    public static let white = AnnotationColor(1, 1, 1)

    public var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: 1) }

    /// 淺色字配深色描邊、深色字配白色描邊，放在什麼背景上都看得清楚
    public var isLight: Bool { 0.299 * red + 0.587 * green + 0.114 * blue > 0.6 }
}

public struct Annotation: Equatable, Sendable {
    public var tool: AnnotationTool
    public var start: CGPoint
    public var end: CGPoint
    public var color: AnnotationColor
    /// 只有文字工具用；start 是文字框左上角
    public var text: String
    /// 截圖的螢幕倍率（Retina 是 2），線寬、字級、馬賽克格子都跟著放大，看起來才跟畫的時候一樣粗
    public var scale: CGFloat

    public init(tool: AnnotationTool, start: CGPoint, end: CGPoint, color: AnnotationColor,
                text: String = "", scale: CGFloat = 1) {
        self.tool = tool; self.start = start; self.end = end
        self.color = color; self.text = text; self.scale = scale
    }

    /// 拖曳範圍，不管往哪個方向拖都是正的寬高
    public var rect: CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
               width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    public var lineWidth: CGFloat { (tool == .arrow ? 4 : 3) * scale }
    public var fontSize: CGFloat { 20 * scale }
    public var mosaicBlock: CGFloat { 8 * scale }

    /// 太小的就當成手滑點一下，不留下來
    public var isMeaningful: Bool {
        switch tool {
        case .text: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .arrow: hypot(end.x - start.x, end.y - start.y) >= 6 * scale
        default: rect.width >= 3 * scale && rect.height >= 3 * scale
        }
    }

    /// 按住 Shift：箭頭鎖在 45° 的倍數，框類工具變正方形
    public static func constrained(_ end: CGPoint, from start: CGPoint, tool: AnnotationTool) -> CGPoint {
        let dx = end.x - start.x, dy = end.y - start.y
        switch tool {
        case .arrow:
            let length = hypot(dx, dy)
            let step = CGFloat.pi / 4
            let angle = (atan2(dy, dx) / step).rounded() * step
            return CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
        case .rectangle, .highlight, .mosaic:
            let side = max(abs(dx), abs(dy))
            return CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
        case .text:
            return end
        }
    }

    /// 箭頭的外框（7 個點）：尾巴細、往箭頭漸粗，再接一個三角形箭頭；尖端就是 end。
    /// 箭頭長度最多佔全長 60%，短箭頭才不會只剩一個三角形
    public static func arrowPolygon(from start: CGPoint, to end: CGPoint, width: CGFloat) -> [CGPoint] {
        let dx = end.x - start.x, dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0.5 else { return [] }
        let ux = dx / length, uy = dy / length // 前進方向
        let nx = -uy, ny = ux                  // 垂直方向
        let headLength = min(width * 4, length * 0.6)
        let shaftHalf = width / 2
        let headHalf = max(headLength * 0.55, shaftHalf)
        let neck = CGPoint(x: end.x - ux * headLength, y: end.y - uy * headLength)
        func side(_ p: CGPoint, _ offset: CGFloat) -> CGPoint {
            CGPoint(x: p.x + nx * offset, y: p.y + ny * offset)
        }
        return [side(start, width * 0.2), side(neck, shaftHalf), side(neck, headHalf), end,
                side(neck, -headHalf), side(neck, -shaftHalf), side(start, -width * 0.2)]
    }
}

/// 標註清單＋復原／重做。每次變動前把整份清單存一份，標註數量少，簡單又不會出錯
public struct AnnotationHistory: Sendable {
    public private(set) var items: [Annotation]
    private var undoStack: [[Annotation]] = []
    private var redoStack: [[Annotation]] = []

    public init(_ items: [Annotation] = []) { self.items = items }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public mutating func add(_ annotation: Annotation) {
        undoStack.append(items)
        redoStack.removeAll()
        items.append(annotation)
    }

    public mutating func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(items)
        items = previous
    }

    public mutating func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(items)
        items = next
    }
}

public enum AnnotationRenderer {
    /// 把標註依序畫進 context。context 的座標必須是 base 的像素座標（編輯畫面先縮放再呼叫），
    /// 所以畫面上看到的和最後輸出的圖是同一段程式畫的
    public static func draw(_ items: [Annotation], base: CGImage, in ctx: CGContext) {
        for item in items { draw(item, base: base, in: ctx) }
    }

    /// 合成成一張跟原圖一樣大的圖；沒有標註就直接回傳原圖
    public static func render(_ items: [Annotation], onto base: CGImage) -> CGImage? {
        guard !items.isEmpty else { return base }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let space = base.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? srgb
        func context(_ space: CGColorSpace) -> CGContext? {
            CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        guard let ctx = context(space) ?? context(srgb) else { return nil }
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        draw(items, base: base, in: ctx)
        return ctx.makeImage()
    }

    public static func pngData(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    private static func draw(_ a: Annotation, base: CGImage, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        // 箭頭和方框加一點陰影，跟截圖內容分得開
        let shadow = { ctx.setShadow(offset: CGSize(width: 0, height: -a.scale), blur: 3 * a.scale,
                                     color: CGColor(gray: 0, alpha: 0.35)) }
        switch a.tool {
        case .arrow:
            let points = Annotation.arrowPolygon(from: a.start, to: a.end, width: a.lineWidth)
            guard !points.isEmpty else { return }
            shadow()
            ctx.setFillColor(a.color.cgColor)
            ctx.setStrokeColor(a.color.cgColor)
            ctx.setLineWidth(a.scale)
            ctx.setLineJoin(.round) // 描一圈細邊把尖角磨圓
            ctx.addLines(between: points)
            ctx.closePath()
            ctx.drawPath(using: .fillStroke)
        case .rectangle:
            let inset = a.lineWidth / 2
            let r = a.rect.width > a.lineWidth && a.rect.height > a.lineWidth ? a.rect.insetBy(dx: inset, dy: inset) : a.rect
            shadow()
            ctx.setStrokeColor(a.color.cgColor)
            ctx.setLineWidth(a.lineWidth)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: min(a.lineWidth, r.width / 2),
                               cornerHeight: min(a.lineWidth, r.height / 2), transform: nil))
            ctx.strokePath()
        case .highlight:
            // 色彩增值：白底變成螢光色、黑字還是黑字，跟真的螢光筆一樣不會蓋掉字
            ctx.setBlendMode(.multiply)
            ctx.setFillColor(a.color.cgColor.copy(alpha: 0.8)!)
            ctx.fill(a.rect)
        case .mosaic:
            drawMosaic(a.rect, block: a.mosaicBlock, base: base, in: ctx)
        case .text:
            drawText(a, in: ctx)
        }
    }

    /// 把原圖這塊縮成每格一個像素，再不內插地放大回去。取樣的是原圖，所以底下的字一定被蓋掉
    private static func drawMosaic(_ rect: CGRect, block: CGFloat, base: CGImage, in ctx: CGContext) {
        let bounds = CGRect(x: 0, y: 0, width: base.width, height: base.height)
        let r = rect.intersection(bounds).integral
        guard !r.isNull, r.width >= 1, r.height >= 1,
              // CGImage.cropping 的原點在左上
              let crop = base.cropping(to: CGRect(x: r.minX, y: CGFloat(base.height) - r.maxY,
                                                  width: r.width, height: r.height)) else { return }
        let w = max(Int((r.width / block).rounded(.up)), 1)
        let h = max(Int((r.height / block).rounded(.up)), 1)
        guard let small = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        small.interpolationQuality = .high
        small.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let pixels = small.makeImage() else { return }
        ctx.interpolationQuality = .none
        ctx.draw(pixels, in: r)
    }

    /// 文字框左上角在 start；先畫一圈描邊再畫字
    private static func drawText(_ a: Annotation, in ctx: CGContext) {
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, a.fontSize, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, a.fontSize, nil)
        let ascent = CTFontGetAscent(font)
        let lineHeight = ascent + CTFontGetDescent(font) + CTFontGetLeading(font)
        let halo = a.color.isLight ? CGColor(gray: 0, alpha: 0.85) : CGColor(gray: 1, alpha: 1)
        ctx.textMatrix = .identity
        ctx.setLineJoin(.round)
        for (i, text) in a.text.components(separatedBy: "\n").enumerated() {
            let position = CGPoint(x: a.start.x, y: a.start.y - ascent - CGFloat(i) * lineHeight)
            let layers: [[CFString: Any]] = [
                [kCTFontAttributeName: font, kCTStrokeColorAttributeName: halo, kCTStrokeWidthAttributeName: 22],
                [kCTFontAttributeName: font, kCTForegroundColorAttributeName: a.color.cgColor],
            ]
            for attributes in layers {
                let line = CTLineCreateWithAttributedString(
                    NSAttributedString(string: text, attributes: attributes as [NSAttributedString.Key: Any]))
                ctx.textPosition = position
                CTLineDraw(line, ctx)
            }
        }
    }
}
