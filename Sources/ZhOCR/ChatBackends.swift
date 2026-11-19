import AppKit
import OCRCore
import Security
#if canImport(FoundationModels)
import FoundationModels
#endif

// 截圖 AI 對話的三種模型來源。為什麼這樣接見 docs/ai-chat.md。

/// 一次回答需要的材料
struct ChatInput {
    /// 到目前為止的對話，最後一則是剛送出的問題
    var history: [ChatMessage]
    var ocrText: String?
    /// 縮成 1x 的截圖：Retina 原圖對模型沒有幫助，只會讓請求變大變慢
    var image: CGImage
    var png: Data
}

enum ChatError: LocalizedError {
    case tooLong
    case message(String)

    var errorDescription: String? {
        switch self {
        case .tooLong: return "對話太長，超過模型一次能讀的量，請關掉預覽重新開始"
        case .message(let m): return m
        }
    }
}

protocol ChatBackend: AnyObject {
    /// 對話框上顯示的模型名稱
    var displayName: String { get }
    /// 截圖會不會離開這台電腦
    var isLocal: Bool { get }
    /// onText 每次拿到「到目前為止的完整回答」（不是增量）；onNotice 是要提示使用者的一句話
    @MainActor func reply(_ input: ChatInput, onText: @escaping @MainActor (String) -> Void,
                          onNotice: @escaping @MainActor (String) -> Void) async throws -> String
}

/// 設定都存在 UserDefaults，鍵名跟 SettingsWindow 的 @AppStorage 一致；API Key 存鑰匙圈
enum ChatSettings {
    static var kind: ChatBackendKind {
        ChatBackendKind(rawValue: UserDefaults.standard.string(forKey: "chatBackend") ?? "") ?? .appleLocal
    }
    static var shortcutName: String {
        let name = UserDefaults.standard.string(forKey: "chatShortcutName")?.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? defaultShortcutName : name
    }
    static let defaultShortcutName = "截字 AI"
    static var baseURL: String { UserDefaults.standard.string(forKey: "chatBaseURL") ?? "" }
    static var model: String { UserDefaults.standard.string(forKey: "chatModel") ?? "" }
    static var sendsImage: Bool { UserDefaults.standard.object(forKey: "chatSendsImage") as? Bool ?? true }
    /// 思考等級：空字串 = 不指定（用模型預設）
    static var reasoningEffort: String { UserDefaults.standard.string(forKey: "chatReasoning") ?? "" }
    static let apiKeyAccount = "openai-compatible-api-key"

    /// 設定視窗「測試連線」送的內容：一張 64×64 的白圖（順便測模型收不收圖）加一句話
    static func testInput() -> ChatInput? {
        guard let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        guard let image = context.makeImage(),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return nil }
        return ChatInput(history: [ChatMessage(.user, "這是連線測試，不用看圖，只回答「連線成功」四個字。")],
                         ocrText: nil, image: image, png: png)
    }

    /// 依設定建立模型來源；關閉、或這台 Mac 用不了時回 nil，預覽視窗就不顯示對話框
    static func makeBackend() -> ChatBackend? {
        switch kind {
        case .off: return nil
        case .appleLocal:
            #if canImport(FoundationModels)
            if #available(macOS 27, *) { return AppleLocalBackend() }
            #endif
            return nil
        case .appleShortcut: return ShortcutBackend(name: shortcutName)
        case .openAICompatible:
            return OpenAICompatibleBackend(base: baseURL, model: model, sendsImage: sendsImage,
                                           apiKey: Keychain.read(apiKeyAccount) ?? "",
                                           reasoningEffort: reasoningEffort)
        }
    }
}

// MARK: - Apple 本機

#if canImport(FoundationModels)
/// 直接呼叫系統內建的 Apple Foundation Model（約 3B，一次約讀 8K token）。
/// 一個預覽視窗用同一個 session，追問時模型自己記得前面聊過什麼
@available(macOS 27, *)
final class AppleLocalBackend: ChatBackend {
    let displayName = "Apple 本機"
    let isLocal = true
    private var session: LanguageModelSession?

    @MainActor func reply(_ input: ChatInput, onText: @escaping @MainActor (String) -> Void,
                          onNotice: @escaping @MainActor (String) -> Void) async throws -> String {
        let model = SystemLanguageModel.default
        if case .unavailable(let reason) = model.availability {
            throw ChatError.message(Self.describe(reason))
        }
        do {
            do {
                return try await attempt(input, model: model, withImage: !textOnly, onText: onText)
            } catch where Self.isGuardrail(error) && !textOnly && !(input.ocrText ?? "").isEmpty {
                // 2026-10-29 實測：一則英文留言截圖，附圖時 3～5 成被誤擋（"Response may contain
                // sensitive or unsafe content"），只送文字 12 次都沒事。所以被擋就改只送文字重來
                textOnly = true
                onText("")
                let answer = try await attempt(input, model: model, withImage: false, onText: onText)
                onNotice("Apple 的安全機制誤擋了圖片，已改只送辨識出的文字")
                return answer
            }
        } catch {
            throw Self.translate(error)
        }
    }

