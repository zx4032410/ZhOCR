import AppKit
import OCRCore
import ServiceManagement
import SwiftUI

/// 設定視窗：把原本塞在選單列下拉選單裡的開關集中到一頁。
/// 跟 AppDelegate 共用同一組 UserDefaults 鍵，改了立刻生效，不用按儲存。
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private init() {
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: SettingsModel())))
        window.title = "截字 設定"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show() {
        // 選單列 App 平常不在前景，要先叫到前面，視窗才不會躲在別的 App 後面
        NSApp.activate(ignoringOtherApps: true)
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// 不是存在 @AppStorage 的狀態放這裡。不用 @State：它在新版 SDK 是巨集，
/// 只裝 Command Line Tools 時找不到 SwiftUIMacros 外掛，編譯會失敗
final class SettingsModel: ObservableObject {
    @Published var saveFolder = SettingsModel.currentSaveFolder()
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled

    static func currentSaveFolder() -> URL {
        UserDefaults.standard.url(forKey: "saveFolder")
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }
}

struct SettingsView: View {
    @AppStorage("copyAfterCapture") private var copyAfterCapture = true
    @AppStorage("saveAfterCapture") private var saveAfterCapture = false
    @AppStorage("saveAt1x") private var saveAt1x = true
    @AppStorage("joinMode") private var joinMode: JoinMode = .smart
    @AppStorage("normalizePunctuation") private var normalizePunctuation = true
    @AppStorage("simplifiedFirst") private var simplifiedFirst = false
    @AppStorage("recognitionLanguage") private var recognitionLanguage: RecognitionLanguage = .chinese

    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section("截圖之後（⌃1）") {
                Toggle("自動複製到剪貼簿", isOn: $copyAfterCapture)
                Toggle("自動存檔", isOn: $saveAfterCapture)
                Toggle(isOn: $saveAt1x) {
                    Text("存檔縮成 1x")
                    Text("檔案約剩四分之一；剪貼簿仍是原解析度")
                }
                LabeledContent("存檔位置") {
                    HStack(spacing: 8) {
                        Text(FileManager.default.displayName(atPath: model.saveFolder.path))
                            .foregroundStyle(.secondary)
                        Button("更改…", action: chooseFolder)
                        Button("打開") { NSWorkspace.shared.open(model.saveFolder) }
                    }
                }
            }

            Section("文字辨識（⌘O）") {
                Picker(selection: $recognitionLanguage) {
                    Text("中文").tag(RecognitionLanguage.chinese)
                    Text("日文").tag(RecognitionLanguage.japanese)
                    Text("韓文").tag(RecognitionLanguage.korean)
                    Text("自動偵測").tag(RecognitionLanguage.auto)
                } label: {
                    Text("辨識語言")
                    Text("自動偵測可讀中日韓，但中英混排較不準")
                }
                Picker("換行", selection: $joinMode) {
                    Text("智慧合併換行").tag(JoinMode.smart)
                    Text("保留原本換行").tag(JoinMode.keepLines)
                }
                .pickerStyle(.radioGroup)
                Toggle("自動校正全形／半形標點", isOn: $normalizePunctuation)
                Toggle("簡體中文優先", isOn: $simplifiedFirst)
                    .disabled(recognitionLanguage == .korean)
            }

            Section("一般") {
                Toggle("登入時自動啟動", isOn: $model.launchAtLogin)
                    .onChange(of: model.launchAtLogin) { _, on in setLaunchAtLogin(on) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize()
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "選擇"
        panel.directoryURL = model.saveFolder
        if panel.runModal() == .OK, let url = panel.url {
            UserDefaults.standard.set(url, forKey: "saveFolder")
            model.saveFolder = url
        }
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            Toast.show("無法設定自動啟動：\(error.localizedDescription)", symbol: "exclamationmark.triangle.fill", duration: 4)
            model.launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}
