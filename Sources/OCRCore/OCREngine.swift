import CoreGraphics
import CoreImage
import CoreML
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
    public enum Kind: Sendable { case text, qrCode, isbn, barcode }
    public var kind: Kind
    public var text: String
    /// 最後用哪個語言讀的（條碼為 nil）
    public var language: RecognitionLanguage? = nil
}

/// Vision 讀到的一個條碼
public struct Barcode: Sendable, Equatable {
    public var symbology: VNBarcodeSymbology
    public var payload: String

    public init(symbology: VNBarcodeSymbology, payload: String) {
        self.symbology = symbology
        self.payload = payload
    }

    /// 書背條碼：EAN-13 且開頭是 978／979（ISBN-13 的「書籍國」字首）
    public var isISBN: Bool {
        symbology == .ean13 && payload.count == 13 && (payload.hasPrefix("978") || payload.hasPrefix("979"))
    }

    /// 一次框到好幾個條碼時決定要複製什麼。
    /// 台灣的書背常有兩條：ISBN 和定價用的書碼，框到時只留 ISBN，貼去查書比較乾淨。
    public static func result(from codes: [Barcode]) -> OCRResult? {
        var seen = Set<String>()
        let unique = codes.filter { seen.insert($0.payload).inserted }
        guard !unique.isEmpty else { return nil }
        let isbns = unique.filter(\.isISBN)
        if !isbns.isEmpty {
            return OCRResult(kind: .isbn, text: isbns.map(\.payload).joined(separator: "\n"))
        }
        let kind: OCRResult.Kind = unique.allSatisfy { $0.symbology == .qr } ? .qrCode : .barcode
        return OCRResult(kind: kind, text: unique.map(\.payload).joined(separator: "\n"))
    }
}

/// 設定視窗裡的「辨識語言」。
/// Vision 實際上只看清單的第一個語言（2026-10-19 實測：日文排第二對「く」毫無幫助，
/// 中文排第一時韓文整段讀成空白），所以要切語言就得換掉第一順位，不能只往後加。
public enum RecognitionLanguage: String, CaseIterable, Sendable {
    case chinese, japanese, korean, auto

    /// 給 Vision 的語言清單；simplifiedFirst 決定繁簡中文誰在前
    public func languages(simplifiedFirst: Bool) -> [String] {
        let zh = simplifiedFirst ? ["zh-Hans", "zh-Hant"] : ["zh-Hant", "zh-Hans"]
        switch self {
        case .chinese: return zh + ["en-US"]
        case .japanese: return ["ja-JP"] + zh + ["en-US"]
        case .korean: return ["ko-KR", "en-US"]
        // 自動偵測時日文排第一：實測短詞「花咲く道」只有這樣才讀對，中文、韓文不受影響
        case .auto: return ["ja-JP"] + zh + ["ko-KR", "en-US"]
        }
    }

    /// 自動偵測中日韓都讀得到，代價是中英混排變差（iPhone 會讀成 ¡Phone），所以不當預設
    public var detectsAutomatically: Bool { self == .auto }

    /// 看自動偵測讀出來的字是哪種文字，決定正式要用哪個語言讀。
    /// 韓文要比漢字多才算（避免中文裡誤讀出的零星韓文字）；有假名就是日文，中文不會有假名。
    public static func detect(in text: String) -> RecognitionLanguage {
        var hangul = 0, kana = 0, han = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0xAC00...0xD7A3, 0x1100...0x11FF, 0x3130...0x318F: hangul += 1
            case 0x3041...0x309F, 0x30A1...0x30FA, 0x30FD...0x30FF, 0x31F0...0x31FF: kana += 1
            case 0x4E00...0x9FFF, 0x3400...0x4DBF: han += 1
            default: break
            }
        }
        if hangul > 0 && hangul >= han { return .korean }
        if kana > 0 { return .japanese }
        return .chinese
    }
}

public struct OCRSettings: Sendable {
    /// 辨識語言，順序即優先順序
    public var languages: [String]
    /// 讓 Vision 自己判斷是哪種語言（清單仍當作提示）
    public var automaticallyDetectsLanguage = false
    /// 先用自動偵測讀一次，看是韓文、日文還是中文，再用那個語言正式讀（中文模式專用）
    public var routesByScript = false
    public var simplifiedFirst = false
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

    public init(language: RecognitionLanguage, simplifiedFirst: Bool = false,
                assemble: AssembleOptions = .init(), scale: CGFloat = 2) {
        self.init(languages: language.languages(simplifiedFirst: simplifiedFirst), assemble: assemble, scale: scale)
        automaticallyDetectsLanguage = language.detectsAutomatically
        routesByScript = language == .chinese
        self.simplifiedFirst = simplifiedFirst
    }

