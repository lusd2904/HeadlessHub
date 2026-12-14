import SwiftUI
import HeadlessHubCore

@MainActor
struct InstanceDetailView: View {
    let viewModel: AppViewModel
    let profile: BrowserProfile
    @ViewState private var address = ""
    @ViewState private var selectedPanel = 0
    @FocusState private var addressFocused: Bool
    var body: some View {
        let isEmbedded = viewModel.isEmbedded(profile)
        return VStack(spacing: 0) {
            if viewModel.showsInspectorPanels {
                instanceHeader
                Divider()
            } else if let error = viewModel.runtime(profile.id).lastError {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.top, 6)
            }
            targetBar
            addressBar
            if isEmbedded {
                let state = viewModel.embeddedTabState(profile.id)
                if state.isLoading {
                    ProgressView(value: min(1.0, max(0.05, state.progress)))
                        .progressViewStyle(.linear)
                        .frame(height: 2)
                }
            }
            if viewModel.showsInspectorPanels {
                TabView(selection: $selectedPanel) {
                    Group {
                        if isEmbedded {
                            EmbeddedBrowserView(viewModel: viewModel, profile: profile)
                        } else {
                            PreviewCanvasView(viewModel: viewModel, profile: profile, showsControls: true)
                        }
                    }
                    .tabItem { Label("实时画面", systemImage: "display") }.tag(0)
                    ConsolePanelView(viewModel: viewModel, profileID: profile.id)
                        .tabItem { Label("JS 控制台", systemImage: "terminal") }.tag(1)
                    LogsInfoPanelView(viewModel: viewModel, profile: profile)
                        .tabItem { Label("日志与调试信息", systemImage: "doc.text.magnifyingglass") }.tag(2)
                }.padding(12)
            } else {
                Divider()
                if isEmbedded {
                    EmbeddedBrowserView(viewModel: viewModel, profile: profile)
                } else {
                    PreviewCanvasView(viewModel: viewModel, profile: profile, showsControls: false)
                }
            }
        }
        .onAppear { address = viewModel.activeTarget(profile.id)?.url ?? profile.initialURL }
        .onChange(of: viewModel.activeTarget(profile.id)?.url) { _, value in if !addressFocused { address = value ?? profile.initialURL } }
        .task { if viewModel.runtime(profile.id).status == .running && !isEmbedded { await viewModel.capture(profile.id) } }
    }
    private var instanceHeader: some View {
        let runtime = viewModel.runtime(profile.id)
        let engine = viewModel.engine(for: profile)
        let isEmbedded = viewModel.isEmbedded(profile)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                StatusBadge(status: runtime.status)
                Text(engine?.name ?? "未配置引擎").font(.headline)
                Text(engine?.version ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if isEmbedded {
                    Label("内置隔离内核", systemImage: "checkmark.shield.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.green.opacity(0.12), in: Capsule())
                } else {
                    Button {
                        Task { await viewModel.toggleGPUAcceleration(profile.id) }
                    } label: {
                        Label(profile.disableGPU ? "软件渲染" : "Metal GPU", systemImage: profile.disableGPU ? "cpu" : "bolt.fill")
                            .font(.caption)
                            .foregroundStyle(profile.disableGPU ? Color.secondary : Color.green)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(viewModel.busyIDs.contains(profile.id))
                    .help("点击切换 GPU 硬件加速（运行中的实例将自动重启生效）")
                    Button {
                        Task { await viewModel.toggleHeadlessMode(profile.id) }
                    } label: {
                        Label(profile.headless ? "无头模式" : "桌面窗口", systemImage: profile.headless ? "eye.slash" : "macwindow")
                            .font(.caption)
                            .foregroundStyle(profile.headless ? Color.secondary : Color.blue)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(viewModel.busyIDs.contains(profile.id))
                    .help("点击切换桌面窗口与无头模式（运行中的实例将自动重启生效）")
                }
                Spacer()
                StartStopButton(viewModel: viewModel, profile: profile)
                if runtime.status == .running {
                    Button { Task { await viewModel.suspend(profile.id) } } label: { Label("挂起", systemImage: "pause.circle") }
                        .disabled(viewModel.busyIDs.contains(profile.id))
                        .help("保存标签页与会话登录态并释放内存")
                }
                Button { Task { await viewModel.start(profile, restart: true) } } label: { Label("重启", systemImage: "arrow.clockwise") }
                    .disabled(viewModel.busyIDs.contains(profile.id))
                Button { viewModel.editorProfile = profile } label: { Label("编辑", systemImage: "slider.horizontal.3") }
            }
            if isEmbedded {
                HStack(spacing: 14) {
                    Text("存储模式：\(profile.dataDirMode.displayName)")
                    if let proxy = profile.proxyServer, !proxy.isEmpty { Text("代理：\(proxy)") }
                    Spacer()
                    Button("清空站点数据") { Task { await viewModel.clearEmbeddedData(profile.id) } }
                        .disabled(viewModel.busyIDs.contains(profile.id))
                }.font(.caption.monospaced()).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 14) {
                    Text("PID \(runtime.pid.map(String.init) ?? "—")")
                    Text("端口 \(runtime.debugPort.map(String.init) ?? "—")")
                    Text(String(format: "内存 %.0f MB", runtime.metrics?.memoryMB ?? 0))
                    Text(String(format: "CPU %.1f%%", runtime.metrics?.cpuPercent ?? 0))
                    Spacer()
                    Button("复制 Playwright 代码") { viewModel.copy(viewModel.playwrightCode(profile.id)) }.disabled(viewModel.endpoint(profile.id).isEmpty)
                }.font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            if let error = runtime.lastError { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
        }.padding(16)
    }
    private var targetBar: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(viewModel.pageTargets(profile.id)) { target in
                        HStack(spacing: 6) {
                            Button { Task { await viewModel.selectTarget(target, for: profile.id) } } label: {
                                Label(target.title.isEmpty ? "空白标签页" : target.title, systemImage: "globe").lineLimit(1).frame(maxWidth: 170)
                            }.buttonStyle(.plain)
                            Button { Task { await viewModel.closeTarget(target, for: profile.id) } } label: { Image(systemName: "xmark").font(.caption2) }.buttonStyle(.plain).help("关闭标签页")
                        }.padding(9).background(viewModel.activeTarget(profile.id)?.id == target.id ? Color.accentColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                    }
                    if viewModel.pageTargets(profile.id).isEmpty { Text("暂无页面标签").font(.caption).foregroundStyle(.secondary).padding(9) }
                }
            }
            Button { Task { await viewModel.newTarget(profile.id) } } label: { Image(systemName: "plus") }.help("新建标签页")
                .disabled(viewModel.runtime(profile.id).status != .running).padding(.leading, 8)
        }.padding(.horizontal, 12).padding(.vertical, 5)
    }
    private var addressBar: some View {
        let isRunning = viewModel.runtime(profile.id).status == .running
        let isEmbedded = viewModel.isEmbedded(profile)
        let embeddedState = viewModel.embeddedTabState(profile.id)
        return HStack(spacing: 10) {
            Button { Task { await viewModel.goBack(profile.id) } } label: { Image(systemName: "chevron.left") }
                .help("后退")
                .disabled(!isRunning || (isEmbedded && !embeddedState.canGoBack))
            Button { Task { await viewModel.goForward(profile.id) } } label: { Image(systemName: "chevron.right") }
                .help("前进")
                .disabled(!isRunning || (isEmbedded && !embeddedState.canGoForward))
            Group {
                Button { Task { await viewModel.reload(profile.id) } } label: { Image(systemName: "arrow.clockwise") }.help("刷新页面")
                TextField("输入网址并按回车", text: $address).font(.system(.body, design: .monospaced)).textFieldStyle(.roundedBorder).focused($addressFocused)
                    .onSubmit { Task { await viewModel.navigate(profile.id, to: address) } }
                if !isEmbedded {
                    if !profile.headless {
                        Button { viewModel.focusBrowserWindow(profile.id) } label: {
                            Label("显示窗口", systemImage: "macwindow")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("前置显示此实例的桌面浏览器窗口 (⇧⌘O)")
                    }
                    Button { viewModel.copy(viewModel.endpoint(profile.id)) } label: { Image(systemName: "link") }.help("复制 CDP 调试地址")
                }
            }.disabled(!isRunning)
            if isEmbedded {
                Button { Task { await viewModel.clearEmbeddedData(profile.id) } } label: {
                    Image(systemName: "trash.slash")
                }
                .disabled(viewModel.busyIDs.contains(profile.id))
                .help("清空此实例独立 Cookie 与缓存")
            }
            if isRunning {
                Button { Task { await viewModel.suspend(profile.id) } } label: {
                    Image(systemName: "pause.circle")
                }
                .disabled(viewModel.busyIDs.contains(profile.id))
                .help("挂起此实例（保存标签页与会话状态，释放内存）")
            }
            Button { viewModel.showsInspectorPanels.toggle() } label: {
                Image(systemName: "slider.horizontal.3")
                    .foregroundStyle(viewModel.showsInspectorPanels ? Color.accentColor : Color.secondary)
            }.help(viewModel.showsInspectorPanels ? "隐藏实例信息与调试栏 (⌥⌘I)" : "显示实例信息、JS 控制台与画布工具条 (⌥⌘I)")
        }.padding(.horizontal, 14).padding(.vertical, 8)
    }
}
