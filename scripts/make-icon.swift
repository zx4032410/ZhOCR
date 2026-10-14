// 畫出 App 圖示並產生 Resources/AppIcon.icns：選單列的 text.viewfinder 符號放大，配藍紫漸層底
// 用法：./scripts/make-icon.sh（改了顏色或樣式再跑一次）
import AppKit

let out = CommandLine.arguments[1]
let size: CGFloat = 1024

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// macOS 圖示格線：1024 畫布裡的圓角方塊是 824，四周留白給陰影
let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)

NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
shadow.shadowOffset = NSSize(width: 0, height: -10)
shadow.shadowBlurRadius = 24
shadow.set()
NSColor.black.setFill()
tile.fill()
NSGraphicsContext.restoreGraphicsState()

// 底色：上藍下靛藍，再疊一層由上往下淡掉的光澤
NSGradient(colors: [NSColor(srgbRed: 0.24, green: 0.56, blue: 1.0, alpha: 1),
                    NSColor(srgbRed: 0.33, green: 0.27, blue: 0.92, alpha: 1)])!
    .draw(in: tile, angle: -90)
NSGradient(colors: [NSColor.white.withAlphaComponent(0.16), NSColor.white.withAlphaComponent(0), NSColor.white.withAlphaComponent(0)],
           atLocations: [0, 0.55, 1], colorSpace: .sRGB)!
    .draw(in: tile, angle: -90)

// 白色的 text.viewfinder（跟選單列同一個符號）
let symbol = NSImage(systemSymbolName: "text.viewfinder", accessibilityDescription: nil)!
    .withSymbolConfiguration(.init(pointSize: 470, weight: .medium))!
let white = NSImage(size: symbol.size, flipped: false) { r in
    symbol.draw(in: r)
    NSColor.white.set()
    r.fill(using: .sourceAtop)
    return true
}
let s = white.size
white.draw(in: NSRect(x: (size - s.width) / 2, y: (size - s.height) / 2, width: s.width, height: s.height))

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
