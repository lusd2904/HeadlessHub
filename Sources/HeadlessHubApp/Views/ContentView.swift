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
    @ViewState private var trafficLightInset: CGFloat = 76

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
            slimTitlebar(displayState: currentDisplayState, theme: resolvedTheme)

            if resolvedTheme.isColorful {
                resolvedTheme.accentGradient
                    .opacity(resolvedTheme.isDark ? 0.55 : 0.45)
                    .frame(height: 1)
            } else {
                Divider()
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
        .ignoresSafeArea(.container, edges: .top)
        .background(
            WindowMinSizeConfigurator(
                minSize: CGSize(
                    width: SidebarLayoutMetrics.minWindowWidth,
                    height: SidebarLayoutMetrics.minWindowHeight
                ),
                onWindowResolved: { window in
                    if hostWindow !== window {
                        hostWindow = window
                    }
                },
                onTitlebarInsetChanged: { inset in
                    if abs(trafficLightInset - inset) > 0.5 {
                        trafficLightInset = inset
                    }
                }
            )
        )
        .navigationTitle(navigationTitleText)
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

    @ViewBuilder
    private func slimTitlebar(displayState: SidebarLayoutMetrics.DisplayState, theme: ResolvedAppTheme) -> some View {
        HStack(spacing: 8) {
            Spacer()
                .frame(width: trafficLightInset)

            titlebarNavigationControls(theme: theme)

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                titlebarIconButton(
                    isActive: viewModel.showsDownloadsPopover || viewModel.activeDownloadCount > 0,
                    accentColor: theme.accentColor,
                    helpText: "本地下载列表 (⌥⌘L)"
                ) {
                    viewModel.showsDownloadsPopover.toggle()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: viewModel.activeDownloadCount > 0 ? "arrow.down.circle.fill" : "arrow.down.circle")
                            .font(.system(size: 13.5))
                            .foregroundStyle(viewModel.activeDownloadCount > 0 ? theme.accentColor : Color.primary)
                        if viewModel.activeDownloadCount > 0 {
                            Text("\(viewModel.activeDownloadCount)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(theme.accentColor)
                        }
                    }
                }
                .popover(isPresented: $viewModel.showsDownloadsPopover, arrowEdge: .bottom) {
                    DownloadsPopoverView(viewModel: viewModel)
                        .tint(theme.accentColor)
                        .preferredColorScheme(theme.preferredColorScheme)
                }

                titlebarIconButton(
                    isActive: viewModel.showsSettingsPopover,
                    accentColor: theme.accentColor,
                    helpText: "设置、快捷操作与多彩皮肤 (⌘,)"
                ) {
                    viewModel.toggleSettingsPopover()
                } label: {
                    Image(systemName: viewModel.showsSettingsPopover ? "gearshape.fill" : "gearshape")
                        .font(.system(size: 13.5))
                        .foregroundStyle(viewModel.showsSettingsPopover ? theme.accentColor : Color.primary)
                }
                .popover(isPresented: $viewModel.showsSettingsPopover, arrowEdge: .bottom) {
                    QuickSettingsPopoverView(
                        viewModel: viewModel,
                        isShowingRail: displayState.isShowingRail,
                        onToggleSidebar: {
                            toggleSidebar(displayState: displayState, containerWidth: containerWidth)
                        }
                    )
                    .tint(theme.accentColor)
                    .preferredColorScheme(theme.preferredColorScheme)
                }
            }
            .padding(.trailing, 10)
        }
        .frame(height: CGFloat(SidebarLayoutMetrics.titlebarHeight))
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                TitlebarThemedBackground(theme: theme)
                WindowTitlebarDragArea()
            }
        }
    }

    @ViewBuilder
    private func titlebarNavigationControls(theme: ResolvedAppTheme) -> some View {
        if viewModel.selection != .docker,
           let selectedID = viewModel.selectedID,
           let profile = viewModel.profile(selectedID),
           viewModel.runtime(selectedID).status == .running {
            let isEmbedded = viewModel.isEmbedded(profile)
            let embeddedState = viewModel.embeddedTabState(selectedID)
            let canGoBack = isEmbedded ? embeddedState.canGoBack : true
            let canGoForward = isEmbedded ? embeddedState.canGoForward : true
            let activeURL = viewModel.activeTarget(selectedID)?.url
            let isAwayFromHome = TabNavigationHelper.isAwayFromHome(
                currentURL: activeURL,
                initialURL: profile.initialURL
            )
            let homeLabel = TabNavigationHelper.homeDisplayLabel(for: profile.initialURL)

            HStack(spacing: 2) {
                TitlebarNavButton(
                    systemImage: "chevron.left",
                    isDisabled: !canGoBack,
                    helpText: "后退 (⌘[)"
                ) {
                    Task { await viewModel.goBack(selectedID) }
                }

                TitlebarNavButton(
                    systemImage: "chevron.right",
                    isDisabled: !canGoForward,
                    helpText: "前进 (⌘])"
                ) {
                    Task { await viewModel.goForward(selectedID) }
                }

                if isAwayFromHome {
                    Button {
                        Task { await viewModel.goHome(selectedID) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "house.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                            if containerWidth >= 460 {
                                Text("回到 \(homeLabel)")
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(maxWidth: 136)
                            }
                        }
                        .foregroundStyle(theme.accentColor)
                        .padding(.horizontal, containerWidth >= 460 ? 8 : 6)
                        .frame(height: 22)
                        .background(
                            Capsule()
                                .fill(theme.accentColor.opacity(0.14))
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(theme.accentColor.opacity(0.28), lineWidth: 1)
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("回到初始页 \(homeLabel) (⇧⌘H)")
                    .padding(.leading, 4)
                }
            }
        }
    }

    private func titlebarIconButton<Label: View>(
        isActive: Bool,
        accentColor: Color,
        helpText: String,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Label
    ) -> some View {
        Button(action: action) {
            label()
                .frame(minWidth: 26, minHeight: 24)
                .padding(.horizontal, isActive ? 4 : 2)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isActive ? accentColor.opacity(0.14) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(helpText)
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

@MainActor
private struct TitlebarNavButton: View {
    let systemImage: String
    let isDisabled: Bool
    let helpText: String
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(isDisabled ? Color.secondary.opacity(0.38) : Color.primary)
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(hovering && !isDisabled ? Color.primary.opacity(0.08) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(helpText)
        .onHover { hovering = $0 }
    }
}
