import SwiftUI
import HeadlessHubCore

@MainActor
struct ContentView: View {
    @Bindable var viewModel: AppViewModel
    let appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        NavigationSplitView {
            SidebarView(viewModel: viewModel)
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 360)
        } detail: {
            VStack(spacing: 0) {
                if let error = viewModel.errorMessage {
                    HStack(alignment: .top) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(error).font(.callout).textSelection(.enabled)
                        Spacer()
                        Button { viewModel.errorMessage = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                    }
                    .padding(12).background(.orange.opacity(0.1))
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
            .navigationTitle(viewModel.selection == .docker ? "Docker 节点" : viewModel.selectedID.flatMap { viewModel.profile($0)?.name } ?? "多开总览墙")
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    viewModel.showsDownloadsPopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: viewModel.activeDownloadCount > 0 ? "arrow.down.circle.fill" : "arrow.down.circle")
                            .foregroundStyle(viewModel.activeDownloadCount > 0 ? Color.blue : Color.primary)
                        if viewModel.activeDownloadCount > 0 {
                            Text("\(viewModel.activeDownloadCount)")
                                .font(.caption2.monospacedDigit())
                        }
                    }
                }
                .help("查看本地下载列表 (⌥⌘L)")
                .popover(isPresented: $viewModel.showsDownloadsPopover) {
                    DownloadsPopoverView(viewModel: viewModel)
                }
                if viewModel.selection != .docker {
                if let selectedID = viewModel.selectedID, viewModel.runtime(selectedID).status == .running {
                    Button { Task { await viewModel.reload(selectedID) } } label: { Label("刷新当前网页", systemImage: "arrow.clockwise") }
                        .help("刷新当前页面 (⌘R)")
                    Button { Task { await viewModel.suspend(selectedID) } } label: { Label("挂起当前实例", systemImage: "pause.circle") }
                        .disabled(viewModel.busyIDs.contains(selectedID))
                        .help("挂起当前实例并释放内存")
                    Button { viewModel.showsInspectorPanels.toggle() } label: {
                        Label(
                            viewModel.showsInspectorPanels ? "隐藏调试栏" : "显示调试栏",
                            systemImage: "slider.horizontal.3"
                        )
                    }
                    .help(viewModel.showsInspectorPanels ? "隐藏信息与调试栏 (⌥⌘I)" : "显示信息、地址栏与调试工具 (⌥⌘I)")
                    Divider()
                }
                Button { Task { await viewModel.startAll() } } label: { Label("全部启动", systemImage: "play.circle") }
                    .help("启动或唤醒全部实例").disabled(viewModel.profiles.isEmpty)
                Button { Task { await viewModel.suspendAll() } } label: { Label("全部挂起", systemImage: "pause.circle") }
                    .help("保存网页状态与登录态并释放内存").disabled(viewModel.runningCount == 0)
                Button { Task { await viewModel.stopAll() } } label: { Label("全部停止", systemImage: "stop.circle") }
                    .disabled(!viewModel.runtimes.values.contains { $0.status.canStop })
                Divider()
                Button { viewModel.newProfile() } label: { Label("新建实例", systemImage: "plus") }
                Button { viewModel.showsBatchCreate = true } label: { Label("批量多开", systemImage: "square.grid.2x2") }
                Button { Task { await viewModel.detectEngines() } } label: { Label("刷新引擎", systemImage: "arrow.triangle.2.circlepath") }
                    .disabled(viewModel.isDetectingEngines)
                }
            }
        }
        .onAppear {
            appDelegate.openMainWindowAction = { openWindow(id: "main") }
        }
        .task { await viewModel.initialize() }
        .sheet(item: $viewModel.editorProfile) { profile in ProfileEditorSheet(viewModel: viewModel, profile: profile) }
        .sheet(isPresented: $viewModel.showsBatchCreate) { BatchCreateSheet(viewModel: viewModel) }
        .confirmationDialog("删除“\(viewModel.pendingDeletion?.name ?? "")”？", isPresented: Binding(get: { viewModel.pendingDeletion != nil }, set: { if !$0 { viewModel.pendingDeletion = nil } }), titleVisibility: .visible, presenting: viewModel.pendingDeletion) { profile in
            Button("删除配置，保留数据", role: .destructive) { Task { await viewModel.delete(profile, removeData: false) } }
            Button("删除配置并清理数据", role: .destructive) { Task { await viewModel.delete(profile, removeData: true) } }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("运行中的实例会先停止。清理持久化目录将永久移除其中的数据。") }
    }
}
