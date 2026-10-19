import CoreGraphics
import Foundation

/// Vision 辨識出的一行文字。`box` 為像素座標，原點在左下（Vision 慣例）。
public struct OCRLine: Equatable, Sendable {
    public var text: String
    public var box: CGRect

    public init(text: String, box: CGRect) {
        self.text = text
        self.box = box
    }
}

public enum JoinMode: String, Sendable, CaseIterable {
    /// 保留 Vision 給的每一行
    case keepLines = "keep"
    /// 依中英文規則把同一段落的行接起來，段落之間保留換行
    case smart = "smart"
}

public struct AssembleOptions: Sendable {
    public var joinMode: JoinMode = .smart
    /// 在中文語境把半形標點轉成全形；在英數語境把全形轉回半形
    public var normalizePunctuation: Bool = true

    public init(joinMode: JoinMode = .smart, normalizePunctuation: Bool = true) {
        self.joinMode = joinMode
        self.normalizePunctuation = normalizePunctuation
    }
}

/// 把辨識結果組成最終文字。
///
/// Shottr 的做法（見 docs/shottr-ocr-analysis.md）是：行之間一律用 "\n" 接，
/// 開啟「移除換行」時用正規式把 `\n+` 換成空白，並且無條件把全形標點換成半形。
/// 這對中文不友善：中文字之間會被插入空白，「，」會變成 ", "。
/// 這裡改成依字元種類決定接法，標點依前後文決定全半形。
public enum TextAssembler {
    public static func assemble(_ lines: [OCRLine], options: AssembleOptions = .init()) -> String {
        let cleaned = lines
            .map { OCRLine(text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines), box: $0.box) }
            .filter { !$0.text.isEmpty }
        guard !cleaned.isEmpty else { return "" }

