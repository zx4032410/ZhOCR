import CoreGraphics
import CoreImage
import Foundation
import Vision

public enum OCRError: Error, LocalizedError {
    case imageTooSmall
    case visionFailed(Error)

    public var errorDescription: String? {
        switch self {
        case .imageTooSmall: return "選取範圍太小"
        case .visionFailed(let e): return "辨識失敗：\(e.localizedDescription)"
        }
    }
}

public struct OCRResult: Sendable {
    public enum Kind: Sendable { case text, qrCode }
    public var kind: Kind
    public var text: String
}

public struct OCRSettings: Sendable {
    /// 辨識語言，順序即優先順序
    public var languages: [String]
    public var assemble: AssembleOptions
    /// 螢幕縮放倍率（Retina = 2），用來換算最小字高
    public var scale: CGFloat
    /// 小於這個點數的字不辨識（Shottr 用 6pt）
    public var minimumTextPoints: CGFloat = 6

    public init(languages: [String] = OCRSettings.traditionalFirst,
                assemble: AssembleOptions = .init(), scale: CGFloat = 2) {
        self.languages = languages
        self.assemble = assemble
        self.scale = scale
    }

    public static let traditionalFirst = ["zh-Hant", "zh-Hans", "en-US"]
    public static let simplifiedFirst = ["zh-Hans", "zh-Hant", "en-US"]
}

/// 流程比照 Shottr 1.9.3（見 docs/shottr-ocr-analysis.md）：
/// 先找 QR Code → 精準模式辨識 → 若結果為空改用快速模式重試。
public enum OCREngine {
    public static func recognize(_ image: CGImage, settings: OCRSettings = .init()) throws -> OCRResult {
        guard image.width >= 4, image.height >= 4 else { throw OCRError.imageTooSmall }

        if let qr = detectQRCode(image) {
            return OCRResult(kind: .qrCode, text: qr)
        }

        var lines = try recognizeLines(image, settings: settings, fast: false)
        if lines.isEmpty {
            lines = try recognizeLines(image, settings: settings, fast: true)
        }
        return OCRResult(kind: .text, text: TextAssembler.assemble(lines, options: settings.assemble))
    }

    public static func recognizeLines(_ image: CGImage, settings: OCRSettings, fast: Bool) throws -> [OCRLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = fast ? .fast : .accurate
        request.revision = VNRecognizeTextRequest.currentRevision
        request.recognitionLanguages = supported(settings.languages, request: request)
        request.minimumTextHeight = Float(settings.minimumTextPoints * settings.scale / CGFloat(image.height))

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            throw OCRError.visionFailed(error)
        }

        let w = image.width, h = image.height
        return (request.results ?? []).compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            return OCRLine(text: top.string, box: VNImageRectForNormalizedRect(obs.boundingBox, w, h))
        }
    }

    /// 只留下這台 Mac 的 Vision 支援的語言，避免整個請求失敗
    static func supported(_ wanted: [String], request: VNRecognizeTextRequest) -> [String] {
        guard let available = try? request.supportedRecognitionLanguages() else { return wanted }
        let filtered = wanted.filter(available.contains)
        return filtered.isEmpty ? wanted : filtered
    }

    public static func detectQRCode(_ image: CGImage) -> String? {
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                  options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        let features = detector?.features(in: CIImage(cgImage: image)) ?? []
        let messages = features.compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        return messages.isEmpty ? nil : messages.joined(separator: "\n")
    }
}
