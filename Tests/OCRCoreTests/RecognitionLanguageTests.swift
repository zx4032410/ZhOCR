import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import OCRCore

/// 依序執行：多個開了自動偵測的 Vision 請求同時跑會互相卡死（2026-10-20 實測，CPU 0% 不動）
@Suite(.serialized) struct RecognitionLanguageTests {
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

    // MARK: - 中文模式依文字種類改讀（2026-10-20：韓文字幕在中文模式讀成「I,IJ 74x401」）

    @Test(arguments: [
        ("지금 걱정이 되는 게", RecognitionLanguage.korean),
        ("iPhone 사용법", .korean),
        ("花咲く道", .japanese),
        ("吾輩は猫である", .japanese),
        ("這本書的價格是新台幣三百元", .chinese),
        ("iPhone 17 Pro 上市", .chinese),
        ("Hello world", .chinese),
        ("", .chinese),
        // 漢字比韓文多：多半是中文裡被誤讀出一兩個韓文字，不切
        ("圖書館藏書檢索이", .chinese),
    ])
    func 依文字種類判斷語言(text: String, expected: RecognitionLanguage) {
        #expect(RecognitionLanguage.detect(in: text) == expected)
    }

    @Test func 只有中文模式會先偵測再改讀() {
        #expect(OCRSettings(language: .chinese).routesByScript)
        for language in [RecognitionLanguage.japanese, .korean, .auto] {
            #expect(!OCRSettings(language: language).routesByScript)
        }
    }

    @Test(arguments: [
        ("사랑", "AppleSDGothicNeo-Regular", RecognitionLanguage.korean),
        ("오늘 서울의 날씨가 아주 좋네요.", "AppleSDGothicNeo-Regular", .korean),
        ("花咲く道", "HiraMinProN-W3", .japanese),
        ("吾輩は猫である。名前はまだ無い。", "HiraMinProN-W3", .japanese),
        ("這本書的價格是新台幣三百元，運費另計。", "PingFangTC-Regular", .chinese),
        ("學習與實踐：圖書館藏書檢索", "PingFangTC-Regular", .chinese),
        ("新款 iPhone 17 Pro 的價格", "PingFangTC-Regular", .chinese),
    ])
    func 中文模式自動改讀韓文日文(text: String, font: String, expected: RecognitionLanguage) throws {
        var settings = OCRSettings(language: .chinese, scale: 1)
        settings.minimumTextPoints = 0
        let result = try OCREngine.recognize(render(text, font: font, size: 32), settings: settings)
        #expect(result.text == text)
        #expect(result.language == expected)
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
