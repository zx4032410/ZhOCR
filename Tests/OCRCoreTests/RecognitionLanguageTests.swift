import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import OCRCore

@Suite struct RecognitionLanguageTests {
    @Test func 中文維持原本的順序() {
        #expect(RecognitionLanguage.chinese.languages(simplifiedFirst: false) == OCRSettings.traditionalFirst)
        #expect(RecognitionLanguage.chinese.languages(simplifiedFirst: true) == OCRSettings.simplifiedFirst)
        #expect(!RecognitionLanguage.chinese.detectsAutomatically)
    }

    @Test func 日文韓文要排第一順位() {
        // Vision 只看第一個語言，排第二等於沒加
        #expect(RecognitionLanguage.japanese.languages(simplifiedFirst: false).first == "ja-JP")
        #expect(RecognitionLanguage.korean.languages(simplifiedFirst: false).first == "ko-KR")
        #expect(RecognitionLanguage.auto.languages(simplifiedFirst: false).first == "ja-JP")
    }

    @Test func 只有自動偵測會開Vision的自動判斷() {
        #expect(OCRSettings(language: .auto).automaticallyDetectsLanguage)
        for language in [RecognitionLanguage.chinese, .japanese, .korean] {
            #expect(!OCRSettings(language: language).automaticallyDetectsLanguage)
        }
    }

    @Test func 設定視窗存的值讀得回來() {
        for language in RecognitionLanguage.allCases {
            #expect(RecognitionLanguage(rawValue: language.rawValue) == language)
        }
    }

    // MARK: - 實際丟給 Vision（2026-10-19 發現「花咲く道」讀成「花咲𡿨道」、韓文整段空白）

    @Test(arguments: [
        ("花咲く道", RecognitionLanguage.japanese),
        ("花咲く道", .auto),
        ("吾輩は猫である。名前はまだ無い。", .japanese),
        ("사랑", .korean),
        ("오늘 서울의 날씨가 아주 좋네요.", .korean),
        ("오늘 서울의 날씨가 아주 좋네요.", .auto),
        ("這本書的價格是新台幣三百元，運費另計。", .chinese),
        ("學習與實踐：圖書館藏書檢索", .auto),
    ])
    func 各語言讀得出來(text: String, language: RecognitionLanguage) throws {
        let font = text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }
            ? "AppleSDGothicNeo-Regular" : text.contains("く") || text.contains("は") ? "HiraMinProN-W3" : "PingFangTC-Regular"
        var settings = OCRSettings(language: language, scale: 1)
        settings.minimumTextPoints = 0
        let result = try OCREngine.recognize(render(text, font: font, size: 32), settings: settings)
        #expect(result.text == text)
    }

    @Test func 中文模式讀不到韓文() throws {
        // 記錄現況：預設中文時韓文會變空白，使用者得切語言
        var settings = OCRSettings(language: .chinese, scale: 1)
        settings.minimumTextPoints = 0
        let result = try OCREngine.recognize(render("사랑", font: "AppleSDGothicNeo-Regular", size: 32), settings: settings)
        #expect(result.text != "사랑")
    }

    /// 白底黑字，四周留一個字高的空白
    private func render(_ text: String, font name: String, size: CGFloat) -> CGImage {
        let font = CTFontCreateWithName(name as CFString, size, nil)
        let black = CGColor(gray: 0, alpha: 1)
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): black,
        ])
        let line = CTLineCreateWithAttributedString(attributed)
        let bounds = CTLineGetImageBounds(line, nil)
        let width = Int(bounds.width + size * 2), height = Int(size * 3)
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.textPosition = CGPoint(x: size - bounds.minX, y: size)
        CTLineDraw(line, ctx)
        return ctx.makeImage()!
    }
}