    /// 同一組設定換成另一個語言（不再做偵測）
    func with(_ language: RecognitionLanguage) -> OCRSettings {
        var s = self
        s.languages = language.languages(simplifiedFirst: simplifiedFirst)
        s.automaticallyDetectsLanguage = language.detectsAutomatically
        s.routesByScript = false
        return s
    }

    public static let traditionalFirst = ["zh-Hant", "zh-Hans", "en-US"]
    public static let simplifiedFirst = ["zh-Hans", "zh-Hant", "en-US"]
}

/// 流程比照 Shottr 1.9.3（見 docs/shottr-ocr-analysis.md）：
/// 先找條碼（QR Code、書背 ISBN 等）→ 精準模式辨識 → 若結果為空改用快速模式重試。
/// 中文模式多一步：先自動偵測讀一次判斷文字種類，再用對的語言正式讀（Vision 只看第一順位語言）。
public enum OCREngine {
    public static func recognize(_ image: CGImage, settings: OCRSettings = .init()) throws -> OCRResult {
        guard image.width >= 4, image.height >= 4 else { throw OCRError.imageTooSmall }

        if let codes = Barcode.result(from: detectBarcodes(image)) {
            return codes
        }

        var settings = settings
        var language: RecognitionLanguage? = nil
        if settings.routesByScript {
            let probe = try recognizeLines(image, settings: settings.with(.auto), fast: false)
            let detected = RecognitionLanguage.detect(in: probe.map(\.text).joined())
            settings = settings.with(detected)
            language = detected
        }

        var lines = try recognizeLines(image, settings: settings, fast: false)
        if lines.isEmpty {
            lines = try recognizeLines(image, settings: settings, fast: true)
        }
        return OCRResult(kind: .text, text: TextAssembler.assemble(lines, options: settings.assemble), language: language)
    }

    /// 這個程序的神經引擎模型壞掉後改成一律用 CPU 辨識
    private static let cpuFallback = Locked(false)

    public static func recognizeLines(_ image: CGImage, settings: OCRSettings, fast: Bool) throws -> [OCRLine] {
        func makeRequest(cpuOnly: Bool) -> VNRecognizeTextRequest {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = fast ? .fast : .accurate
            request.revision = VNRecognizeTextRequest.currentRevision
            request.recognitionLanguages = supported(settings.languages, request: request)
            request.automaticallyDetectsLanguage = settings.automaticallyDetectsLanguage
            request.minimumTextHeight = Float(settings.minimumTextPoints * settings.scale / CGFloat(image.height))
            if cpuOnly { useCPU(request) }
            return request
        }

        // App 開著好幾天時，系統可能清掉 ~/Library/Caches 裡 Vision 編譯好的模型（e5bundlecache），
        // 之後這個程序每次辨識都報 e5rtError 13，重試也沒用，只有重開 App 或改用 CPU 才會好（2026-10-28 實測）。
        var request = makeRequest(cpuOnly: cpuFallback.value)
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch where !cpuFallback.value {
            request = makeRequest(cpuOnly: true)
            do {
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                cpuFallback.value = true
            } catch {
                throw OCRError.visionFailed(error)
            }
        } catch {
            throw OCRError.visionFailed(error)
        }

        let w = image.width, h = image.height
        return (request.results ?? []).compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            return OCRLine(text: top.string, box: VNImageRectForNormalizedRect(obs.boundingBox, w, h))
        }
    }

    static func useCPU(_ request: VNRequest) {
        guard let stages = try? request.supportedComputeStageDevices,
              let cpu = MLComputeDevice.allComputeDevices.first(where: { if case .cpu = $0 { return true } else { return false } })
        else { return }
        for stage in stages.keys { request.setComputeDevice(cpu, for: stage) }
    }

    /// 只留下這台 Mac 的 Vision 支援的語言，避免整個請求失敗
    static func supported(_ wanted: [String], request: VNRecognizeTextRequest) -> [String] {
        guard let available = try? request.supportedRecognitionLanguages() else { return wanted }
        let filtered = wanted.filter(available.contains)
        return filtered.isEmpty ? wanted : filtered
    }

    /// 會讀的條碼種類：QR 和書籍、商品上常見的一維條碼
    static let symbologies: [VNBarcodeSymbology] = [.qr, .ean13, .ean8, .upce, .code128, .code39, .itf14, .dataMatrix, .pdf417]

    public static func detectBarcodes(_ image: CGImage) -> [Barcode] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = symbologies
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            return []
        }
        // 由上而下排，多個條碼時順序跟畫面一致
        return (request.results ?? [])
            .sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }
            .compactMap { obs in
                guard let payload = obs.payloadStringValue, !payload.isEmpty else { return nil }
                return Barcode(symbology: obs.symbology, payload: payload)
            }
    }
}

/// 多個辨識可能同時在背景跑，旗標要上鎖
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value
    init(_ value: Value) { _value = value }
    var value: Value {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}
