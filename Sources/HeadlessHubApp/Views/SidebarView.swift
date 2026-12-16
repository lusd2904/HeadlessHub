import SwiftUI
import HeadlessHubCore

@MainActor
struct SidebarView: View {
    @Bindable var viewModel: AppViewModel
    @FocusState private var searchFocused: Bool
    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索名称、分组或网址", text: $viewModel.searchText).textFieldStyle(.plain).focused($searchFocused)
                    if !viewModel.searchText.isEmpty { Button { viewModel.searchText = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain) }
                }.padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                Picker("状态", selection: $viewModel.statusFilter) {
                    ForEach(InstanceFilter.allCases) { filter in Text(filter.rawValue).tag(filter) }
                }.pickerStyle(.segmented).labelsHidden()
            }.padding(12)
            List(selection: $viewModel.selection) {
                Label("多开总览墙", systemImage: "rectangle.grid.2x2")
                    .font(.headline).padding(.vertical, 6).tag(WorkspaceSelection.overview)
                HStack(spacing: 8) {
                    Label("Docker 节点", systemImage: "shippingbox")
                    Spacer(minLength: 0)
                    Circle().fill(viewModel.dockerIsOnline ? Color.green : Color.secondary).frame(width: 7, height: 7)
                    Text(viewModel.dockerIsOnline ? "\(viewModel.dockerHealth?.runningCount ?? 0) 运行" : "离线")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }.padding(.vertical, 6).tag(WorkspaceSelection.docker)
                Section {
                    ForEach(viewModel.filteredProfiles) { profile in
                        SidebarInstanceRow(viewModel: viewModel, profile: profile)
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
                        if viewModel.profiles.count > 1 {
                            Text("拖拽排序")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }.listStyle(.sidebar)
            Divider()
            HStack {
                Circle().fill(.green).frame(width: 6, height: 6)
                Text(viewModel.suspendedCount > 0
                    ? "运行 \(viewModel.runningCount) · 挂起 \(viewModel.suspendedCount) / 共 \(viewModel.profiles.count)"
                    : "运行中 \(viewModel.runningCount) / 共 \(viewModel.profiles.count)")
                Spacer()
                if viewModel.isLoading { ProgressView().controlSize(.small) }
            }.font(.caption).foregroundStyle(.secondary).padding(12)
        }
        .onChange(of: viewModel.focusSearchRequest) { _, _ in searchFocused = true }
    }
}

@MainActor
private struct SidebarInstanceRow: View {
    let viewModel: AppViewModel
    let profile: BrowserProfile
    @ViewState private var hovering = false
    var body: some View {
        let runtime = viewModel.runtime(profile.id)
        HStack(spacing: 9) {
            Circle().fill(runtime.status.tint).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 5) {
                Text(profile.name).font(.body.weight(.medium)).lineLimit(1)
                HStack(spacing: 5) {
                    Text(viewModel.engine(for: profile)?.kind.shortLabel ?? "未配置")
                    if let port = runtime.debugPort { Text(":\(String(port))").monospaced() }
                    if runtime.status == .suspended {
                        Text("已挂起").foregroundStyle(.indigo)
                    } else if runtime.status == .error {
                        Text("异常").foregroundStyle(.red)
                    }
                    if let metrics = runtime.metrics { Text(String(format: "%.0f MB", metrics.memoryMB)).monospacedDigit() }
                }.font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if hovering || viewModel.busyIDs.contains(profile.id) {
                StartStopButton(viewModel: viewModel, profile: profile).labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            if hovering && viewModel.filteredProfiles.count > 1 {
                Image(systemName: "line.3.horizontal")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .help("按住上下拖动可调整排序")
            }
        }.padding(.vertical, 6).onHover { hovering = $0 }
    }
}