    /// 被安全機制擋過一次後，這個預覽之後都不再送圖
    private var textOnly = false

    @MainActor private func attempt(_ input: ChatInput, model: SystemLanguageModel, withImage: Bool,
                                    onText: @escaping @MainActor (String) -> Void) async throws -> String {
        let question = input.history.last?.text ?? ""
        let stream: LanguageModelSession.ResponseStream<String>
        if let session {
            stream = session.streamResponse(to: question)
        } else {
            // 第一次（或上次失敗後重來）：附上截圖。前面已經聊過的話，整段對話一起送
            let session = LanguageModelSession(model: model, instructions: ChatPrompt.instructions)
            self.session = session
            let text = input.history.count > 1
                ? ChatPrompt.shortcutTranscript(input.history, ocrText: input.ocrText)
                : ChatPrompt.firstMessage(question: question, ocrText: input.ocrText)
            let image = input.image
            stream = withImage ? session.streamResponse { text; Attachment(image) } : session.streamResponse(to: text)
        }
        do {
            var answer = ""
            for try await snapshot in stream {
                answer = snapshot.content
                onText(answer)
            }
            return answer
        } catch {
            // session 裡可能留著半套的回合，下次重建
            session = nil
            throw error
        }
    }

    private static func isGuardrail(_ error: Error) -> Bool {
        if case LanguageModelError.guardrailViolation? = error as? LanguageModelError { return true }
        if case LanguageModelSession.GenerationError.guardrailViolation? = error as? LanguageModelSession.GenerationError { return true }
        return false
    }

    private static func describe(_ reason: SystemLanguageModel.Availability.UnavailableReason) -> String {
        switch reason {
        case .deviceNotEligible: return "這台 Mac 不支援 Apple Intelligence，請到設定改用其他模型"
        case .appleIntelligenceNotEnabled: return "請先在「系統設定 › Apple Intelligence 與 Siri」打開 Apple Intelligence"
        case .modelNotReady: return "Apple 模型還在下載準備中，請稍後再試"
        @unknown default: return "Apple 模型目前無法使用"
        }
    }

    private static func translate(_ error: Error) -> Error {
        if let e = error as? LanguageModelError {
            switch e {
            case .contextSizeExceeded: return ChatError.tooLong
            case .guardrailViolation, .refusal: return ChatError.message("被 Apple 的安全機制擋下了（常是誤判），按「重試」通常就好")
            case .rateLimited: return ChatError.message("Apple 模型忙碌中，請稍後再試")
            default: break
            }
        }
        if let e = error as? LanguageModelSession.GenerationError {
            switch e {
            case .exceededContextWindowSize: return ChatError.tooLong
            case .guardrailViolation, .refusal: return ChatError.message("被 Apple 的安全機制擋下了（常是誤判），按「重試」通常就好")
            case .assetsUnavailable: return ChatError.message("Apple 模型還在下載準備中，請稍後再試")
            default: break
            }
        }
        return ChatError.message("Apple 模型出錯：\(error.localizedDescription)")
    }
}
#endif

// MARK: - Apple 雲端（透過捷徑）

/// 第三方 App 不能直接用 Apple 的雲端模型，但「捷徑」可以：
/// 把截圖和整段對話寫成檔案交給使用者建的捷徑，它呼叫「使用 Cloud 模型」後把回答交回來。
/// 一次回整段，不能串流
final class ShortcutBackend: ChatBackend {
    let displayName = "Apple 雲端（捷徑）"
    let isLocal = false
    let name: String

    init(name: String) { self.name = name }

    @MainActor func reply(_ input: ChatInput, onText: @escaping @MainActor (String) -> Void,
                          onNotice: @escaping @MainActor (String) -> Void) async throws -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zhocr-chat-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = folder.appendingPathComponent("截圖.png")
        let transcript = folder.appendingPathComponent("對話.txt")
        try input.png.write(to: image)
        try ChatPrompt.shortcutTranscript(input.history, ocrText: input.ocrText)
            .write(to: transcript, atomically: true, encoding: .utf8)

