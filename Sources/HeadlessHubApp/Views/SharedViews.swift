import SwiftUI
import HeadlessHubCore

@propertyWrapper
struct ViewState<Value>: DynamicProperty {
    private var storage: SwiftUI.State<Value>

    init(wrappedValue: Value) { self.storage = SwiftUI.State(wrappedValue: wrappedValue) }
    init(initialValue: Value) { self.storage = SwiftUI.State(initialValue: initialValue) }

    var wrappedValue: Value {
        get { storage.wrappedValue }
        nonmutating set { storage.wrappedValue = newValue }
    }

    var projectedValue: Binding<Value> { storage.projectedValue }
}

extension ViewState where Value: ExpressibleByNilLiteral {
    init() { self.storage = SwiftUI.State(wrappedValue: nil) }
}

extension InstanceStatus {
    var tint: Color {
        switch self {
        case .running: .green
        case .starting, .stopping: .orange
        case .suspended: .indigo
        case .stopped: .secondary
        case .error: .red
        }
    }
}

struct StatusBadge: View {
    let status: InstanceStatus
    var body: some View {
        Label { Text(status.displayName) } icon: { Circle().fill(status.tint).frame(width: 7, height: 7) }
            .font(.caption).foregroundStyle(status.tint)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(status.tint.opacity(0.1), in: Capsule())
    }
}

struct EnginePicker: View {
    let engines: [BrowserEngine]
    @Binding var path: String?
    var body: some View {
        Picker("浏览器引擎", selection: $path) {
            Text("使用默认引擎").tag(Optional<String>.none)
            ForEach(engines) { engine in
                Text(engine.name + (engine.isAvailable ? "" : "（不可用）")).tag(Optional(engine.executablePath))
            }
            if let path, !engines.contains(where: { $0.executablePath == path }) {
                Text("未检测到：\(path)").tag(Optional(path))
            }
        }
    }
}

struct ViewportPicker: View {
    @Binding var viewport: ViewportSize
    var body: some View {
        Picker("视口", selection: $viewport) {
            ForEach(ViewportSize.allPresets, id: \.self) { size in
                Text("\(size.width) × \(size.height)").tag(size)
            }
            if !ViewportSize.allPresets.contains(viewport) {
                Text("\(viewport.width) × \(viewport.height)（自定义）").tag(viewport)
            }
        }
    }
}

@MainActor
struct InstanceContextMenu: View {
    let viewModel: AppViewModel
    let profile: BrowserProfile
    var body: some View {
        let isEmbedded = viewModel.isEmbedded(profile)
        let status = viewModel.runtime(profile.id).status
        Button(status == .suspended ? "唤醒" : "启动", systemImage: status == .suspended ? "bolt.circle.fill" : "play.fill") {
            Task { await viewModel.start(profile) }
        }
        .disabled(!status.canStart || viewModel.busyIDs.contains(profile.id))
        if status == .running {
            Button("挂起（保存状态并释放内存）", systemImage: "pause.circle") {
                Task { await viewModel.suspend(profile.id) }
            }
            .disabled(viewModel.busyIDs.contains(profile.id))
        }
        Button("停止", systemImage: "stop.fill") { Task { await viewModel.stop(profile.id) } }
            .disabled(!status.canStop || viewModel.busyIDs.contains(profile.id))
        Button("重新启动", systemImage: "arrow.clockwise") { Task { await viewModel.start(profile, restart: true) } }
            .disabled(viewModel.busyIDs.contains(profile.id))
        Divider()
        if !isEmbedded && !profile.headless {
            Button("显示浏览器窗口", systemImage: "macwindow") { viewModel.focusBrowserWindow(profile.id) }
                .disabled(viewModel.runtime(profile.id).status != .running)
        }
        Button("编辑配置", systemImage: "slider.horizontal.3") { viewModel.editorProfile = profile }
        if isEmbedded {
            Button("清空站点 Cookie 与缓存", systemImage: "trash.slash") {
                Task { await viewModel.clearEmbeddedData(profile.id) }
            }
            .disabled(viewModel.busyIDs.contains(profile.id))
        } else {
            Button(profile.headless ? "切换为桌面窗口模式（有头）" : "切换为无头模式（隐藏窗口）",
                   systemImage: profile.headless ? "macwindow" : "eye.slash") {
                Task { await viewModel.toggleHeadlessMode(profile.id) }
            }
            .disabled(viewModel.busyIDs.contains(profile.id))
            Button(profile.disableGPU ? "开启 GPU 硬件加速（Metal）" : "关闭 GPU 加速（切换软件渲染）",
                   systemImage: profile.disableGPU ? "bolt.fill" : "cpu") {
                Task { await viewModel.toggleGPUAcceleration(profile.id) }
            }
            .disabled(viewModel.busyIDs.contains(profile.id))
        }
        Button("移到顶部", systemImage: "arrow.up.to.line") { viewModel.moveProfileToTop(profile.id) }
            .disabled(viewModel.profiles.first?.id == profile.id)
        Button("克隆实例", systemImage: "square.on.square") { viewModel.clone(profile) }
        if !isEmbedded {
            Button("复制 CDP 地址", systemImage: "doc.on.doc") { viewModel.copy(viewModel.endpoint(profile.id)) }
                .disabled(viewModel.endpoint(profile.id).isEmpty)
            Button("在 Finder 中显示数据", systemImage: "folder") { viewModel.revealData(profile.id) }
                .disabled(viewModel.runtime(profile.id).effectiveDataDir == nil)
        }
        Divider()
        Button("删除实例…", systemImage: "trash", role: .destructive) { viewModel.pendingDeletion = profile }
            .disabled(viewModel.busyIDs.contains(profile.id))
    }
}

@MainActor
struct StartStopButton: View {
    let viewModel: AppViewModel
    let profile: BrowserProfile
    var body: some View {
        let status = viewModel.runtime(profile.id).status
        Button {
            Task {
                if status.canStop { await viewModel.stop(profile.id) }
                else { await viewModel.start(profile) }
            }
        } label: {
            Label(
                status.canStop ? "停止" : (status == .suspended ? "唤醒" : "启动"),
                systemImage: status.canStop ? "stop.fill" : (status == .suspended ? "bolt.circle.fill" : "play.fill")
            )
        }
        .disabled(viewModel.busyIDs.contains(profile.id) || status == .stopping)
    }
}
