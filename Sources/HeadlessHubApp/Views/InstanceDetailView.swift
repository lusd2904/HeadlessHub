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
        let isRunning = viewModel.runtime(profile.id).status == .running
        let showsInspector = viewModel.showsInspectorPanels
        let showingLiveBrowser = !showsInspector || selectedPanel == 0
        let tabs = viewModel.pageTargets(profile.id)
        let shouldShowTabBar = TabNavigationHelper.shouldShowTabBar(
            isRunning: isRunning,
            tabCount: tabs.count,
            displayMode: viewModel.settings.tabBarDisplayMode,
            showsInspectorPanels: showsInspector
        )
        return VStack(spacing: 0) {
            if showsInspector {
                instanceHeader
                Divider()
                addressBar
                Divider()
                Picker("面板", selection: $selectedPanel) {
                    Label("实时画面", systemImage: "display").tag(0)
                    Label("JS 控制台", systemImage: "terminal").tag(1)
                    Label("日志与调试信息", systemImage: "doc.text.magnifyingglass").tag(2)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                Divider()
            } else if let error = viewModel.runtime(profile.id).lastError {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 6)
                Divider()
            }

            if shouldShowTabBar {
                InstanceTabBarView(
                    viewModel: viewModel,
                    profile: profile,
                    tabs: tabs,
                    activeTabID: viewModel.activeTarget(profile.id)?.id
                )
                Divider()
            }

            if isEmbedded {
                let state = viewModel.embeddedTabState(profile.id)
                if state.isLoading {
                    ProgressView(value: min(1.0, max(0.05, state.progress)))
                        .progressViewStyle(.linear)
                        .frame(height: 2)
                }
            }

            ZStack {
                if isEmbedded {
                    EmbeddedBrowserView(
                        viewModel: viewModel,
                        profile: profile,
                        isHostHidden: !showingLiveBrowser
                    )
                } else {
                    PreviewCanvasView(
                        viewModel: viewModel,
                        profile: profile,
                        showsControls: showsInspector
                    )
                    .opacity(showingLiveBrowser ? 1 : 0)
                    .allowsHitTesting(showingLiveBrowser)
                }

                if showsInspector {
                    if selectedPanel == 1 {
                        ConsolePanelView(viewModel: viewModel, profileID: profile.id)
                            .background(Color(nsColor: .windowBackgroundColor))
                    } else if selectedPanel == 2 {
                        LogsInfoPanelView(viewModel: viewModel, profile: profile)
                            .background(Color(nsColor: .windowBackgroundColor))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: viewModel.showsInspectorPanels) { _, showing in
            if !showing {
                selectedPanel = 0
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
            ScrollView(.horizontal, showsIndicators: false) {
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
            }
            if isEmbedded {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        Text("存储模式：\(profile.dataDirMode.displayName)")
                        if let proxy = profile.proxyServer, !proxy.isEmpty { Text("代理：\(proxy)") }
                        Button("清空站点数据") { Task { await viewModel.clearEmbeddedData(profile.id) } }
                            .disabled(viewModel.busyIDs.contains(profile.id))
                    }.font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        Text("PID \(runtime.pid.map(String.init) ?? "—")")
                        Text("端口 \(runtime.debugPort.map(String.init) ?? "—")")
                        Text(String(format: "内存 %.0f MB", runtime.metrics?.memoryMB ?? 0))
                        Text(String(format: "CPU %.1f%%", runtime.metrics?.cpuPercent ?? 0))
                        Button("复制 Playwright 代码") { viewModel.copy(viewModel.playwrightCode(profile.id)) }.disabled(viewModel.endpoint(profile.id).isEmpty)
                    }.font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
            if let error = runtime.lastError { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
        }.padding(16)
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
                TextField("输入网址并按回车", text: $address)
                    .font(.system(.body, design: .monospaced))
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 40, maxWidth: .infinity)
                    .focused($addressFocused)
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
                    .foregroundStyle(viewModel.showsInspectorPanels ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            }.help(viewModel.showsInspectorPanels ? "隐藏实例信息与调试栏 (⌥⌘I)" : "显示实例信息、JS 控制台与画布工具条 (⌥⌘I)")
        }.padding(.horizontal, 14).padding(.vertical, 8)
    }
}
