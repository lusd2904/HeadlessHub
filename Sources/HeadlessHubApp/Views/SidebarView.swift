import SwiftUI
import HeadlessHubCore

@MainActor
struct SidebarView: View {
    @Bindable var viewModel: AppViewModel
    var width: CGFloat = CGFloat(SidebarLayoutMetrics.defaultExpandedWidth)
    var onCollapse: (() -> Void)? = nil
    @FocusState private var searchFocused: Bool

    private var isCompact: Bool { width < 205 }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: isCompact ? 7 : 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(isCompact ? .caption : .body)
                        .foregroundStyle(.secondary)
                    TextField(isCompact ? "搜索实例" : "搜索名称、分组或网址", text: $viewModel.searchText)
                        .textFieldStyle(.plain)
                        .font(isCompact ? .callout : .body)
                        .focused($searchFocused)
                    if !viewModel.searchText.isEmpty {
                        Button { viewModel.searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(isCompact ? 6 : 8)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))

                Picker("状态", selection: $viewModel.statusFilter) {
                    ForEach(InstanceFilter.allCases) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(isCompact ? .small : .regular)
            }
            .padding(isCompact ? 8 : 12)

            List(selection: $viewModel.selection) {
                Label("多开总览墙", systemImage: "rectangle.grid.2x2")
                    .font(isCompact ? .subheadline.weight(.semibold) : .headline)
                    .lineLimit(1)
                    .padding(.vertical, 5)
                    .tag(WorkspaceSelection.overview)

                HStack(spacing: 6) {
                    Label("Docker 节点", systemImage: "shippingbox")
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Circle()
                        .fill(viewModel.dockerIsOnline ? Color.green : Color.secondary)
                        .frame(width: 7, height: 7)
                    if !isCompact {
                        Text(viewModel.dockerIsOnline ? "\(viewModel.dockerHealth?.runningCount ?? 0) 运行" : "离线")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .padding(.vertical, 5)
                .tag(WorkspaceSelection.docker)

                Section {
                    ForEach(viewModel.filteredProfiles) { profile in
                        SidebarInstanceRow(
                            viewModel: viewModel,
                            profile: profile,
                            isSelected: viewModel.selection == .instance(profile.id),
                            isCompact: isCompact
                        )
                        .tag(WorkspaceSelection.instance(profile.id))
                        .contextMenu { InstanceContextMenu(viewModel: viewModel, profile: profile) }
                    }
                    .onMove { source, destination in
                        viewModel.moveFilteredProfiles(fromOffsets: source, toOffset: destination)
                    }
                } header: {
                    HStack {
                        Text("浏览器实例")
                        Spacer()
                        if !isCompact && viewModel.profiles.count > 1 {
                            Text("拖拽排序")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)

            Divider()

            HStack(spacing: 6) {
                Circle().fill(.green).frame(width: 6, height: 6)
                Text(statusSummaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                if viewModel.isLoading {
                    ProgressView().controlSize(.small)
                }
                if let onCollapse {
                    Button {
                        onCollapse()
                    } label: {
                        Image(systemName: "arrow.left.to.line")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help("收起侧边栏为图标栏 (⌥⌘S)")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, isCompact ? 8 : 12)
            .padding(.vertical, 10)
        }
        .background(SidebarVisualEffectBackground())
        .onChange(of: viewModel.focusSearchRequest) { _, _ in searchFocused = true }
    }

    private var statusSummaryText: String {
        if isCompact {
            return "\(viewModel.runningCount) / \(viewModel.profiles.count)"
        }
        if viewModel.suspendedCount > 0 {
            return "运行 \(viewModel.runningCount) · 挂起 \(viewModel.suspendedCount) / 共 \(viewModel.profiles.count)"
        }
        return "运行中 \(viewModel.runningCount) / 共 \(viewModel.profiles.count)"
    }
}

@MainActor
private struct SidebarInstanceRow: View {
    let viewModel: AppViewModel
    let profile: BrowserProfile
    let isSelected: Bool
    let isCompact: Bool
    @ViewState private var hovering = false

    var body: some View {
        let runtime = viewModel.runtime(profile.id)
        let isBusy = viewModel.busyIDs.contains(profile.id)

        HStack(spacing: isCompact ? 7 : 9) {
            ProfileAvatarBadge(
                profile: profile,
                status: runtime.status,
                isSelected: isSelected,
                isBusy: isBusy,
                size: isCompact ? 24 : 26
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(profile.name)
                    .font((isCompact ? Font.callout : Font.body).weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)

                HStack(spacing: 4) {
                    Text(viewModel.engine(for: profile)?.kind.shortLabel ?? "未配置")
                    if let port = runtime.debugPort { Text(":\(String(port))").monospaced() }
                    if runtime.status == .suspended {
                        Text("已挂起").foregroundStyle(.indigo)
                    } else if runtime.status == .error {
                        Text("异常").foregroundStyle(.red)
                    }
                    if let metrics = runtime.metrics {
                        Text(String(format: "%.0f MB", metrics.memoryMB)).monospacedDigit()
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 0)

            if hovering || isBusy {
                StartStopButton(viewModel: viewModel, profile: profile)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
            if !isCompact && hovering && viewModel.filteredProfiles.count > 1 {
                Image(systemName: "line.3.horizontal")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .help("按住上下拖动可调整排序")
            }
        }
        .padding(.vertical, isCompact ? 4 : 5)
        .onHover { hovering = $0 }
    }
}

@MainActor
struct SidebarIconRailView: View {
    @Bindable var viewModel: AppViewModel
    let onExpand: () -> Void

    private var hasActiveFilter: Bool {
        !viewModel.searchText.isEmpty || viewModel.statusFilter != .all
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                railToolButton(
                    systemImage: "rectangle.grid.2x2",
                    isSelected: viewModel.selection == .overview,
                    helpText: "多开总览墙"
                ) {
                    viewModel.selection = .overview
                }

                railToolButton(
                    systemImage: "shippingbox",
                    isSelected: viewModel.selection == .docker,
                    badgeColor: viewModel.dockerIsOnline ? .green : .secondary,
                    helpText: viewModel.dockerIsOnline
                        ? "Docker 节点（\(viewModel.dockerHealth?.runningCount ?? 0) 运行）"
                        : "Docker 节点（离线）"
                ) {
                    viewModel.selection = .docker
                }

                if hasActiveFilter {
                    Button {
                        viewModel.searchText = ""
                        viewModel.statusFilter = .all
                    } label: {
                        HStack(spacing: 2) {
                            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                            Text("\(viewModel.filteredProfiles.count)")
                                .monospacedDigit()
                        }
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("当前筛选显示 \(viewModel.filteredProfiles.count)/\(viewModel.profiles.count) 个实例，点击清除筛选")
                }
            }
            .padding(.top, 10)
            .padding(.bottom, 8)

            Divider()
                .padding(.horizontal, 10)

            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 8) {
                    ForEach(viewModel.filteredProfiles) { profile in
                        RailInstanceItem(viewModel: viewModel, profile: profile)
                    }
                }
                .padding(.vertical, 10)
            }

            Divider()
                .padding(.horizontal, 10)

            VStack(spacing: 8) {
                Button {
                    viewModel.newProfile()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 34, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("新建实例 (⌘N)")

                HStack(spacing: 3) {
                    Circle()
                        .fill(viewModel.runningCount > 0 ? Color.green : Color.secondary)
                        .frame(width: 5, height: 5)
                    Text("\(viewModel.runningCount)/\(viewModel.profiles.count)")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .help(summaryTooltip)

                Button {
                    onExpand()
                } label: {
                    Image(systemName: "arrow.right.to.line")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 34, height: 26)
                        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help("展开侧边栏 (⌥⌘S)")
            }
            .padding(.vertical, 10)
        }
        .frame(width: CGFloat(SidebarLayoutMetrics.railWidth))
        .frame(maxHeight: .infinity)
        .background(SidebarVisualEffectBackground())
    }

    private var summaryTooltip: String {
        if viewModel.suspendedCount > 0 {
            return "运行中 \(viewModel.runningCount) · 已挂起 \(viewModel.suspendedCount) · 共 \(viewModel.profiles.count) 个实例"
        }
        return "运行中 \(viewModel.runningCount) · 共 \(viewModel.profiles.count) 个实例"
    }

    private func railToolButton(
        systemImage: String,
        isSelected: Bool,
        badgeColor: Color? = nil,
        helpText: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
                    .frame(width: 38, height: 32)
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
            }
            .overlay(alignment: .bottomTrailing) {
                if let badgeColor {
                    Circle()
                        .fill(badgeColor)
                        .frame(width: 7, height: 7)
                        .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                        .offset(x: -3, y: -3)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(helpText)
    }
}

@MainActor
private struct RailInstanceItem: View {
    let viewModel: AppViewModel
    let profile: BrowserProfile
    @ViewState private var hovering = false
    @ViewState private var isDropTargeted = false

    var body: some View {
        let runtime = viewModel.runtime(profile.id)
        let isSelected = viewModel.selection == .instance(profile.id)
        let isBusy = viewModel.busyIDs.contains(profile.id)

        HStack(spacing: 0) {
            Capsule()
                .fill(Color.accentColor)
                .frame(width: 3, height: 22)
                .opacity(isSelected ? 1 : 0)

            Spacer(minLength: 0)

            VStack(spacing: 3) {
                ProfileAvatarBadge(
                    profile: profile,
                    status: runtime.status,
                    isSelected: isSelected,
                    isBusy: isBusy,
                    size: 36
                )
                Text(ProfileBadgeFormatter.shortLabel(for: profile.name))
                    .font(.system(size: 9.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: 52)
            }
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(hovering && !isSelected ? Color.primary.opacity(0.06) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isDropTargeted ? Color.accentColor : Color.clear, lineWidth: 1.5)
            )

            Spacer(minLength: 0)

            Color.clear
                .frame(width: 3, height: 1)
        }
        .frame(width: CGFloat(SidebarLayoutMetrics.railWidth))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            viewModel.selection = .instance(profile.id)
        }
        .draggable(profile.id.uuidString)
        .dropDestination(for: String.self) { items, _ in
            guard let idString = items.first,
                  let draggedID = UUID(uuidString: idString) else {
                return false
            }
            viewModel.moveProfile(draggedID: draggedID, toTargetID: profile.id)
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .contextMenu {
            InstanceContextMenu(viewModel: viewModel, profile: profile)
        }
        .help(tooltipText(runtime: runtime))
    }

    private func tooltipText(runtime: BrowserInstanceRuntime) -> String {
        var lines: [String] = []
        lines.append("\(profile.name)（\(runtime.status.displayName)）")
        let target = viewModel.activeTarget(profile.id)
        if let title = target?.title, !title.isEmpty, title != "空白标签页" {
            lines.append(title)
        }
        let urlText = target?.url ?? profile.initialURL
        let host = ProfileBadgeFormatter.hostLabel(for: urlText)
        lines.append(host.isEmpty ? urlText : "\(host) · \(urlText)")
        var meta: [String] = [viewModel.engine(for: profile)?.name ?? "未配置引擎"]
        if let metrics = runtime.metrics {
            meta.append(String(format: "%.0f MB", metrics.memoryMB))
        }
        lines.append(meta.joined(separator: " · "))
        return lines.joined(separator: "\n")
    }
}
