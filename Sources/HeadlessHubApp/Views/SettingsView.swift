import SwiftUI
import AppKit
import HeadlessHubCore

@MainActor
struct SettingsView: View {
    @Bindable var viewModel: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var draft = AppSettings()
    @ViewState private var localError: String?
    @ViewState private var didSave = false

    private var customSkinBinding: Binding<Color> {
        Binding(
            get: {
                (SkinHexColor.parseHex(viewModel.settings.customSkinHex)
                    ?? AppSkin.custom.accentRGB()).swiftUIColor
            },
            set: { newColor in
                if let hex = skinHexString(from: newColor) {
                    viewModel.applyCustomSkinHex(hex)
                }
            }
        )
    }

    var body: some View {
        let resolvedTheme = ResolvedAppTheme(settings: viewModel.settings, systemColorScheme: colorScheme)
        VStack(spacing: 0) {
            Form {
                Section("外观与多彩皮肤") {
                    Picker(
                        "外观模式",
                        selection: Binding(
                            get: { viewModel.settings.appearanceMode },
                            set: { viewModel.applyAppearanceMode($0) }
                        )
                    ) {
                        ForEach(AppAppearanceMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
                        spacing: 10
                    ) {
                        ForEach(AppSkin.allCases) { skin in
                            SkinPreviewCard(
                                skin: skin,
                                customHex: viewModel.settings.customSkinHex,
                                isSelected: viewModel.settings.skin == skin,
                                isDark: resolvedTheme.isDark
                            ) {
                                viewModel.applySkin(skin)
                            }
                        }
                    }
                    .padding(.vertical, 4)

                    HStack(spacing: 8) {
                        Text("自定义主题色")
                        Spacer()
                        ForEach(SkinHexColor.presetCustomHexes, id: \.self) { hex in
                            let swatch = (SkinHexColor.parseHex(hex) ?? AppSkin.custom.accentRGB()).swiftUIColor
                            let selectedSwatch = viewModel.settings.skin == .custom
                                && viewModel.settings.customSkinHex == hex
                            Button {
                                viewModel.applyCustomSkinHex(hex)
                            } label: {
                                Circle()
                                    .fill(swatch)
                                    .frame(width: 20, height: 20)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(Color.white.opacity(0.85), lineWidth: selectedSwatch ? 2 : 0)
                                    )
                            }
                            .buttonStyle(.plain)
                            .help("切换自定义主题色 \(hex)")
                        }
                        ColorPicker("取色器", selection: customSkinBinding, supportsOpacity: false)
                            .labelsHidden()
                        Text(viewModel.settings.customSkinHex)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }

                    Text("皮肤与外观即时生效并自动保存，不会影响已开启的浏览器与登录态。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("快捷操作与实例控制") {
                    HStack(spacing: 8) {
                        Button { viewModel.newProfile() } label: { Label("新建实例", systemImage: "plus") }
                        Button { viewModel.showsBatchCreate = true } label: { Label("批量多开", systemImage: "square.grid.2x2") }
                        Button { Task { await viewModel.startAll() } } label: { Label("全部启动", systemImage: "play.circle") }
                            .disabled(viewModel.profiles.isEmpty)
                        Button { Task { await viewModel.suspendAll() } } label: { Label("全部挂起", systemImage: "pause.circle") }
                            .disabled(viewModel.runningCount == 0)
                        Button { Task { await viewModel.stopAll() } } label: { Label("全部停止", systemImage: "stop.circle") }
                            .disabled(!viewModel.runtimes.values.contains { $0.status.canStop })
                    }
                    .controlSize(.small)

                    Toggle("显示地址栏与调试面板", isOn: $viewModel.showsInspectorPanels)
                    Picker(
                        "实例标签栏",
                        selection: Binding(
                            get: { viewModel.settings.tabBarDisplayMode },
                            set: { viewModel.applyTabBarDisplayMode($0) }
                        )
                    ) {
                        ForEach(AppTabBarDisplayMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    Toggle(
                        "收起侧边栏为小图标栏",
                        isOn: Binding(
                            get: { viewModel.isSidebarCollapsed },
                            set: { viewModel.setSidebarCollapsed($0) }
                        )
                    )
                }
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
                Section("会话挂起与退出") {
                    Toggle("启动软件时自动恢复上次打开的浏览器", isOn: $draft.restoreSessionOnLaunch)
                    Toggle("启动时保持挂起（点击再唤醒，节省内存）", isOn: $draft.lazyWakeSuspendedOnLaunch)
                        .disabled(!draft.restoreSessionOnLaunch)
                    Toggle("关闭主窗口时隐藏到菜单栏常驻（不断开浏览器）", isOn: $draft.closeWindowHidesToMenuBar)
                    Toggle("退出软件时保持外部 Chrome/Edge 在后台运行，下次自动重连", isOn: $draft.keepChromiumRunningOnQuit)
                    Text("退出前会自动保存所有实例的标签页、浏览历史与会话登录态；勾选保持挂起可在下次启动时按需唤醒以节省内存。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("本地下载") {
                    HStack {
                        TextField("下载保存目录", text: $draft.downloadDirectory)
                        Button("选择…") { chooseDownloadDirectory() }
                        Button("打开") {
                            let expanded = (draft.downloadDirectory as NSString).expandingTildeInPath
                            NSWorkspace.shared.open(URL(fileURLWithPath: expanded, isDirectory: true))
                        }
                    }
                    Toggle("按实例名称自动创建子文件夹", isOn: $draft.organizeDownloadsByInstance)
                    Text("内置浏览器与本地 Chromium 触发的文件下载将自动直接保存至该目录；Docker 节点文件也可一键拉取到本地。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
        }
        .onAppear { draft = viewModel.settings }
        .onChange(of: viewModel.settings.skin) { _, newValue in draft.skin = newValue }
        .onChange(of: viewModel.settings.appearanceMode) { _, newValue in draft.appearanceMode = newValue }
        .onChange(of: viewModel.settings.customSkinHex) { _, newValue in draft.customSkinHex = newValue }
        .onChange(of: viewModel.settings.tabBarDisplayMode) { _, newValue in draft.tabBarDisplayMode = newValue }
    }
    private func chooseDataRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { draft.dataRootDirectory = url.path }
    }
    private func chooseDownloadDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { draft.downloadDirectory = url.path }
    }
}
