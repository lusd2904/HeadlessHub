import SwiftUI
import AppKit
import HeadlessHubCore

@MainActor
struct OverviewGridView: View {
    @Bindable var viewModel: AppViewModel
    @Environment(\.colorScheme) private var colorScheme

    private var theme: ResolvedAppTheme {
        ResolvedAppTheme(settings: viewModel.settings, systemColorScheme: colorScheme)
    }

    var body: some View {
        let resolvedTheme = theme
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 125), spacing: 12)], spacing: 12) {
                    stat("总实例数", value: "\(viewModel.profiles.count)", icon: "square.stack.3d.up", color: .blue)
                    stat("运行中", value: "\(viewModel.runningCount)", icon: "play.circle", color: .green)
                    stat("已挂起", value: "\(viewModel.suspendedCount)", icon: "pause.circle", color: .indigo)
                    stat("总内存占用", value: String(format: "%.0f MB", viewModel.totalMemoryMB), icon: "memorychip", color: .purple)
                    stat("已探测引擎", value: "\(viewModel.engines.count)", icon: "shippingbox", color: .orange)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 12) {
                        overviewHeaderTitle
                        Spacer(minLength: 12)
                        overviewHeaderControls
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        overviewHeaderTitle
                        ScrollView(.horizontal, showsIndicators: false) {
                            overviewHeaderControls
                        }
                    }
                }
                if viewModel.profiles.isEmpty {
                    ContentUnavailableView {
                        Label("创建你的第一个浏览器实例", systemImage: "macwindow.badge.plus")
                    } description: {
                        Text("全部内置于本客户端，零外部窗口弹窗；每个实例独立 Cookie、登录态与代理，支持同屏多开。")
                    } actions: {
                        HStack {
                            Button("新建实例") { viewModel.newProfile() }.buttonStyle(.borderedProminent)
                            Button("一键批量 3 开体验") {
                                Task {
                                    _ = await viewModel.createBatch(
                                        template: BrowserProfile(
                                            name: "账号",
                                            enginePath: viewModel.settings.defaultEnginePath,
                                            initialURL: "https://hark.com",
                                            headless: viewModel.settings.defaultHeadlessMode,
                                            disableGPU: !viewModel.settings.enableGPUAcceleration
                                        ),
                                        count: 3,
                                        startIndex: 1,
                                        startImmediately: true
                                    )
                                }
                            }
                        }
                    }.frame(minHeight: 330)
                } else if viewModel.filteredProfiles.isEmpty {
                    ContentUnavailableView.search(text: viewModel.searchText)
                } else if viewModel.overviewLiveGrid {
                    let liveProfiles = viewModel.filteredProfiles.filter {
                        viewModel.runtime($0.id).status == .running && viewModel.embeddedBrowserManager.hasSession(for: $0.id)
                    }
                    if liveProfiles.isEmpty {
                        ContentUnavailableView {
                            Label("暂无运行中的内置浏览器", systemImage: "rectangle.split.2x2")
                        } description: {
                            Text("启动多个内置隔离实例后，可在此直接同屏并排浏览与交互。")
                        } actions: {
                            Button("全部启动") { Task { await viewModel.startAll() } }.buttonStyle(.borderedProminent)
                        }.frame(minHeight: 330)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 14)], spacing: 14) {
                            ForEach(liveProfiles) { profile in
                                OverviewLiveCard(viewModel: viewModel, profile: profile, cardBorder: resolvedTheme.cardBorder)
                            }
                        }
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 16)], spacing: 16) {
                        ForEach(viewModel.filteredProfiles) { profile in
                            OverviewInstanceCard(viewModel: viewModel, profile: profile, cardBorder: resolvedTheme.cardBorder)
                        }
                    }
                }
            }.padding(24)
        }.background(ThemedWorkspaceBackground(theme: resolvedTheme))
    }

    private var overviewHeaderTitle: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("浏览器工作空间").font(.title2.bold())
            Text("全部内置于本客户端，零外部窗口弹窗；每个实例独立 Cookie、登录态与代理，支持同屏多开。")
                .foregroundStyle(.secondary)
        }
    }

    private var overviewHeaderControls: some View {
        HStack(spacing: 10) {
            Picker("显示方式", selection: $viewModel.overviewLiveGrid) {
                Text("总览卡片").tag(false)
                Text("同屏多开").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 180)
            if !viewModel.overviewLiveGrid {
                Toggle("自动刷新", isOn: $viewModel.overviewAutoRefresh)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Button { Task { await viewModel.refreshAllScreenshots() } } label: {
                    Label("刷新全部画面", systemImage: "arrow.clockwise")
                }
                .disabled(viewModel.runningCount == 0)
            }
        }
    }

    private func stat(_ title: String, value: String, icon: String, color: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.title2).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.title2.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            }
            Spacer(minLength: 0)
        }.padding(16).frame(maxWidth: .infinity).background(.background, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(theme.cardBorder))
    }
}