        // 2026-10-29 實測 13 次有 2 次空白或亂回，第二次通常就好了：失敗自動再試一次
        var lastError: Error = ChatError.message("捷徑沒有回傳任何內容")
        for _ in 0..<2 {
            do {
                let answer = try await run(image: image, transcript: transcript, folder: folder)
                onText(answer)
                return answer
            } catch let error as ChatError {
                lastError = error
                if case .message(let m) = error, m.hasPrefix("找不到捷徑") { break } // 重試也沒用
            }
        }
        throw lastError
    }

    private func run(image: URL, transcript: URL, folder: URL) async throws -> String {
        let output = folder.appendingPathComponent("回答-\(UUID().uuidString).txt")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        // 實測圖片放第一個比較穩
        process.arguments = ["run", name, "-i", image.path, "-i", transcript.path,
                             "-o", output.path, "--output-type", "public.plain-text"]
        let stderr = Pipe()
        process.standardError = stderr
        process.standardOutput = FileHandle.nullDevice

        let status: Int32 = try await withCheckedThrowingContinuation { cont in
            process.terminationHandler = { cont.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { cont.resume(throwing: error) }
            // 冷啟動實測約 10 秒，給 90 秒還沒回就放棄
            DispatchQueue.global().asyncAfter(deadline: .now() + 90) { if process.isRunning { process.terminate() } }
        }
        let errorText = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        if status != 0 {
            if errorText.contains("找不到捷徑") || errorText.localizedCaseInsensitiveContains("couldn’t find")
                || errorText.localizedCaseInsensitiveContains("not found") {
                throw ChatError.message("找不到捷徑「\(name)」，請照設定視窗裡的步驟建立")
            }
            let detail = errorText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ChatError.message(detail.isEmpty ? "捷徑執行失敗" : "捷徑執行失敗：\(detail)")
        }
        let answer = (try? String(contentsOf: output, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !answer.isEmpty else { throw ChatError.message("捷徑沒有回傳任何內容") }
        return answer
    }
}

// MARK: - OpenAI 相容

/// Ollama、LM Studio、OpenAI、Gemini（…/v1beta/openai/）等都走這裡
final class OpenAICompatibleBackend: ChatBackend {
    let base: String
    let model: String
    let apiKey: String
    let reasoningEffort: String
    private var sendsImage: Bool

    init(base: String, model: String, sendsImage: Bool, apiKey: String, reasoningEffort: String = "") {
        self.reasoningEffort = reasoningEffort
        self.base = base
        self.model = model
        self.sendsImage = sendsImage
        self.apiKey = apiKey
    }

    var displayName: String {
        if !model.isEmpty { return model }
        return URL(string: base)?.host ?? "OpenAI 相容"
    }

    var isLocal: Bool { OpenAIChat.isLocal(base: base) }

    @MainActor func reply(_ input: ChatInput, onText: @escaping @MainActor (String) -> Void,
                          onNotice: @escaping @MainActor (String) -> Void) async throws -> String {
        guard let url = OpenAIChat.endpoint(base: base) else {
            throw ChatError.message("請先在設定填入 API 網址")
        }
        do {
            return try await send(input, to: url, withImage: sendsImage, onText: onText)
        } catch RequestFailure.rejected(let status, let message)
                    where sendsImage && ![401, 403, 404, 429].contains(status) && !OpenAIChat.isContextTooLong(message) {
            // OpenAI 格式沒有欄位能查模型看不看得懂圖：被拒絕就改只送文字試試，
            // 成功才算「不看圖」，這個預覽之後都不再送圖；也失敗就照原本的錯誤處理
            do {
                let answer = try await send(input, to: url, withImage: false, onText: onText)
                sendsImage = false
                onNotice("這個模型不看圖，已改送文字")
                return answer
            } catch {
                throw describe(error, url: url)
            }
        } catch {
            throw describe(error, url: url)
        }
    }

    private enum RequestFailure: Error { case rejected(Int, String) }

    private func describe(_ error: Error, url: URL) -> Error {
        switch error {
        case RequestFailure.rejected(let status, let message):
            if OpenAIChat.isContextTooLong(message) { return ChatError.tooLong }
            let detail = message.isEmpty ? "" : "：\(message)"
            switch status {
            case 401, 403: return ChatError.message("API Key 不對或沒有權限（\(status)）")
            case 404: return ChatError.message("網址或模型名稱不對（404）\(detail)")
            case 429: return ChatError.message("超過用量限制，請稍後再試（429）")
            default: return ChatError.message("伺服器回應 \(status)\(detail)")
            }
        case let error as URLError:
            return ChatError.message("連不上 \(url.host ?? base)：\(error.localizedDescription)")
        default:
            return error
        }
    }

    @MainActor private func send(_ input: ChatInput, to url: URL, withImage: Bool,
                                 onText: @escaping @MainActor (String) -> Void) async throws -> String {
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try OpenAIChat.requestBody(model: model, history: input.history, ocrText: input.ocrText,
                                                      imagePNG: withImage ? input.png : nil,
                                                      reasoningEffort: reasoningEffort)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > 4000 { break }
            }
            throw RequestFailure.rejected(status, OpenAIChat.errorMessage(from: data) ?? "")
        }

        let isStream = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?
            .contains("text/event-stream") ?? false
        if !isStream {
            // 不支援串流的伺服器直接回一整包 JSON
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            let answer = OpenAIChat.parseCompleteResponse(data) ?? ""
            onText(answer)
            return answer
        }
        var answer = ""
        for try await line in bytes.lines {
            switch OpenAIChat.parseStreamLine(line) {
            case .delta(let piece)?:
                answer += piece
                onText(answer)
            case .done?: return answer
            case nil: continue
            }
        }
        return answer
    }
}

// MARK: - 鑰匙圈

/// API Key 不放 UserDefaults（明文 plist），存在登入鑰匙圈
enum Keychain {
    private static let service = "local.kai.ZhOCR"

    static func read(_ account: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ value: String, account: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var add = query
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}
