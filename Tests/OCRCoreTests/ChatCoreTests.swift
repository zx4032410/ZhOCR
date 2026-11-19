import Foundation
import Testing
@testable import OCRCore

@Suite struct ChatCoreTests {
    @Test func 第一則問題附上OCR文字追問不附() {
        let history = [
            ChatMessage(.user, "這是什麼？"),
            ChatMessage(.assistant, "一本書"),
            ChatMessage(.user, "定價多少？"),
        ]
        let out = ChatPrompt.modelMessages(history, ocrText: "書名：被討厭的勇氣\n")
        #expect(out[0].text == "<截圖文字>\n書名：被討厭的勇氣\n</截圖文字>\n\n問題：這是什麼？")
        #expect(out[1] == history[1])
        #expect(out[2] == history[2])
    }

    @Test func 沒有辨識到文字() {
        #expect(ChatPrompt.firstMessage(question: "這是什麼圖？", ocrText: "  ") == "（截圖裡沒有辨識到文字）\n\n問題：這是什麼圖？")
        #expect(ChatPrompt.firstMessage(question: "這是什麼圖？", ocrText: nil).hasSuffix("問題：這是什麼圖？"))
    }

    @Test func 捷徑對話稿包含指令與前幾輪() {
        let one = ChatPrompt.shortcutTranscript([ChatMessage(.user, "翻譯")], ocrText: "Hello")
        #expect(one.hasPrefix(ChatPrompt.instructions))
        #expect(one.contains("【使用者】\n<截圖文字>\nHello\n</截圖文字>\n\n問題：翻譯"))
        #expect(!one.contains("到目前為止的對話"))

        let two = ChatPrompt.shortcutTranscript(
            [ChatMessage(.user, "翻譯"), ChatMessage(.assistant, "你好"), ChatMessage(.user, "口語一點")], ocrText: "Hello")
        #expect(two.contains("到目前為止的對話"))
        #expect(two.hasSuffix("【你】\n你好\n\n【使用者】\n口語一點"))
    }

    @Test func 網址補上chatCompletions() {
        #expect(OpenAIChat.endpoint(base: "http://localhost:11434/v1")?.absoluteString == "http://localhost:11434/v1/chat/completions")
        #expect(OpenAIChat.endpoint(base: "https://generativelanguage.googleapis.com/v1beta/openai/")?.absoluteString
                == "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")
        #expect(OpenAIChat.endpoint(base: " https://api.openai.com/v1/chat/completions ")?.absoluteString
                == "https://api.openai.com/v1/chat/completions")
        #expect(OpenAIChat.endpoint(base: "") == nil)
    }

    @Test func 判斷本機或雲端() {
        #expect(OpenAIChat.isLocal(base: "http://localhost:11434/v1"))
        #expect(OpenAIChat.isLocal(base: "http://127.0.0.1:1234/v1"))
        #expect(OpenAIChat.isLocal(base: "http://[::1]:8080/v1"))
        #expect(!OpenAIChat.isLocal(base: "https://api.openai.com/v1"))
        #expect(!OpenAIChat.isLocal(base: "https://localhost.evil.com/v1"))
        #expect(!OpenAIChat.isLocal(base: ""))
    }

    @Test func 請求內容圖片放在第一則問題() throws {
        let body = try OpenAIChat.requestBody(
            model: "gpt-test", history: [ChatMessage(.user, "Q1"), ChatMessage(.assistant, "A1"), ChatMessage(.user, "Q2")],
            ocrText: "OCR", imagePNG: Data([1, 2, 3]))
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["model"] as? String == "gpt-test")
        #expect(json["stream"] as? Bool == true)
        let messages = try #require(json["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["system", "user", "assistant", "user"])
        let parts = try #require(messages[1]["content"] as? [[String: Any]])
        #expect(parts[0]["text"] as? String == "<截圖文字>\nOCR\n</截圖文字>\n\n問題：Q1")
        #expect((parts[1]["image_url"] as? [String: Any])?["url"] as? String == "data:image/png;base64,AQID")
        #expect(messages[3]["content"] as? String == "Q2")
    }

    @Test func 不送圖片也不填模型() throws {
        let body = try OpenAIChat.requestBody(model: "", history: [ChatMessage(.user, "Q")], ocrText: nil, imagePNG: nil)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["model"] == nil)
        let messages = try #require(json["messages"] as? [[String: Any]])
        #expect(messages[1]["content"] is String)
    }

    @Test func 思考等級只在指定時才送() throws {
        let plain = try OpenAIChat.requestBody(model: "m", history: [ChatMessage(.user, "Q")], ocrText: nil, imagePNG: nil)
        let plainJSON = try #require(try JSONSerialization.jsonObject(with: plain) as? [String: Any])
        #expect(plainJSON["reasoning_effort"] == nil)
        let low = try OpenAIChat.requestBody(model: "m", history: [ChatMessage(.user, "Q")], ocrText: nil,
                                             imagePNG: nil, reasoningEffort: "low")
        let lowJSON = try #require(try JSONSerialization.jsonObject(with: low) as? [String: Any])
        #expect(lowJSON["reasoning_effort"] as? String == "low")
    }

    @Test func 解析串流() {
        #expect(OpenAIChat.parseStreamLine(#"data: {"choices":[{"delta":{"content":"你好"}}]}"#) == .delta("你好"))
        #expect(OpenAIChat.parseStreamLine(#"data:{"choices":[{"delta":{"role":"assistant"}}]}"#) == nil)
        #expect(OpenAIChat.parseStreamLine("data: [DONE]") == .done)
        #expect(OpenAIChat.parseStreamLine(": keep-alive") == nil)
        #expect(OpenAIChat.parseStreamLine("") == nil)
    }

    @Test func 解析完整回應與錯誤() {
        #expect(OpenAIChat.parseCompleteResponse(Data(#"{"choices":[{"message":{"content":"答"}}]}"#.utf8)) == "答")
        #expect(OpenAIChat.errorMessage(from: Data(#"{"error":{"message":"bad key"}}"#.utf8)) == "bad key")
        #expect(OpenAIChat.errorMessage(from: Data("Not Found".utf8)) == "Not Found")
        #expect(OpenAIChat.isContextTooLong("This model's maximum context length is 8192 tokens"))
        #expect(OpenAIChat.isContextTooLong("Input exceeds the context window"))
        #expect(!OpenAIChat.isContextTooLong("Invalid API key"))
    }

    @Test func 輕量Markdown轉成粗體與圓點() {
        let raw = """
        ### 重點整理
        *   **定位**: 低延遲模型
        - **效能**: 超越前代
        未閉合的 **粗體測試
        """
        let spans = ChatMarkdown.parse(raw)
        #expect(spans == [
            ChatMarkdown.Span("重點整理", bold: true),
            ChatMarkdown.Span("\n• ", bold: false),
            ChatMarkdown.Span("定位", bold: true),
            ChatMarkdown.Span(": 低延遲模型\n• ", bold: false),
            ChatMarkdown.Span("效能", bold: true),
            ChatMarkdown.Span(": 超越前代\n未閉合的 **粗體測試", bold: false),
        ])
    }
}
