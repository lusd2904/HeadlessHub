import SwiftUI
import AppKit
import HeadlessHubCore

@MainActor
struct ProfileEditorSheet: View {
    let viewModel: AppViewModel
    @ViewState private var profile: BrowserProfile
    @ViewState private var preferredPort: String
    @ViewState private var localError: String?
    @Environment(\.dismiss) private var dismiss

    init(viewModel: AppViewModel, profile: BrowserProfile) {
        self.viewModel = viewModel
        _profile = ViewState(initialValue: profile)
        _preferredPort = ViewState(initialValue: profile.preferredPort.map(String.init) ?? "")
    }
    private var isEditing: Bool { viewModel.profiles.contains { $0.id == profile.id } }
    private var selectedIsEmbedded: Bool { viewModel.engine(for: profile)?.isEmbedded == true }
    var body: some View {
        VStack(spacing: 0) {
            HStack { Text(isEditing ? "编辑浏览器实例" : "新建浏览器实例").font(.title2.bold()); Spacer() }.padding(20)
            Divider()
            Form {
                Section("基础信息") {
                    TextField("实例名称", text: $profile.name)
                    TextField("分组", text: $profile.group)
                    TextField("初始网址", text: $profile.initialURL)
                    EnginePicker(engines: viewModel.engines, path: $profile.enginePath)
                    if !selectedIsEmbedded {
                        Picker("运行模式", selection: $profile.headless) {
                            Text("桌面窗口（可见窗口，推荐）").tag(false)
                            Text("无头模式（隐藏后台窗口）").tag(true)
                        }
                        if viewModel.engine(for: profile)?.isHeadlessOnly == true { Text("当前引擎仅支持无头模式。").font(.caption).foregroundStyle(.secondary) }
                    }
                }
                Section(selectedIsEmbedded ? "会话存储隔离" : "数据与调试") {
                    Picker("存储模式", selection: $profile.dataDirMode) {
                        ForEach(DataDirMode.allCases, id: \.self) { mode in Text(mode.displayName).tag(mode) }
                    }
                    if selectedIsEmbedded {
                        Text("每个内置实例拥有完全独立的 Cookie、登录态、本地存储与代理，全部在客户端内直接打开，不会弹出外部浏览器。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        if profile.dataDirMode == .persistent {
                            HStack {
                                TextField("自定义路径（留空自动分配）", text: optionalString($profile.customDataDir))
                                Button("选择…") { chooseDirectory() }
                            }
                        } else { Text("临时目录在实例停止后自动清理。").font(.caption).foregroundStyle(.secondary) }
                        TextField("首选调试端口（留空自动分配）", text: $preferredPort)
                    }
                }
                if !selectedIsEmbedded {
                    Section("页面视口") {
                        ViewportPicker(viewport: $profile.viewport)
                        HStack {
                            TextField("宽度", value: $profile.viewport.width, format: .number.grouping(.never))
                            Text("×").foregroundStyle(.secondary)
                            TextField("高度", value: $profile.viewport.height, format: .number.grouping(.never))
                        }
                    }
                }
                Section(selectedIsEmbedded ? "网络与身份" : "高级配置") {
                    TextField("代理服务器", text: optionalString($profile.proxyServer), prompt: Text("http://127.0.0.1:7890"))
                    TextField("User-Agent", text: optionalString($profile.userAgent))
                    Toggle("忽略证书错误", isOn: $profile.ignoreCertificateErrors)
                    if !selectedIsEmbedded {
                        Toggle("启用 GPU 硬件加速（Metal）", isOn: Binding(
                            get: { !profile.disableGPU },
                            set: { profile.disableGPU = !$0 }
                        ))
                        Text(profile.disableGPU
                            ? "当前为软件渲染模式，仅在排查特殊页面显卡兼容性问题时建议关闭。"
                            : "已启用 Apple Metal 硬件光栅化与零拷贝合成，可显著降低动画与视频卡顿。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("额外启动参数", text: $profile.extraArguments, axis: .vertical).lineLimit(2...4).font(.system(.body, design: .monospaced))
                    }
                }
                if isEditing, viewModel.runtime(profile.id).status.isActive { Text("配置修改将在下次启动时生效。").font(.caption).foregroundStyle(.secondary) }
                if let localError { Text(localError).foregroundStyle(.red).textSelection(.enabled) }
            }.formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isEditing ? "保存配置" : "创建实例") { save() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }.padding(16)
        }.frame(width: 640, height: 710)
    }
    private func optionalString(_ binding: Binding<String?>) -> Binding<String> {
        Binding(get: { binding.wrappedValue ?? "" }, set: { binding.wrappedValue = $0.isEmpty ? nil : $0 })
    }
    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK { profile.customDataDir = panel.url?.path }
    }
    private func save() {
        let text = preferredPort.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { profile.preferredPort = nil }
        else if let port = Int(text), (1...65535).contains(port) { profile.preferredPort = port }
        else { localError = "首选端口必须为 1 至 65535 之间的整数。"; return }
        if viewModel.engine(for: profile)?.isHeadlessOnly == true { profile.headless = true }
        if let path = profile.customDataDir, !path.hasPrefix("/") { localError = "自定义数据目录必须为绝对路径。"; return }
        if viewModel.saveProfile(profile) { dismiss() } else { localError = viewModel.errorMessage }
    }
}
