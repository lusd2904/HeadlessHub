import AppKit
import SwiftUI
import HeadlessHubCore

@MainActor
struct ContentView: View {
    @Bindable var viewModel: AppViewModel
    let appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var dragStartWidth: Double?
    @ViewState private var isDraggingDivider = false
    @ViewState private var dividerHovered = false
    @ViewState private var containerWidth: Double = 0
    @ViewState private var hostWindow: NSWindow?

    private var theme: ResolvedAppTheme {
        ResolvedAppTheme(settings: viewModel.settings, systemColorScheme: colorScheme)
    }

    var body: some View {
        let resolvedTheme = theme
        let currentDisplayState = SidebarLayoutMetrics.resolveDisplayState(
            preferredWidth: viewModel.sidebarWidth,
            isCollapsed: viewModel.isSidebarCollapsed,
            containerWidth: containerWidth
        )

        VStack(spacing: 0) {
            if resolvedTheme.isColorful {
                resolvedTheme.accentGradient
                    .frame(height: 2)
            }

            GeometryReader { proxy in
            let width = Double(proxy.size.width)
            let displayState = SidebarLayoutMetrics.resolveDisplayState(
                preferredWidth: viewModel.sidebarWidth,
                isCollapsed: viewModel.isSidebarCollapsed,
                containerWidth: width
            )

            HStack(spacing: 0) {
                if displayState.isShowingRail {
                    SidebarIconRailView(viewModel: viewModel) {
                        expandSidebar(containerWidth: width)
                    }
                    .frame(width: CGFloat(displayState.width))
                    .frame(maxHeight: .infinity)
                } else {
                    SidebarView(
                        viewModel: viewModel,
                        width: CGFloat(displayState.width),
                        onCollapse: { viewModel.setSidebarCollapsed(true) }
                    )
                    .frame(width: CGFloat(displayState.width))
                    .frame(maxHeight: .infinity)
                }

                SidebarResizeDivider(
                    isHovered: dividerHovered,
                    isDragging: isDraggingDivider,
                    accentColor: resolvedTheme.accentColor,
                    onHoverChange: { hovering in
                        dividerHovered = hovering
                        if hovering || isDraggingDivider {
                            NSCursor.resizeLeftRight.set()
                        } else {
                            NSCursor.arrow.set()
                        }
                    },
                    onDragChanged: { value in
                        let startWidth = dragStartWidth ?? displayState.width
                        if dragStartWidth == nil {
                            dragStartWidth = startWidth
                        }
                        if !isDraggingDivider {
                            isDraggingDivider = true
                        }
                        NSCursor.resizeLeftRight.set()
                        let result = SidebarLayoutMetrics.dragUpdate(
                            startWidth: startWidth,
                            deltaX: Double(value.translation.width),
                            containerWidth: width
                        )
                        viewModel.setSidebarCollapsed(result.isCollapsed)
                        if !result.isCollapsed {
                            viewModel.setSidebarWidth(result.width)
                        }
                    },
                    onDragEnded: {
                        dragStartWidth = nil
                        isDraggingDivider = false
                        if !dividerHovered {
                            NSCursor.arrow.set()
                        }
                    },
                    onDoubleTap: {
                        toggleSidebar(displayState: displayState, containerWidth: width)
                    }
                )

                detailContent
                    .frame(minWidth: 200, maxWidth: .infinity, maxHeight: .infinity)
                    .overlay {
                        if isDraggingDivider {
                            Color.clear
                                .contentShape(Rectangle())
                        }
                    }
            }
            .onChange(of: proxy.size.width, initial: true) { _, newWidth in
                containerWidth = Double(newWidth)
            }
        }
        }
        .background(
            WindowMinSizeConfigurator(
                minSize: CGSize(
                    width: SidebarLayoutMetrics.minWindowWidth,
                    height: SidebarLayoutMetrics.minWindowHeight
                )
            ) { window in
                if hostWindow !== window {
                    hostWindow = window
                }
            }
        )
        .navigationTitle(navigationTitleText)
        .navigationSubtitle(navigationSubtitleText)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    toggleSidebar(displayState: currentDisplayState, containerWidth: containerWidth)
                } label: {
                    Label(
                        currentDisplayState.isShowingRail ? "展开侧边栏" : "收起侧边栏",
                        systemImage: "sidebar.left"
                    )
                }
                .help(currentDisplayState.isShowingRail ? "展开侧边栏 (⌥⌘S)" : "收起侧边栏为图标栏 (⌥⌘S)")
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    viewModel.showsThemePopover.toggle()
                } label: {
                    Image(systemName: "paintpalette.fill")
                        .foregroundStyle(resolvedTheme.isColorful ? resolvedTheme.accentColor : Color.primary)
                }
                .help("切换多彩皮肤 (⇧⌘T)")
                .popover(isPresented: $viewModel.showsThemePopover) {
                    ThemePickerPopoverView(viewModel: viewModel)
                        .tint(resolvedTheme.accentColor)
                        .preferredColorScheme(resolvedTheme.preferredColorScheme)
                }
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    viewModel.showsDownloadsPopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: viewModel.activeDownloadCount > 0 ? "arrow.down.circle.fill" : "arrow.down.circle")
                            .foregroundStyle(viewModel.activeDownloadCount > 0 ? resolvedTheme.accentColor : Color.primary)
                        if viewModel.activeDownloadCount > 0 {
                            Text("\(viewModel.activeDownloadCount)")
                                .font(.caption2.monospacedDigit())
                        }
                    }
                }
                .help("查看本地下载列表 (⌥⌘L)")
                .popover(isPresented: $viewModel.showsDownloadsPopover) {
                    DownloadsPopoverView(viewModel: viewModel)
                        .tint(resolvedTheme.accentColor)
                        .preferredColorScheme(resolvedTheme.preferredColorScheme)
                }
            }

            if viewModel.selection != .docker {
                if let selectedID = viewModel.selectedID, viewModel.runtime(selectedID).status == .running {
                    ToolbarItem(placement: .primaryAction) {
                        Button { Task { await viewModel.reload(selectedID) } } label: {
                            Label("刷新当前网页", systemImage: "arrow.clockwise")
                        }
                        .help("刷新当前页面 (⌘R)")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button { Task { await viewModel.suspend(selectedID) } } label: {
                            Label("挂起当前实例", systemImage: "pause.circle")
                        }
                        .disabled(viewModel.busyIDs.contains(selectedID))
                        .help("挂起当前实例并释放内存")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button { viewModel.showsInspectorPanels.toggle() } label: {
                            Label(
                                viewModel.showsInspectorPanels ? "隐藏调试栏" : "显示调试栏",
                                systemImage: "slider.horizontal.3"
                            )
                        }
                        .help(viewModel.showsInspectorPanels ? "隐藏信息与调试栏 (⌥⌘I)" : "显示信息、地址栏与调试工具 (⌥⌘I)")
                    }
                }

                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await viewModel.startAll() } } label: {
                        Label("全部启动", systemImage: "play.circle")
                    }
                    .help("启动或唤醒全部实例")
                    .disabled(viewModel.profiles.isEmpty)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await viewModel.suspendAll() } } label: {
                        Label("全部挂起", systemImage: "pause.circle")
                    }
                    .help("保存网页状态与登录态并释放内存")
                    .disabled(viewModel.runningCount == 0)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await viewModel.stopAll() } } label: {
                        Label("全部停止", systemImage: "stop.circle")
                    }
                    .disabled(!viewModel.runtimes.values.contains { $0.status.canStop })
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { viewModel.newProfile() } label: {
                        Label("新建实例", systemImage: "plus")
                    }
                    .help("新建浏览器实例 (⌘N)")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { viewModel.showsBatchCreate = true } label: {
                        Label("批量多开", systemImage: "square.grid.2x2")
                    }
                    .help("批量创建实例 (⇧⌘N)")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await viewModel.detectEngines() } } label: {
                        Label("刷新引擎", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(viewModel.isDetectingEngines)
                    .help("重新扫描本地可用浏览器引擎")
                }
            }
        }
        .onChange(of: viewModel.isSidebarCollapsed) { _, collapsed in
            if !collapsed {
                expandWindowIfNeeded(for: containerWidth)
            }
        }
        .onAppear {
            appDelegate.openMainWindowAction = { openWindow(id: "main") }
        }
        .task { await viewModel.initialize() }
        .sheet(item: $viewModel.editorProfile) { profile in
            ProfileEditorSheet(viewModel: viewModel, profile: profile)
                .tint(resolvedTheme.accentColor)
                .preferredColorScheme(resolvedTheme.preferredColorScheme)
        }
        .sheet(isPresented: $viewModel.showsBatchCreate) {
            BatchCreateSheet(viewModel: viewModel)
                .tint(resolvedTheme.accentColor)
                .preferredColorScheme(resolvedTheme.preferredColorScheme)
        }
        .confirmationDialog("删除“\(viewModel.pendingDeletion?.name ?? "")”？", isPresented: Binding(get: { viewModel.pendingDeletion != nil }, set: { if !$0 { viewModel.pendingDeletion = nil } }), titleVisibility: .visible, presenting: viewModel.pendingDeletion) { profile in
            Button("删除配置，保留数据", role: .destructive) { Task { await viewModel.delete(profile, removeData: false) } }
            Button("删除配置并清理数据", role: .destructive) { Task { await viewModel.delete(profile, removeData: true) } }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("运行中的实例会先停止。清理持久化目录将永久移除其中的数据。") }
        .tint(resolvedTheme.accentColor)
        .preferredColorScheme(resolvedTheme.preferredColorScheme)
    }

    @ViewBuilder
    private var detailContent: some View {
        VStack(spacing: 0) {
            if let error = viewModel.errorMessage {
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).font(.callout).textSelection(.enabled)
                    Spacer()
                    Button { viewModel.errorMessage = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }
                .padding(12)
                .background(.orange.opacity(0.1))
                Divider()
            }
            if viewModel.selection == .docker {
                DockerNodeView(viewModel: viewModel)
            } else if let id = viewModel.selectedID, let profile = viewModel.profile(id) {
                InstanceDetailView(viewModel: viewModel, profile: profile).id(id)
            } else {
                OverviewGridView(viewModel: viewModel)
            }
        }
    }

    private var navigationTitleText: String {
        if viewModel.selection == .docker {
            return "Docker 节点"
        }
        return viewModel.selectedID.flatMap { viewModel.profile($0)?.name } ?? "多开总览墙"
    }

    private var navigationSubtitleText: String {
        guard viewModel.selection != .docker,
              let id = viewModel.selectedID,
              let profile = viewModel.profile(id) else {
            return ""
        }
        let statusText = viewModel.runtime(id).status.displayName
        let urlString = viewModel.activeTarget(id)?.url ?? profile.initialURL
        let host = ProfileBadgeFormatter.hostLabel(for: urlString)
        return host.isEmpty ? statusText : "\(statusText) · \(host)"
    }

    private func toggleSidebar(displayState: SidebarLayoutMetrics.DisplayState, containerWidth: Double) {
        if displayState.isShowingRail {
            expandSidebar(containerWidth: containerWidth)
        } else {
            viewModel.setSidebarCollapsed(true)
        }
    }

    private func expandSidebar(containerWidth: Double) {
        viewModel.setSidebarCollapsed(false)
        expandWindowIfNeeded(for: containerWidth)
    }

    private func expandWindowIfNeeded(for currentWidth: Double) {
        let requiredForExpanded = SidebarLayoutMetrics.minExpandedWidth + SidebarLayoutMetrics.minDetailWidth
        guard currentWidth > 0, currentWidth < requiredForExpanded, let window = hostWindow else { return }

        let targetSidebar = max(viewModel.sidebarWidth, SidebarLayoutMetrics.minExpandedWidth)
        let desiredContentWidth = targetSidebar + SidebarLayoutMetrics.minDetailWidth + 16
        let visibleFrame = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        let maxVisibleWidth = Double(visibleFrame?.width ?? 1440)
        let targetWidth = CGFloat(min(desiredContentWidth, maxVisibleWidth))

        var nextFrame = window.frame
        guard targetWidth > nextFrame.width else { return }
        nextFrame.size.width = targetWidth
        if let visibleFrame {
            if nextFrame.maxX > visibleFrame.maxX {
                nextFrame.origin.x = max(visibleFrame.minX, visibleFrame.maxX - targetWidth)
            }
            if nextFrame.minX < visibleFrame.minX {
                nextFrame.origin.x = visibleFrame.minX
            }
        }
        window.setFrame(nextFrame, display: true, animate: true)
    }
}

@MainActor
private struct SidebarResizeDivider: View {
    let isHovered: Bool
    let isDragging: Bool
    let accentColor: Color
    let onHoverChange: (Bool) -> Void
    let onDragChanged: (DragGesture.Value) -> Void
    let onDragEnded: () -> Void
    let onDoubleTap: () -> Void

    var body: some View {
        Rectangle()
            .fill(isDragging || isHovered ? accentColor.opacity(isDragging ? 0.85 : 0.45) : Color(nsColor: .separatorColor))
            .frame(width: isDragging || isHovered ? 2 : 1)
            .frame(maxHeight: .infinity)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .overlay(ResizeCursorOverlay())
                    .onHover(perform: onHoverChange)
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged(onDragChanged)
                            .onEnded { _ in onDragEnded() }
                    )
                    .onTapGesture(count: 2, perform: onDoubleTap)
            }
            .zIndex(10)
            .help("左右拖动调整侧栏宽度（向左拉到底收起为图标栏，双击可切换）")
    }
}