@MainActor
private struct OverviewLiveCard: View {
    let viewModel: AppViewModel
    let profile: BrowserProfile
    let cardBorder: Color

    var body: some View {
        let state = viewModel.embeddedTabState(profile.id)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(profile.name).font(.headline).lineLimit(1)
                Spacer()
                Button { Task { await viewModel.goBack(profile.id) } } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.borderless).disabled(!state.canGoBack).help("后退")
                Button { Task { await viewModel.reload(profile.id) } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("刷新")
                Button { viewModel.selection = .instance(profile.id) } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(.borderless).help("放大进入专属工作台")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            if let webView = viewModel.embeddedBrowserManager.activeWebView(for: profile.id) {
                EmbeddedWebViewContainer(webView: webView)
                    .frame(minHeight: 460)
            }
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(cardBorder))
    }
}

@MainActor
private struct OverviewInstanceCard: View {
    let viewModel: AppViewModel
    let profile: BrowserProfile
    let cardBorder: Color
    var body: some View {
        let runtime = viewModel.runtime(profile.id)
        let isEmbedded = viewModel.isEmbedded(profile)
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if let image = viewModel.screenshots[profile.id], runtime.status == .running {
                    Image(nsImage: image).resizable().scaledToFit()
                } else if let image = viewModel.screenshots[profile.id], runtime.status == .suspended {
                    Image(nsImage: image).resizable().scaledToFit().opacity(0.45)
                    VStack(spacing: 6) {
                        Image(systemName: "pause.circle.fill").font(.title2)
                        Text("已挂起 · 点击唤醒").font(.caption.weight(.medium))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .onTapGesture {
                        Task { await viewModel.start(profile) }
                    }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: runtime.status == .running ? "photo" : (runtime.status == .suspended ? "pause.circle" : "macwindow"))
                            .font(.system(size: 30, weight: .light))
                        Text(runtime.status == .running ? "等待页面画面" : runtime.status.displayName).font(.caption)
                    }.foregroundStyle(.secondary)
                }
            }
            .frame(height: 168)
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture {
                if runtime.status != .suspended {
                    viewModel.selection = .instance(profile.id)
                }
            }
            VStack(alignment: .leading, spacing: 11) {
                HStack { Text(profile.name).font(.headline).lineLimit(1); Spacer(); StatusBadge(status: runtime.status) }
                Text(viewModel.activeTarget(profile.id)?.url ?? profile.initialURL).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                HStack {
                    Text(viewModel.engine(for: profile)?.kind.shortLabel ?? "未配置引擎").font(.caption).padding(.horizontal, 7).padding(.vertical, 3).background(.quaternary, in: Capsule())
                    if isEmbedded {
                        Text("内置隔离")
                            .font(.caption2)
                            .foregroundStyle(.blue)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.blue.opacity(0.12), in: Capsule())
                    } else {
                        Text(profile.headless ? "无头" : "窗口")
                            .font(.caption2)
                            .foregroundStyle(profile.headless ? Color.secondary : Color.blue)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background((profile.headless ? Color.secondary : Color.blue).opacity(0.12), in: Capsule())
                        if !profile.disableGPU {
                            Label("Metal", systemImage: "bolt.fill")
                                .font(.caption2)
                                .foregroundStyle(.green)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Color.green.opacity(0.12), in: Capsule())
                        }
                        if let port = runtime.debugPort { Text(":\(String(port))").font(.caption.monospaced()) }
                    }
                    Spacer()
                    if !isEmbedded {
                        Text(String(format: "%.0f MB · %.1f%%", runtime.metrics?.memoryMB ?? 0, runtime.metrics?.cpuPercent ?? 0)).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
                Divider()
                HStack {
                    StartStopButton(viewModel: viewModel, profile: profile)
                    Spacer()
                    if !isEmbedded && runtime.status == .running && !profile.headless {
                        Button { viewModel.focusBrowserWindow(profile.id) } label: {
                            Label("窗口", systemImage: "macwindow")
                        }
                        .help("前置显示此实例的桌面浏览器窗口")
                    }
                    Button("进入工作台") { viewModel.selection = .instance(profile.id) }.buttonStyle(.borderedProminent)
                }
            }.padding(14)
        }.background(.background, in: RoundedRectangle(cornerRadius: 12))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(cardBorder))
            .contextMenu { InstanceContextMenu(viewModel: viewModel, profile: profile) }
    }
}
