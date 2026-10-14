import Testing
import Vision
@testable import OCRCore

@Suite struct BarcodeTests {
    @Test func 書背EAN13視為ISBN() {
        #expect(Barcode(symbology: .ean13, payload: "9789571234567").isISBN)
        #expect(Barcode(symbology: .ean13, payload: "9791234567896").isISBN)
        #expect(!Barcode(symbology: .ean13, payload: "4710088123456").isISBN) // 一般商品條碼
        #expect(!Barcode(symbology: .qr, payload: "9789571234567").isISBN)
    }

    @Test func 同時有ISBN和書碼時只留ISBN() {
        let result = Barcode.result(from: [
            Barcode(symbology: .ean13, payload: "9789571234567"),
            Barcode(symbology: .ean13, payload: "4710088123456"),
        ])
        #expect(result?.kind == .isbn)
        #expect(result?.text == "9789571234567")
    }

    @Test func 只有QRCode() {
        let result = Barcode.result(from: [Barcode(symbology: .qr, payload: "https://example.com")])
        #expect(result?.kind == .qrCode)
        #expect(result?.text == "https://example.com")
    }

    @Test func 重複的條碼只複製一次() {
        let code = Barcode(symbology: .code128, payload: "ABC-123")
        let result = Barcode.result(from: [code, code])
        #expect(result?.kind == .barcode)
        #expect(result?.text == "ABC-123")
    }

    @Test func 沒有條碼() {
        #expect(Barcode.result(from: []) == nil)
    }
}