        var text: String
        switch options.joinMode {
        case .keepLines:
            text = cleaned.map(\.text).joined(separator: "\n")
        case .smart:
            text = smartJoin(cleaned)
        }
        if options.normalizePunctuation {
            text = text
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { normalizePunctuation(String($0)) }
                .joined(separator: "\n")
        }
        return text
    }

    // MARK: - 接行

    static func smartJoin(_ lines: [OCRLine]) -> String {
        let heights = lines.map(\.box.height).sorted()
        let lineHeight = max(heights[heights.count / 2], 1)
        let left = lines.map(\.box.minX).min() ?? 0
        let right = lines.map(\.box.maxX).max() ?? 0

        var result = lines[0].text
        for i in 1..<lines.count {
            let prev = lines[i - 1]
            let cur = lines[i]
            if isParagraphBreak(prev: prev, cur: cur, lineHeight: lineHeight, left: left, right: right) {
                result += "\n" + cur.text
            } else {
                result = joinLine(result, cur.text)
            }
        }
        return result
    }

    static func isParagraphBreak(prev: OCRLine, cur: OCRLine, lineHeight: CGFloat,
                                 left: CGFloat, right: CGFloat) -> Bool {
        // 下一行反而在上方：換欄或版面跳動
        if cur.box.maxY > prev.box.maxY { return true }
        // 行距明顯變大
        if prev.box.minY - cur.box.maxY > lineHeight * 0.8 { return true }
        // 首行縮排（中文段落常見空兩格）
        if cur.box.minX - left > lineHeight * 1.5 { return true }
        // 上一行以句末標點結尾，而且沒寫到行尾
        if let last = prev.text.last, sentenceEnders.contains(last),
           right - prev.box.maxX > lineHeight * 1.5 {
            return true
        }
        return false
    }

    /// 把下一行接到目前文字後面
    static func joinLine(_ head: String, _ tail: String) -> String {
        guard let a = head.last, let b = tail.first else { return head + tail }
        // 英文斷字：exam- + ple → example
        if a == "-", head.count >= 2,
           head[head.index(head.endIndex, offsetBy: -2)].isLetter, b.isLowercase {
            return String(head.dropLast()) + tail
        }
        if isCJK(a) || isCJK(b) { return head + tail }
        return head + " " + tail
    }

    // MARK: - 標點

    static let sentenceEnders: Set<Character> = ["。", "！", "？", "：", "；", "」", "』", "…", ".", "!", "?", ":"]

    static let halfToFull: [Character: Character] = [
        ",": "，", ".": "。", "?": "？", "!": "！", ":": "：", ";": "；", "(": "（", ")": "）",
    ]
    static let fullToHalf: [Character: Character] = [
        "，": ",", "。": ".", "？": "?", "！": "!", "：": ":", "；": ";", "（": "(", "）": ")",
        "％": "%", "＄": "$", "＂": "\"", "－": "-", "．": ".",
    ]

    /// 依前後文決定標點全半形，並移除 Vision 在中文字之間多插的空白
    static func normalizePunctuation(_ line: String) -> String {
        var chars = Array(line)

        // 1. 移除夾在中文字（含全形標點）之間的空白
        // 中英混排的空白（例如「使用 Swift 開發」）保留
        var compact: [Character] = []
        for (i, c) in chars.enumerated() {
            if c == " ", let p = compact.last, i + 1 < chars.count {
                let n = chars[i + 1]
                if (isCJK(p) && isCJK(n)) || isFullwidthPunct(p) || isFullwidthPunct(n)
                    || (isCJK(p) && halfToFull[n] != nil) {
                    continue
                }
            }
            compact.append(c)
        }
        chars = compact

        // 2. 依鄰近字元轉換
        var converted: [Character] = []
        for i in chars.indices {
            let c = chars[i]
            let prev = neighbor(chars, from: i, step: -1)
            let next = neighbor(chars, from: i, step: 1)
            if let full = halfToFull[c] {
                // 小數點、時間、網址等：前後都是英數就不動
                if let p = prev, let n = next, isLatinOrDigit(p), isLatinOrDigit(n) {
                    converted.append(c)
                } else if prev.map(isCJK) == true || (prev == nil && next.map(isCJK) == true) {
                    converted.append(full)
                } else {
                    converted.append(c)
                }
            } else if let half = fullToHalf[c],
                      prev.map(isLatinOrDigit) ?? true, next.map(isLatinOrDigit) ?? true,
                      prev != nil || next != nil {
                converted.append(half)
                // 英文句讀後面補空白：Hello，world → Hello, world
                if ",.!?:;".contains(half), let n = next, n.isLetter, chars.indices.contains(i + 1), chars[i + 1] != " " {
                    converted.append(" ")
                }
            } else {
                converted.append(c)
            }
        }

        // 3. 全形標點後面的空白是多餘的
        var out: [Character] = []
        for c in converted {
            if c == " ", let p = out.last, isFullwidthPunct(p) { continue }
            out.append(c)
        }
        return String(out)
    }

    static func neighbor(_ chars: [Character], from i: Int, step: Int) -> Character? {
        var j = i + step
        while j >= 0 && j < chars.count {
            if chars[j] != " " { return chars[j] }
            j += step
        }
        return nil
    }

    // MARK: - 字元分類

    /// 不用空白分詞、標點用全形的文字：中日文字、注音、假名與全形符號。
    /// 韓文刻意不算：它跟英文一樣用空白分詞、用半形標點，算進來會被黏成一串、句點變「。」
    public static func isCJK(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        switch v {
        case 0x3000...0x303F, // CJK 標點
             0x3040...0x30FF, // 假名
             0x3100...0x312F, 0x31A0...0x31BF, // 注音
             0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F, // 漢字
             0xFF00...0xFFEF: // 全形
            return true
        default:
            return false
        }
    }

    static func isFullwidthPunct(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x3000...0x303F).contains(v) || ((0xFF00...0xFFEF).contains(v) && !c.isLetter && !c.isNumber)
    }

    static func isLatinOrDigit(_ c: Character) -> Bool {
        c.isASCII && (c.isLetter || c.isNumber)
    }
}
