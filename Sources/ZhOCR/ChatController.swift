import AppKit
import OCRCore

/// 一個預覽視窗的 AI 對話：記住聊過什麼、第一次送出時才跑 OCR、把模型回答接到畫面上。
/// 關掉預覽就跟著丟掉，不留紀錄
final class ChatController {
    let view: ChatView
    private let backend: ChatBackend
    private let image: CGImage
    private let png: Data
    private let ocr: OCRCache
    private var history: [ChatMessage] = []

    init(backend: ChatBackend, image: CGImage, png: Data, ocr: OCRCache, width: CGFloat) {
        self.backend = backend
        self.image = image
        self.png = png
        self.ocr = ocr
        view = ChatView(width: width, modelName: backend.displayName, isLocal: backend.isLocal,
                        placeholder: "問問這張截圖…（Enter 送出）")
        view.onSend = { [weak self] question, shownAs in self?.send(question, shownAs: shownAs) }
    }

    private func send(_ question: String, shownAs: String) {
        guard !view.busy else { return }
        history.append(ChatMessage(.user, question))
        view.appendQuestion(shownAs)
        answer()
    }

    /// 回答 history 的最後一個問題；失敗按「重試」也走這裡
    private func answer() {
        view.setBusy(true)
        let row = view.beginAnswer()
        // 只有失敗時才看得到「重試」
        row.onRetry = { [weak self, weak row] in
            guard let self, !self.view.busy else { return }
            if let row { self.view.remove(row) }
            self.answer()
        }
        let view = self.view
        ocr.get { [weak self] result in
            guard let self else { return }
            Task { @MainActor in
                let input = ChatInput(history: self.history, ocrText: Self.ocrText(result), image: self.image, png: self.png)
                do {
                    let answer = try await self.backend.reply(input, onText: { row.update($0) },
                                                              onNotice: { view.appendNotice($0) })
                    guard !answer.isEmpty else { throw ChatError.message("模型沒有回答任何內容") }
                    row.update(answer)
                    row.finish()
                    self.history.append(ChatMessage(.assistant, answer))
                } catch {
                    var tooLong = false
                    if case ChatError.tooLong? = error as? ChatError { tooLong = true }
                    // 對話太長重試也沒用，請使用者關掉重開
                    row.fail(error.localizedDescription, canRetry: !tooLong)
                }
                self.view.setBusy(false)
            }
        }
    }

    /// 給模型的 OCR 文字。條碼優先時 OCR 只回條碼數字，標明一下免得模型以為那是全文
    private static func ocrText(_ result: Result<OCRResult, Error>) -> String? {
        guard case .success(let r) = result, !r.text.isEmpty else { return nil }
        return r.kind == .text ? r.text : "（截圖裡有條碼，內容是）\n\(r.text)"
    }
}
