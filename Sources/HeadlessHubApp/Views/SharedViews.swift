import AppKit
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

@MainActor
struct ProfileAvatarBadge: View {
    let profile: BrowserProfile
    let status: InstanceStatus
    var isSelected: Bool = false
    var isBusy: Bool = false
    var size: CGFloat = 28
    var accentColor: Color = .accentColor

    private static let palette: [Color] = [
        Color(red: 0.20, green: 0.48, blue: 0.96),
        Color(red: 0.36, green: 0.39, blue: 0.92),
        Color(red: 0.56, green: 0.33, blue: 0.90),
        Color(red: 0.84, green: 0.27, blue: 0.56),
        Color(red: 0.86, green: 0.30, blue: 0.28),
        Color(red: 0.88, green: 0.47, blue: 0.16),
        Color(red: 0.15, green: 0.64, blue: 0.42),
        Color(red: 0.08, green: 0.60, blue: 0.58),
        Color(red: 0.12, green: 0.56, blue: 0.78),
        Color(red: 0.35, green: 0.45, blue: 0.58)
    ]

    var body: some View {
        let index = ProfileBadgeFormatter.colorIndex(for: profile.id, paletteCount: Self.palette.count)
        let baseColor = Self.palette[index]
        let isEmphasized = status.isActive || isSelected
        let cornerRadius = max(6, size * 0.27)
        let dotSize = max(7, min(11, size * 0.29))
        let fillColor: Color = {
            if isEmphasized {
                return baseColor.opacity(isSelected ? 0.95 : 0.84)
            } else if status == .suspended {
                return baseColor.opacity(0.28)
            } else {
                return baseColor.opacity(0.16)
            }
        }()

        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(fillColor)

            if isBusy {
                ProgressView()
                    .controlSize(.mini)
                    .tint(isEmphasized ? .white : baseColor)
            } else {
                Text(ProfileBadgeFormatter.monogram(for: profile.name))
                    .font(.system(size: max(10, size * 0.37), weight: .bold, design: .rounded))
                    .foregroundStyle(isEmphasized ? Color.white : baseColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, 2)
            }

            if isSelected {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(accentColor, lineWidth: 1.5)
            } else if status == .error {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.red.opacity(0.6), lineWidth: 1)
            }
        }
        .frame(width: size, height: size)
        .overlay(alignment: .bottomTrailing) {
            ZStack {
                Circle()
                    .fill(Color(nsColor: .windowBackgroundColor))
                    .frame(width: dotSize + 3, height: dotSize + 3)
                Circle()
                    .fill(status.tint)
                    .frame(width: dotSize, height: dotSize)
            }
            .offset(x: 2, y: 2)
        }
    }
}

@MainActor
struct SidebarVisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .sidebar
        nsView.blendingMode = .behindWindow
        nsView.state = .followsWindowActiveState
    }
}

@MainActor
struct ResizeCursorOverlay: NSViewRepresentable {
    func makeNSView(context: Context) -> ResizeCursorNSView {
        ResizeCursorNSView()
    }

    func updateNSView(_ nsView: ResizeCursorNSView, context: Context) {
        nsView.window?.invalidateCursorRects(for: nsView)
    }

    @MainActor
    final class ResizeCursorNSView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }
    }
}

@MainActor
struct WindowTitlebarDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragAreaNSView {
        DragAreaNSView()
    }

    func updateNSView(_ nsView: DragAreaNSView, context: Context) {}

    @MainActor
    final class DragAreaNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.performZoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }
    }
}

@MainActor
struct WindowMinSizeConfigurator: NSViewRepresentable {
    let minSize: CGSize
    let onWindowResolved: @MainActor (NSWindow) -> Void
    var onTitlebarInsetChanged: (@MainActor (CGFloat) -> Void)? = nil

    func makeNSView(context: Context) -> WindowObserverNSView {
        let view = WindowObserverNSView()
        view.minSize = minSize
        view.onWindowResolved = onWindowResolved
        view.onTitlebarInsetChanged = onTitlebarInsetChanged
        return view
    }

    func updateNSView(_ nsView: WindowObserverNSView, context: Context) {
        nsView.minSize = minSize
        nsView.onWindowResolved = onWindowResolved
        nsView.onTitlebarInsetChanged = onTitlebarInsetChanged
        nsView.applyIfReady()
    }

    static func dismantleNSView(_ nsView: WindowObserverNSView, coordinator: ()) {
        nsView.removeFullScreenObservers()
    }

    @MainActor
    final class WindowObserverNSView: NSView {
        var minSize: CGSize = .zero
        var onWindowResolved: (@MainActor (NSWindow) -> Void)?
        var onTitlebarInsetChanged: (@MainActor (CGFloat) -> Void)?
        private var fullScreenObservers: [NSObjectProtocol] = []
        private weak var observedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            installFullScreenObserversIfNeeded()
            applyIfReady()
            Task { @MainActor [weak self] in
                self?.reportTitlebarInset()
            }
        }

        func removeFullScreenObservers() {
            let center = NotificationCenter.default
            for token in fullScreenObservers {
                center.removeObserver(token)
            }
            fullScreenObservers.removeAll()
            observedWindow = nil
        }

        private func installFullScreenObserversIfNeeded() {
            guard observedWindow !== window else { return }
            removeFullScreenObservers()
            guard let window else { return }
            observedWindow = window
            let center = NotificationCenter.default
            let names: [Notification.Name] = [
                NSWindow.didEnterFullScreenNotification,
                NSWindow.didExitFullScreenNotification
            ]
            for name in names {
                let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.reportTitlebarInset()
                    }
                }
                fullScreenObservers.append(token)
            }
        }

        func applyIfReady() {
            guard let window else { return }
            if window.contentMinSize != minSize {
                window.contentMinSize = minSize
            }
            if window.minSize != minSize {
                window.minSize = minSize
            }
            if window.toolbar != nil {
                window.toolbar = nil
            }
            if !window.titlebarAppearsTransparent {
                window.titlebarAppearsTransparent = true
            }
            if window.titleVisibility != .hidden {
                window.titleVisibility = .hidden
            }
            onWindowResolved?(window)
            reportTitlebarInset()
        }

        private func reportTitlebarInset() {
            guard let window else { return }
            let inset: CGFloat
            if window.styleMask.contains(.fullScreen) {
                inset = 12
            } else if let zoomFrame = window.standardWindowButton(.zoomButton)?.frame, zoomFrame.maxX > 0 {
                inset = max(72, zoomFrame.maxX + 12)
            } else {
                inset = 76
            }
            onTitlebarInsetChanged?(inset)
        }
    }
}
