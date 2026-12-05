import AppKit
import OCRCore
import ServiceManagement
import SwiftUI

/// 設定視窗：把原本塞在選單列下拉選單裡的開關集中到一頁。
/// 跟 AppDelegate 共用同一組 UserDefaults 鍵，改了立刻生效，不用按儲存。
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private init() {
        // 視窗標題跟著右邊頁面名稱走，由 SettingsView 裡的 WindowTitle 設定
        let window = SettingsWindow(contentViewController: NSHostingController(rootView: SettingsView(model: SettingsModel())))
        // 側欄延伸到標題列下方（紅綠燈落在側欄裡），標題列透明無底色、無水平分隔線，與內容區無縫銜接
        window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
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

/// 選單列 App 沒有「編輯」選單，⌘V／⌘C／⌘X／⌘A／⌘Z 不會自己送到輸入框，要在視窗層接手
final class SettingsWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              firstResponder is NSText else { return super.performKeyEquivalent(with: event) }
        let action: Selector
        switch event.charactersIgnoringModifiers {
        case "v": action = #selector(NSText.paste(_:))
        case "c": action = #selector(NSText.copy(_:))
        case "x": action = #selector(NSText.cut(_:))
        case "a": action = #selector(NSText.selectAll(_:))
        case "z": action = Selector(("undo:"))
        default: return super.performKeyEquivalent(with: event)
        }
        return NSApp.sendAction(action, to: nil, from: self)
    }
}

/// 不是存在 @AppStorage 的狀態放這裡。不用 @State：它在新版 SDK 是巨集，
/// 只裝 Command Line Tools 時找不到 SwiftUIMacros 外掛，編譯會失敗
final class SettingsModel: ObservableObject {
    @Published var saveFolder = SettingsModel.currentSaveFolder()
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    /// API Key 存鑰匙圈，不走 @AppStorage
    @Published var apiKey = Keychain.read(ChatSettings.apiKeyAccount) ?? ""
    /// 眼睛按鈕：顯示／隱藏 API Key
    @Published var showAPIKey = false

    enum TestState: Equatable { case idle, testing, passed(String), failed(String) }
    @Published var test = TestState.idle

    /// 「測試連線」：用目前的設定實際問模型一句話。走跟預覽對話框同一段程式，
    /// 所以網址、Key、模型名稱、捷徑名稱哪裡填錯，看到的錯誤訊息都跟實際使用時一樣
    func testConnection() {
        guard let backend = ChatSettings.makeBackend() else {
            test = .failed("這台 Mac 用不了目前選的模型來源")
            return
        }
        guard let input = ChatSettings.testInput() else { return }
        test = .testing
        Task { @MainActor in
            let start = Date()
            var notices: [String] = []
            do {
                let answer = try await backend.reply(input, onText: { _ in }, onNotice: { notices.append($0) })
                let reply = answer.trimmingCharacters(in: .whitespacesAndNewlines)
                var summary = String(format: "成功，%.1f 秒。模型回答：", Date().timeIntervalSince(start))
                    + (reply.count > 40 ? reply.prefix(40) + "…" : reply)
                if !notices.isEmpty { summary += "\n" + notices.joined(separator: "\n") }
                self.test = .passed(summary)
            } catch {
                self.test = .failed(error.localizedDescription)
            }
        }
    }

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
    // 鍵名與預設值要跟 ChatSettings 一致
    @AppStorage("chatBackend") private var chatBackend: ChatBackendKind = .appleLocal
    @AppStorage("chatShortcutName") private var chatShortcutName = ChatSettings.defaultShortcutName
    @AppStorage("chatBaseURL") private var chatBaseURL = ""
    @AppStorage("chatModel") private var chatModel = ""
    @AppStorage("chatSendsImage") private var chatSendsImage = true
    @AppStorage("chatReasoning") private var chatReasoning = ""

    @ObservedObject var model: SettingsModel

