import CoreGraphics
import Foundation
import Testing
@testable import OCRCore

@Suite struct AnnotationTests {
    // MARK: - 幾何

    @Test func 反方向拖曳的範圍也是正的() {
        let a = Annotation(tool: .rectangle, start: CGPoint(x: 50, y: 40), end: CGPoint(x: 10, y: 0), color: .red)
        #expect(a.rect == CGRect(x: 10, y: 0, width: 40, height: 40))
    }

    @Test func 箭頭尖端在終點_箭頭不超過全長六成() {
        let points = Annotation.arrowPolygon(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 20, y: 0), width: 8)
        #expect(points.count == 7)
        #expect(points[3] == CGPoint(x: 20, y: 0))
        // 頸部（箭頭底）的 x 不小於 20 - 20×0.6
        #expect(abs(points[2].x - 8) < 0.001)
        #expect(Annotation.arrowPolygon(from: .zero, to: .zero, width: 8).isEmpty)
    }

    @Test func Shift鎖角度與正方形() {
        let arrow = Annotation.constrained(CGPoint(x: 100, y: 10), from: .zero, tool: .arrow)
        #expect(abs(arrow.y) < 0.001)
        let diagonal = Annotation.constrained(CGPoint(x: 100, y: 90), from: .zero, tool: .arrow)
        #expect(abs(diagonal.x - diagonal.y) < 0.001)
        #expect(Annotation.constrained(CGPoint(x: -30, y: 10), from: .zero, tool: .mosaic) == CGPoint(x: -30, y: 30))
    }

    @Test func 太小的標註不算() {
        #expect(!Annotation(tool: .arrow, start: .zero, end: CGPoint(x: 3, y: 0), color: .red).isMeaningful)
        #expect(!Annotation(tool: .rectangle, start: .zero, end: CGPoint(x: 40, y: 1), color: .red).isMeaningful)
        #expect(!Annotation(tool: .text, start: .zero, end: .zero, color: .red, text: "  ").isMeaningful)
        #expect(Annotation(tool: .text, start: .zero, end: .zero, color: .red, text: "這裡").isMeaningful)
    }

    @Test func 復原與重做() {
        var history = AnnotationHistory()
        let a = Annotation(tool: .arrow, start: .zero, end: CGPoint(x: 50, y: 0), color: .red)
        let b = Annotation(tool: .rectangle, start: .zero, end: CGPoint(x: 50, y: 50), color: .blue)
        history.add(a)
        history.add(b)
        history.undo()
        #expect(history.items == [a])
        #expect(history.canRedo)
        history.redo()
        #expect(history.items == [a, b])
        history.undo()
        history.add(b) // 復原後畫新的，重做紀錄清空
        #expect(!history.canRedo)
        history.undo(); history.undo()
        #expect(history.items.isEmpty)
        #expect(!history.canUndo)
    }

    // MARK: - 合成

    @Test func 馬賽克每格同一色_範圍外不動() throws {
        // 1 像素黑白棋盤格
        let base = try #require(Self.image(width: 40, height: 40) { x, y in (x + y) % 2 == 0 ? (0, 0, 0) : (255, 255, 255) })
        let mosaic = Annotation(tool: .mosaic, start: .zero, end: CGPoint(x: 20, y: 20), color: .red, scale: 1.25) // 每格 10 像素
        let out = try #require(AnnotationRenderer.render([mosaic], onto: base))
        let pixel = Self.reader(out)
        for blockX in [0, 10] {
            for blockY in [0, 10] {
                let first = pixel(blockX, blockY)
                for dx in 0..<10 { for dy in 0..<10 { #expect(pixel(blockX + dx, blockY + dy) == first) } }
            }
        }
        #expect(pixel(30, 30) != pixel(31, 30)) // 沒蓋到的棋盤格還在
    }

    @Test func 座標以左下為原點() throws {
        // 上半紅、下半藍（y 是左下為原點）
        let base = try #require(Self.image(width: 40, height: 40) { _, y in y >= 20 ? (255, 0, 0) : (0, 0, 255) })
        let mosaic = Annotation(tool: .mosaic, start: .zero, end: CGPoint(x: 40, y: 16), color: .red)
        let out = try #require(AnnotationRenderer.render([mosaic], onto: base))
        let p = Self.reader(out)(20, 4)
        #expect(p[2] > 200 && p[0] < 50) // 取樣到的是下半的藍色，不是翻轉後的紅色
    }

    @Test func 箭頭畫在指定位置() throws {
        let base = try #require(Self.image(width: 100, height: 100) { _, _ in (255, 255, 255) })
        let arrow = Annotation(tool: .arrow, start: CGPoint(x: 10, y: 50), end: CGPoint(x: 90, y: 50), color: .blue)
        let out = try #require(AnnotationRenderer.render([arrow], onto: base))
        let pixel = Self.reader(out)
        let p = pixel(70, 50)
        #expect(p[2] > 200 && p[0] < 60)
        #expect(pixel(50, 90) == [255, 255, 255])
    }

    @Test func 沒有標註就回傳原圖() throws {
        let base = try #require(Self.image(width: 4, height: 4) { _, _ in (0, 0, 0) })
        #expect(AnnotationRenderer.render([], onto: base) === base)
    }

    // MARK: - 輔助

    /// 用 (x, y) → RGB 產生圖片，y 是左下為原點
    static func image(width: Int, height: Int, _ color: (Int, Int) -> (UInt8, UInt8, UInt8)) -> CGImage? {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = color(x, y)
                let i = ((height - 1 - y) * width + x) * 4 // 記憶體第一列是圖的最上面
                bytes[i] = r; bytes[i + 1] = g; bytes[i + 2] = b
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// 回傳讀 (x, y) 像素 RGB 的函式，y 是左下為原點
    static func reader(_ image: CGImage) -> (Int, Int) -> [UInt8] {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return { x, y in
            let i = ((h - 1 - y) * w + x) * 4
            return [bytes[i], bytes[i + 1], bytes[i + 2]]
        }
    }
}
