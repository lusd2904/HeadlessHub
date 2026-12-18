import HeadlessHubCore
import SwiftUI

@MainActor
struct QuickSettingsPopoverView: View {
    @Bindable var viewModel: AppViewModel
    let isShowingRail: Bool
    let onToggleSidebar: () -> Void
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var colorScheme

    private var theme: ResolvedAppTheme {
        ResolvedAppTheme(settings: viewModel.settings, systemColorScheme: colorScheme)
    }

    var body: some View {
        let resolvedTheme = theme
        VStack(alignment: .leading, spacing: 14) {
            Picker("设置标签", selection: $viewModel.settingsPopoverTab) {
                Text("快捷操作").tag(0)
                Text("多彩皮肤").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if viewModel.settingsPopoverTab == 0 {
                quickActionsTab(theme: resolvedTheme)
            } else {
                ThemePickerContentView(viewModel: viewModel)
            }
        }
        .padding(16)
        .frame(width: 348)
    }

    @ViewBuilder
    private func quickActionsTab(theme: ResolvedAppTheme) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if viewModel.selection != .docker,
               let selectedID = viewModel.selectedID,
               let profile = viewModel.profile(selectedID) {
                let status = viewModel.runtime(selectedID).status
                let isBusy = viewModel.busyIDs.contains(selectedID)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("当前实例")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(profile.name)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        StatusBadge(status: status)
                    }

                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3),
                        spacing: 8
                    ) {
                        if status == .running {
                            QuickActionTileButton(
                                title: "刷新网页",
                                subtitle: "⌘R",
                                systemImage: "arrow.clockwise",
                                accentColor: theme.accentColor
                            ) {
                                viewModel.showsSettingsPopover = false
                                Task { await viewModel.reload(selectedID) }
                            }

                            QuickActionTileButton(
                                title: "新建标签",
                                subtitle: "⌘T",
                                systemImage: "plus.square.on.square",
                                accentColor: theme.accentColor
                            ) {
                                viewModel.showsSettingsPopover = false
                                Task { await viewModel.newTarget(selectedID) }
                            }

                            QuickActionTileButton(
                                title: "回到主页",
                                subtitle: "⇧⌘H",
                                systemImage: "house.fill",
                                accentColor: theme.accentColor
                            ) {
                                viewModel.showsSettingsPopover = false
                                Task { await viewModel.goHome(selectedID) }
                            }

                            QuickActionTileButton(
                                title: viewModel.showsInspectorPanels ? "隐藏调试栏" : "地址与调试",
                                subtitle: "⌥⌘I",
                                systemImage: "slider.horizontal.3",
                                accentColor: theme.accentColor,
                                isHighlighted: viewModel.showsInspectorPanels
                            ) {
                                viewModel.showsInspectorPanels.toggle()
                                viewModel.showsSettingsPopover = false
                            }

                            QuickActionTileButton(
                                title: "标签栏",
                                subtitle: viewModel.settings.tabBarDisplayMode.shortLabel,
                                systemImage: "rectangle.topthird.inset.filled",
                                accentColor: theme.accentColor,
                                isHighlighted: viewModel.settings.tabBarDisplayMode == .always
                            ) {
                                let nextMode: AppTabBarDisplayMode = viewModel.settings.tabBarDisplayMode == .always
                                    ? .autoWhenMultiple
                                    : .always
                                viewModel.applyTabBarDisplayMode(nextMode)
                            }

                            QuickActionTileButton(
                                title: "挂起实例",
                                subtitle: "释放内存",
                                systemImage: "pause.circle",
                                accentColor: theme.accentColor,
                                isDisabled: isBusy
                            ) {
                                viewModel.showsSettingsPopover = false
                                Task { await viewModel.suspend(selectedID) }
                            }
                        } else {
                            QuickActionTileButton(
                                title: "刷新网页",
                                subtitle: "⌘R",
                                systemImage: "arrow.clockwise",
                                accentColor: theme.accentColor,
                                isDisabled: true
                            ) {}

                            QuickActionTileButton(
                                title: viewModel.showsInspectorPanels ? "隐藏调试栏" : "地址与调试",
                                subtitle: "⌥⌘I",
                                systemImage: "slider.horizontal.3",
                                accentColor: theme.accentColor,
                                isHighlighted: viewModel.showsInspectorPanels
                            ) {
                                viewModel.showsInspectorPanels.toggle()
                                viewModel.showsSettingsPopover = false
                            }

                            QuickActionTileButton(
                                title: status == .suspended ? "唤醒实例" : "启动实例",
                                subtitle: nil,
                                systemImage: status == .suspended ? "bolt.circle.fill" : "play.fill",
                                accentColor: theme.accentColor,
                                isDisabled: !status.canStart || isBusy
                            ) {
                                viewModel.showsSettingsPopover = false
                                Task { await viewModel.start(profile) }
                            }
                        }
                    }
                }

                Divider()
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("多开与工作空间")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3),
                    spacing: 8
                ) {
                    QuickActionTileButton(
                        title: "新建实例",
                        subtitle: "⌘N",
                        systemImage: "plus",
                        accentColor: theme.accentColor
                    ) {
                        viewModel.showsSettingsPopover = false
                        viewModel.newProfile()
                    }

                    QuickActionTileButton(
                        title: "批量多开",
                        subtitle: "⇧⌘N",
                        systemImage: "square.grid.2x2",
                        accentColor: theme.accentColor
                    ) {
                        viewModel.showsSettingsPopover = false
                        viewModel.showsBatchCreate = true
                    }

                    QuickActionTileButton(
                        title: isShowingRail ? "展开侧栏" : "收起侧栏",
                        subtitle: "⌥⌘S",
                        systemImage: "sidebar.left",
                        accentColor: theme.accentColor
                    ) {
                        onToggleSidebar()
                        viewModel.showsSettingsPopover = false
                    }

                    QuickActionTileButton(
                        title: "全部启动",
                        subtitle: nil,
                        systemImage: "play.circle",
                        accentColor: theme.accentColor,
                        isDisabled: viewModel.profiles.isEmpty
                    ) {
                        viewModel.showsSettingsPopover = false
                        Task { await viewModel.startAll() }
                    }

                    QuickActionTileButton(
                        title: "全部挂起",
                        subtitle: nil,
                        systemImage: "pause.circle",
                        accentColor: theme.accentColor,
                        isDisabled: viewModel.runningCount == 0
                    ) {
                        viewModel.showsSettingsPopover = false
                        Task { await viewModel.suspendAll() }
                    }

                    QuickActionTileButton(
                        title: "全部停止",
                        subtitle: nil,
                        systemImage: "stop.circle",
                        accentColor: theme.accentColor,
                        isDisabled: !viewModel.runtimes.values.contains { $0.status.canStop }
                    ) {
                        viewModel.showsSettingsPopover = false
                        Task { await viewModel.stopAll() }
                    }
                }

                Button {
                    Task { await viewModel.detectEngines() }
                } label: {
                    HStack(spacing: 8) {
                        if viewModel.isDetectingEngines {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .foregroundStyle(theme.accentColor)
                        }
                        Text(viewModel.isDetectingEngines ? "正在扫描本机浏览器引擎…" : "刷新浏览器引擎")
                            .font(.callout)
                        Spacer()
                        Text("\(viewModel.engines.count) 个可用")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isDetectingEngines)
            }

            Divider()

            HStack {
                Button {
                    viewModel.settingsPopoverTab = 1
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(theme.accentColor)
                            .frame(width: 10, height: 10)
                        Text(viewModel.settings.skin.displayName)
                            .font(.caption.weight(.medium))
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(theme.accentColor.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("切换到多彩皮肤设置")

                Spacer()

                Button {
                    viewModel.showsSettingsPopover = false
                    openSettings()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "gearshape")
                        Text("偏好设置…")
                        Text("⌘,")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
    }
}

@MainActor
private struct QuickActionTileButton: View {
    let title: String
    let subtitle: String?
    let systemImage: String
    let accentColor: Color
    var isHighlighted: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isDisabled ? Color.secondary.opacity(0.5) : (isHighlighted ? accentColor : Color.primary))
                Text(title)
                    .font(.system(size: 11, weight: isHighlighted ? .semibold : .medium))
                    .foregroundStyle(isDisabled ? Color.secondary.opacity(0.6) : (isHighlighted ? accentColor : Color.primary))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 54)
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isHighlighted
                            ? accentColor.opacity(0.15)
                            : (hovering && !isDisabled ? Color.primary.opacity(0.07) : Color.primary.opacity(0.04))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isHighlighted ? accentColor.opacity(0.45) : Color.primary.opacity(0.06), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering = $0 }
    }
}