    /// 左側選到哪一頁；存起來，下次打開停在同一頁
    @AppStorage("settingsPane") private var pane: SettingsPane = .capture

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { pane }, set: { if let p = $0 { pane = p } })) {
                ForEach(SettingsPane.allCases) { item in
                    Label { Text(item.title) } icon: { PaneIcon(pane: item) }
                        .tag(item)
                }
            }
            .navigationSplitViewColumnWidth(180)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            Group {
                switch pane {
                case .capture: capturePane
                case .ocr: ocrPane
                case .chat: chatPane
                case .general: generalPane
                }
            }
            .formStyle(.grouped)
            // 視窗是 AppKit 開的，navigationTitle 傳不到標題列，直接改視窗標題
            .background(WindowTitle(title: pane.title))
        }
        .frame(width: 700, height: 540)
    }

    private var capturePane: some View {
        Form {
            Section {
                LabeledContent("快捷鍵") { KeyCaps(keys: ["⌃", "1"]) }
            }
            Section("截圖之後") {
                Toggle("自動複製到剪貼簿", isOn: $copyAfterCapture)
                Toggle("自動存檔", isOn: $saveAfterCapture)
            }
            Section("存檔") {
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
        }
    }

    private var ocrPane: some View {
        Form {
            Section {
                LabeledContent("快捷鍵") { KeyCaps(keys: ["⌘", "O"]) }
            }
            Section("辨識") {
                Picker(selection: $recognitionLanguage) {
                    Text("中文").tag(RecognitionLanguage.chinese)
                    Text("日文").tag(RecognitionLanguage.japanese)
                    Text("韓文").tag(RecognitionLanguage.korean)
                    Text("自動偵測").tag(RecognitionLanguage.auto)
                } label: {
                    Text("辨識語言")
                    Text("中文模式遇到韓文或日文假名會自動改讀")
                }
                Toggle("簡體中文優先", isOn: $simplifiedFirst)
                    .disabled(recognitionLanguage == .korean)
            }
            Section("排版") {
                Picker("換行", selection: $joinMode) {
                    Text("智慧合併換行").tag(JoinMode.smart)
                    Text("保留原本換行").tag(JoinMode.keepLines)
                }
                .pickerStyle(.radioGroup)
                Toggle("自動校正全形／半形標點", isOn: $normalizePunctuation)
            }
        }
    }

    private var chatPane: some View {
        Form {
            Section("模型") {
                Picker(selection: $chatBackend) {
                    Text("關閉").tag(ChatBackendKind.off)
                    Text("Apple 本機").tag(ChatBackendKind.appleLocal)
                    Text("Apple 雲端（透過捷徑）").tag(ChatBackendKind.appleShortcut)
                    Text("OpenAI 相容 API").tag(ChatBackendKind.openAICompatible)
                } label: {
                    Text("模型來源")
                    Text(backendNote)
                }
                switch chatBackend {
                case .appleShortcut:
                    TextField("捷徑名稱", text: $chatShortcutName, prompt: Text(ChatSettings.defaultShortcutName))
                    LabeledContent {
                        Button("打開捷徑 App") {
                            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Shortcuts.app"))
                        }
                    } label: {
                        Text("建立方式")
                        Text("新增同名捷徑，加入「使用 Cloud 模型」動作，提示欄只放「捷徑輸入」變數，其他留給截字填")
                    }
                case .openAICompatible:
                    VStack(alignment: .leading, spacing: 6) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("網址")
                            Text(verbatim: "填到 /v1 為止，例如 Ollama 是 http://localhost:11434/v1")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        TextField("", text: $chatBaseURL, prompt: Text(verbatim: "https://api.openai.com/v1"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: .infinity)
                    }
                    LabeledContent("模型") {
                        TextField("", text: $chatModel, prompt: Text("gpt-4o-mini、gemini-2.5-flash…"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.leading)
                            .frame(width: 240)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("API Key")
                        HStack(spacing: 6) {
                            Group {
                                if model.showAPIKey {
                                    TextField("", text: $model.apiKey, prompt: Text("本機模型可留空"))
                                } else {
                                    SecureField("", text: $model.apiKey, prompt: Text("本機模型可留空"))
                                }
                            }
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: .infinity)
                            Button { model.showAPIKey.toggle() } label: {
                                Image(systemName: model.showAPIKey ? "eye.slash" : "eye")
                                    .frame(width: 20, height: 20)
                            }
                            .buttonStyle(.borderless)
                            .help(model.showAPIKey ? "隱藏 API Key" : "顯示 API Key")
                        }
                    }
                    .onChange(of: model.apiKey) { _, key in Keychain.write(key, account: ChatSettings.apiKeyAccount) }
                    Picker(selection: $chatReasoning) {
                        Text("不指定").tag("")
                        Text("關閉思考").tag("none")
                        Text("極低").tag("minimal")
                        Text("低").tag("low")
                        Text("中").tag("medium")
                        Text("高").tag("high")
                    } label: {
                        Text("思考等級")
                        Text("推理模型（如 Gemini 3／4、o 系列）回答慢時改成「極低」或「低」；一般模型請維持不指定")
                    }
                    Toggle(isOn: $chatSendsImage) {
                        Text("模型看得懂圖片")
                        Text("沒打勾只送辨識出的文字；送圖被拒絕時也會自動改送文字")
                    }
                default:
                    EmptyView()
                }
            }
            if chatBackend != .off {
                Section {
                    LabeledContent {
                        Button("測試") { model.testConnection() }
                            .disabled(model.test == .testing)
                    } label: {
                        Text("測試連線")
                        testStatus
                    }
                }
            }
        }
        .onChange(of: chatBackend) { _, _ in model.test = .idle }
    }

    private var generalPane: some View {
        Form {
            Section {
                Toggle("登入時自動啟動", isOn: $model.launchAtLogin)
                    .onChange(of: model.launchAtLogin) { _, on in setLaunchAtLogin(on) }
            }
        }
    }

    @ViewBuilder private var testStatus: some View {
        switch model.test {
        case .idle: Text("用目前的設定實際問模型一句話")
        case .testing: Text("測試中…")
        case .passed(let summary): Text(summary).foregroundStyle(.green)
        case .failed(let message): Text(message).foregroundStyle(.red)
        }
    }

    private var backendNote: String {
        switch chatBackend {
        case .off: return "預覽視窗不顯示對話框"
        case .appleLocal:
            if #available(macOS 27, *) { return "免設定，截圖不會離開這台 Mac；適合翻譯、摘要短文" }
            return "需要 macOS 27 以上，這台 Mac 不會顯示對話框"
        case .appleShortcut: return "比本機模型準，有每日次數上限；每次回答約 2～10 秒"
        case .openAICompatible: return "Ollama、OpenAI、Gemini 等；網址不是本機就標成「雲端」"
        }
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

/// 設定視窗左側的頁籤
enum SettingsPane: String, CaseIterable, Identifiable {
    case capture, ocr, chat, general
    var id: Self { self }

    var title: String {
        switch self {
        case .capture: return "截圖"
        case .ocr: return "文字辨識"
        case .chat: return "AI 對話"
        case .general: return "一般"
        }
    }

    /// 側欄圖示底色漸層（由上而下），調低飽和度讓深色／淺色側欄都柔和耐看
    var gradientColors: [Color] {
        switch self {
        case .capture: return [Color(red: 0.25, green: 0.56, blue: 0.96), Color(red: 0.16, green: 0.42, blue: 0.88)]
        case .ocr:     return [Color(red: 0.42, green: 0.44, blue: 0.95), Color(red: 0.31, green: 0.31, blue: 0.85)]
        case .chat:    return [Color(red: 0.64, green: 0.38, blue: 0.95), Color(red: 0.49, green: 0.25, blue: 0.86)]
        case .general: return [Color(red: 0.44, green: 0.49, blue: 0.56), Color(red: 0.32, green: 0.36, blue: 0.43)]
        }
    }
}

/// 側欄圖示：柔和彩色圓角方塊配白色 Lucide 線性圖示，四周留足呼吸空間
private struct PaneIcon: View {
    let pane: SettingsPane
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        LucidePaneShape(pane: pane)
            .stroke(.white.opacity(0.95), style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round))
            .frame(width: 13, height: 13)
            .frame(width: 22, height: 22)
            .background(
                LinearGradient(colors: pane.gradientColors, startPoint: .top, endPoint: .bottom),
                in: shape
            )
            .overlay(shape.strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
    }
}

/// Lucide Icons（https://lucide.dev，ISC License）24×24 向量路徑
/// 對應：camera（截圖）、scan-text（文字辨識）、sparkles（AI 對話）、sliders-horizontal（一般）
private struct LucidePaneShape: Shape {
    let pane: SettingsPane

    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24
        let ox = rect.minX + (rect.width - 24 * s) / 2
        let oy = rect.minY + (rect.height - 24 * s) / 2
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }

        var p = Path()
        switch pane {
        case .capture:
            // Lucide: camera
            p.move(to: pt(10, 4))
            p.addLine(to: pt(14, 4))
            p.addLine(to: pt(16.2, 7))
            p.addArc(tangent1End: pt(22, 7), tangent2End: pt(22, 20), radius: 2 * s)
            p.addArc(tangent1End: pt(22, 20), tangent2End: pt(2, 20), radius: 2 * s)
            p.addArc(tangent1End: pt(2, 20), tangent2End: pt(2, 7), radius: 2 * s)
            p.addArc(tangent1End: pt(2, 7), tangent2End: pt(7.8, 7), radius: 2 * s)
            p.addLine(to: pt(7.8, 7))
            p.closeSubpath()
            p.addEllipse(in: CGRect(x: ox + 9 * s, y: oy + 10 * s, width: 6 * s, height: 6 * s))

        case .ocr:
            // Lucide: scan-text
            p.move(to: pt(3, 7))
            p.addArc(tangent1End: pt(3, 3), tangent2End: pt(7, 3), radius: 2 * s)
            p.addLine(to: pt(7, 3))

            p.move(to: pt(17, 3))
            p.addArc(tangent1End: pt(21, 3), tangent2End: pt(21, 7), radius: 2 * s)
            p.addLine(to: pt(21, 7))

            p.move(to: pt(21, 17))
            p.addArc(tangent1End: pt(21, 21), tangent2End: pt(17, 21), radius: 2 * s)
            p.addLine(to: pt(17, 21))

            p.move(to: pt(7, 21))
            p.addArc(tangent1End: pt(3, 21), tangent2End: pt(3, 17), radius: 2 * s)
            p.addLine(to: pt(3, 17))

            p.move(to: pt(7, 8)); p.addLine(to: pt(15, 8))
            p.move(to: pt(7, 12)); p.addLine(to: pt(17, 12))
            p.move(to: pt(7, 16)); p.addLine(to: pt(13, 16))

        case .chat:
            // Lucide: sparkles
            p.move(to: pt(12, 2.5))
            p.addQuadCurve(to: pt(21.5, 12), control: pt(13.8, 10.2))
            p.addQuadCurve(to: pt(12, 21.5), control: pt(13.8, 13.8))
            p.addQuadCurve(to: pt(2.5, 12), control: pt(10.2, 13.8))
            p.addQuadCurve(to: pt(12, 2.5), control: pt(10.2, 10.2))
            p.closeSubpath()

            p.move(to: pt(20, 2)); p.addLine(to: pt(20, 6))
            p.move(to: pt(18, 4)); p.addLine(to: pt(22, 4))
            p.addEllipse(in: CGRect(x: ox + 2.5 * s, y: oy + 18.5 * s, width: 3 * s, height: 3 * s))

        case .general:
            // Lucide: sliders-horizontal
            p.move(to: pt(3, 5)); p.addLine(to: pt(10, 5))
            p.move(to: pt(14, 3)); p.addLine(to: pt(14, 7))
            p.move(to: pt(14, 5)); p.addLine(to: pt(21, 5))

            p.move(to: pt(3, 12)); p.addLine(to: pt(8, 12))
            p.move(to: pt(8, 10)); p.addLine(to: pt(8, 14))
            p.move(to: pt(12, 12)); p.addLine(to: pt(21, 12))

            p.move(to: pt(3, 19)); p.addLine(to: pt(12, 19))
            p.move(to: pt(16, 17)); p.addLine(to: pt(16, 21))
            p.move(to: pt(16, 19)); p.addLine(to: pt(21, 19))
        }
        return p
    }
}

/// 快捷鍵的鍵帽樣式，只顯示不能改（⌃1／⌘O 刻意沿用 Shottr 的按法）
private struct KeyCaps: View {
    let keys: [String]
    var body: some View {
        HStack(spacing: 4) {
            ForEach(keys, id: \.self) { key in
                Text(key)
                    .font(.system(size: 12, weight: .medium))
                    .frame(minWidth: 22, minHeight: 20)
                    .padding(.horizontal, 2)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
        }
    }
}

/// 把 SwiftUI 的狀態寫到所在 NSWindow 的標題
private struct WindowTitle: NSViewRepresentable {
    let title: String
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { view.window?.title = title }
    }
}
