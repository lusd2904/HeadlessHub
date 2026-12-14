import SwiftUI
import AppKit
import HeadlessHubCore

@MainActor
struct SettingsView: View {
    @Bindable var viewModel: AppViewModel
    @ViewState private var draft = AppSettings()
    @ViewState private var localError: String?
    @ViewState private var didSave = false
    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    HStack {
                        Text("本机浏览器引擎").font(.headline)
                        Spacer()
                        Button("重新探测") { Task { await viewModel.detectEngines() } }.disabled(viewModel.isDetectingEngines)
                        Button("添加浏览器…") { Task { await viewModel.addCustomEngine(); draft = viewModel.settings } }
                    }
                    if viewModel.engines.isEmpty { Text("尚未检测到可用浏览器，请手动添加 Chromium 浏览器。").foregroundStyle(.secondary) }
                    ForEach(viewModel.engines) { engine in
                        HStack(alignment: .top) {
                            Image(systemName: engine.isAvailable ? "checkmark.circle.fill" : "exclamationmark.circle").foregroundStyle(engine.isAvailable ? Color.green : Color.orange)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(engine.name).font(.headline)
                                    Text(engine.version ?? "版本未知").font(.caption).foregroundStyle(.secondary)
                                    if engine.isEmbedded {
                                        Text("推荐 · 内嵌零弹窗")
                                            .font(.caption2)
                                            .foregroundStyle(.green)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.green.opacity(0.12), in: Capsule())
                                    }
                                }
                                Text(engine.isEmbedded ? "内置于本客户端窗口内，每实例独立隔离 Cookie、本地存储与代理。" : engine.executablePath)
                                    .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            Spacer()
                            if !engine.isEmbedded && viewModel.settings.customEnginePaths.contains(engine.executablePath) {
                                Button { Task { await viewModel.removeCustomEngine(engine.executablePath); draft = viewModel.settings } } label: { Image(systemName: "minus.circle") }.help("移除此自定义引擎")
                            }
                        }.padding(.vertical, 4)
                    }
                    ForEach(viewModel.settings.customEnginePaths.filter { path in !viewModel.engines.contains { $0.executablePath == path } }, id: \.self) { path in
                        HStack { Text("不可用：\(path)").font(.caption.monospaced()).foregroundStyle(.orange); Spacer(); Button("移除") { Task { await viewModel.removeCustomEngine(path); draft = viewModel.settings } } }
                    }
                }
                Section("全局默认") {
                    EnginePicker(engines: viewModel.engines, path: $draft.defaultEnginePath)
                    Toggle("退出时确认关闭运行中的实例", isOn: $draft.confirmOnQuitWithRunningInstances)
                }
                Section("外部 Chromium 引擎默认参数") {
                    HStack {
                        TextField("起始端口", value: $draft.portRangeStart, format: .number.grouping(.never))
                        Text("至").foregroundStyle(.secondary)
                        TextField("结束端口", value: $draft.portRangeEnd, format: .number.grouping(.never))
                    }
                    HStack {
                        TextField("数据根目录", text: $draft.dataRootDirectory)
                        Button("选择…") { chooseDataRoot() }
                    }
                    Picker("资源与总览刷新频率", selection: $draft.autoRefreshIntervalSeconds) {
                        Text("1 秒").tag(1.0)
                        Text("3 秒").tag(3.0)
                        Text("5 秒").tag(5.0)
                        Text("10 秒").tag(10.0)
                        if ![1.0, 3.0, 5.0, 10.0].contains(draft.autoRefreshIntervalSeconds) { Text("\(draft.autoRefreshIntervalSeconds, specifier: "%.1f") 秒").tag(draft.autoRefreshIntervalSeconds) }
                    }
                    Toggle("外部浏览器默认以无头模式启动（隐藏窗口）", isOn: $draft.defaultHeadlessMode)
                    Toggle("外部浏览器默认启用 GPU 硬件加速（Apple Metal）", isOn: $draft.enableGPUAcceleration)
                    Text("以上端口与开关仅在选用 Google Chrome 等外部 Chromium 引擎时使用；默认内置 WebKit 引擎完全内嵌于客户端窗口内。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let localError { Text(localError).foregroundStyle(.red).textSelection(.enabled) }
            }.formStyle(.grouped)
            Divider()
            HStack {
                if didSave { Label("设置已保存", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green) }
                Spacer()
                Button("恢复已保存设置") { draft = viewModel.settings; localError = nil; didSave = false }
                Button("保存设置") {
                    if viewModel.saveSettings(draft) { localError = nil; didSave = true }
                    else { localError = viewModel.errorMessage; didSave = false }
                }.buttonStyle(.borderedProminent)
            }.padding(16)
        }.onAppear { draft = viewModel.settings }
    }
    private func chooseDataRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { draft.dataRootDirectory = url.path }
    }
}
