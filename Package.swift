// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ZhOCR",
    platforms: [.macOS(.v14)],
    targets: [
        // 純邏輯：Vision 呼叫 + 中文排版整理，可單獨測試
        .target(name: "OCRCore"),
        // 選單列 App + 命令列模式
        .executableTarget(name: "ZhOCR", dependencies: ["OCRCore"]),
        .testTarget(name: "OCRCoreTests", dependencies: ["OCRCore"]),
    ],
    swiftLanguageModes: [.v5]
)
