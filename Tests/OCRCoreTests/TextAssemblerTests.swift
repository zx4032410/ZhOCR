import CoreGraphics
import Testing
@testable import OCRCore

/// 模擬 Vision 的一行：y 為行底部（原點在左下），行高 20px
private func line(_ text: String, x: CGFloat = 0, y: CGFloat, width: CGFloat = 400) -> OCRLine {
    OCRLine(text: text, box: CGRect(x: x, y: y, width: width, height: 20))
}

@Suite struct JoinTests {
    @Test func 中文接行不插空白() {
        let lines = [line("今天天氣很好，我們", y: 100), line("一起去公園散步。", y: 75, width: 300)]
        #expect(TextAssembler.assemble(lines) == "今天天氣很好，我們一起去公園散步。")
    }

    @Test func 英文接行補空白() {
        let lines = [line("The quick brown fox", y: 100), line("jumps over the dog.", y: 75)]
        #expect(TextAssembler.assemble(lines) == "The quick brown fox jumps over the dog.")
    }

    @Test func 英文斷字接回() {
        let lines = [line("This is an exam-", y: 100), line("ple of hyphenation", y: 75)]
        #expect(TextAssembler.assemble(lines) == "This is an example of hyphenation")
    }

    @Test func 句末且行未寫滿視為段落結束() {
        let lines = [
            line("第一段寫到這裡結束。", y: 100, width: 200),
            line("第二段從這裡開始，內容", y: 75),
            line("繼續寫下去。", y: 50, width: 120),
        ]
        #expect(TextAssembler.assemble(lines) == "第一段寫到這裡結束。\n第二段從這裡開始，內容繼續寫下去。")
    }

    @Test func 行距變大視為新段落() {
        let lines = [line("標題文字", y: 200), line("內文第一行", y: 120)]
        #expect(TextAssembler.assemble(lines) == "標題文字\n內文第一行")
    }

    @Test func 首行縮排視為新段落() {
        let lines = [line("上一段的最後一行文字", y: 100), line("新段落縮排兩格", x: 40, y: 75)]
        #expect(TextAssembler.assemble(lines) == "上一段的最後一行文字\n新段落縮排兩格")
    }

    @Test func 保留原換行模式() {
        let lines = [line("第一行", y: 100), line("第二行", y: 75)]
        let options = AssembleOptions(joinMode: .keepLines)
        #expect(TextAssembler.assemble(lines, options: options) == "第一行\n第二行")
    }

    @Test func 韓文接行補空白() {
        // 韓文跟英文一樣用空白分詞
        let lines = [line("오늘 서울의 날씨가", y: 100), line("아주 좋네요.", y: 75, width: 200)]
        #expect(TextAssembler.assemble(lines) == "오늘 서울의 날씨가 아주 좋네요.")
    }

    @Test func 空結果() {
        #expect(TextAssembler.assemble([line("   ", y: 0)]) == "")
    }
}

@Suite struct PunctuationTests {
    private func norm(_ s: String) -> String { TextAssembler.normalizePunctuation(s) }

    @Test func 中文語境半形轉全形() {
        #expect(norm("你好,世界!真的嗎?") == "你好，世界！真的嗎？")
        #expect(norm("注意:這是括號(測試)") == "注意：這是括號（測試）")
    }

    @Test func 英文語境全形轉半形並補空白() {
        #expect(norm("Hello，world！") == "Hello, world!")
    }

    @Test func 數字中的點不動() {
        #expect(norm("價格是3.5元") == "價格是3.5元")
        #expect(norm("時間12:30開始") == "時間12:30開始")
    }

    @Test func 移除中文字之間多餘空白() {
        #expect(norm("中 文 辨 識") == "中文辨識")
        #expect(norm("你好 ， 世界") == "你好，世界")
    }

    @Test func 保留中英混排空白() {
        #expect(norm("使用 Swift 開發") == "使用 Swift 開發")
    }

    @Test func 韓文保留詞間空白和半形標點() {
        #expect(norm("오늘 서울의 날씨가 아주 좋네요.") == "오늘 서울의 날씨가 아주 좋네요.")
        #expect(norm("안녕하세요, 만나서 반갑습니다!") == "안녕하세요, 만나서 반갑습니다!")
    }

    @Test func 日文跟中文一樣處理() {
        #expect(norm("吾輩は猫である.名前はまだ無い.") == "吾輩は猫である。名前はまだ無い。")
    }

    @Test func 純英文不變() {
        #expect(norm("Version 1.9.3, released today.") == "Version 1.9.3, released today.")
    }
}
