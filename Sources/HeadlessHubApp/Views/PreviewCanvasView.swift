import SwiftUI
import AppKit
import QuartzCore
import HeadlessHubCore

@MainActor
struct PreviewCanvasView: View {
    @Bindable var viewModel: AppViewModel
    let profile: BrowserProfile
    var showsControls: Bool = true

    private var isRunning: Bool { viewModel.runtime(profile.id).status == .running }
    private var isPinnedViewport: Bool { viewModel.pinnedViewports[profile.id] != nil }
    private var activeTargetID: String { viewModel.activeTarget(profile.id)?.id ?? "" }

    var body: some View {
        VStack(spacing: 0) {
            if showsControls {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ViewportPicker(viewport: Binding(
                            get: { viewModel.pinnedViewports[profile.id] ?? viewModel.screenshotViewports[profile.id] ?? profile.viewport },
                            set: { viewport in Task { await viewModel.setViewport(profile.id, viewport: viewport) } }
                        ))
                        .frame(width: 200)
                        .disabled(!isRunning)
                        if isPinnedViewport {
                            Button("自适应窗口") { Task { await viewModel.resetAutoViewport(profile.id) } }
                                .disabled(!isRunning)
                        }
                        Picker("帧率上限", selection: Binding(
                            get: { viewModel.targetStreamFPS },
                            set: { fps in Task { await viewModel.setTargetStreamFPS(fps) } }
                        )) {
                            Text("60 FPS").tag(60)
                            Text("30 FPS").tag(30)
                            Text("15 FPS").tag(15)
                        }
                        .frame(width: 155)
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
                            Label(profile.headless ? "无头" : "桌面窗口", systemImage: profile.headless ? "eye.slash" : "macwindow")
                                .font(.caption)
                                .foregroundStyle(profile.headless ? Color.secondary : Color.blue)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(viewModel.busyIDs.contains(profile.id))
                        .help("点击在桌面窗口与无头模式之间切换（运行中的实例将自动重启生效）")
                        if !profile.headless && isRunning {
                            Button { viewModel.focusBrowserWindow(profile.id) } label: {
                                Label("显示窗口", systemImage: "macwindow")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("前置显示此实例的桌面浏览器窗口")
                        }
                        if let fps = viewModel.liveFPS[profile.id], isRunning {
                            Text("实时 \(fps) FPS")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Button { Task { await viewModel.capture(profile.id) } } label: { Label("抓图", systemImage: "camera") }
                            .disabled(!isRunning)
                        Button { viewModel.exportScreenshot(profile.id) } label: { Label("导出 PNG", systemImage: "square.and.arrow.up") }
                            .disabled(!isRunning && viewModel.screenshotData[profile.id] == nil)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                }
                Divider()
            }
            GeometryReader { geometry in
                let canvasW = max(320, Int(geometry.size.width.rounded()))
                let canvasH = max(240, Int(geometry.size.height.rounded()))
                let displayRect = targetRect(for: geometry.size)
                ZStack {
                    Color(nsColor: showsControls ? .underPageBackgroundColor : .textBackgroundColor)
                    if isRunning {
                        VideoSurfaceView(
                            profileID: profile.id,
                            viewModel: viewModel,
                            fallbackImage: viewModel.screenshots[profile.id],
                            activeRect: displayRect
                        )
                        CanvasInteractionView(
                            activeRect: displayRect,
                            viewport: viewModel.screenshotViewports[profile.id] ?? ViewportSize(width: canvasW, height: canvasH),
                            onMouseMove: { x, y, buttons in viewModel.streamMouseMove(profile.id, x: x, y: y, buttons: buttons) },
                            onMouseDown: { x, y, button, clicks in viewModel.streamMouseDown(profile.id, x: x, y: y, button: button, clickCount: clicks) },
                            onMouseUp: { x, y, button, clicks in viewModel.streamMouseUp(profile.id, x: x, y: y, button: button, clickCount: clicks) },
                            onScroll: { x, y, dx, dy in viewModel.streamScroll(profile.id, x: x, y: y, deltaX: dx, deltaY: dy) },
                            onText: { text in viewModel.streamInsertText(profile.id, text: text) },
                            onKey: { key, code, vk, text, mods, cmds in
                                viewModel.streamKeyPress(profile.id, key: key, code: code, vkCode: vk, text: text, modifiers: mods, commands: cmds)
                            },
                            onCopy: { cut in viewModel.streamCopySelection(profile.id, cutAfterCopy: cut) }
                        )
                        if viewModel.screenshots[profile.id] == nil {
                            ContentUnavailableView {
                                Label("正在建立 60 FPS 视频流…", systemImage: "display")
                            } description: {
                                Text("连接就绪后即可实时操作、点击与键盘输入。")
                            }
                            .allowsHitTesting(false)
                        }
                    } else if viewModel.runtime(profile.id).status == .suspended {
                        if let snapshotImage = viewModel.screenshots[profile.id] {
                            Image(nsImage: snapshotImage)
                                .resizable()
                                .scaledToFit()
                                .opacity(0.28)
                        }
                        ContentUnavailableView {
                            Label("浏览器实例已挂起", systemImage: "pause.circle.fill")
                        } description: {
                            Text("已保存当前网页状态与用户目录数据，点击唤醒继续浏览。")
                        } actions: {
                            StartStopButton(viewModel: viewModel, profile: profile)
                                .buttonStyle(.borderedProminent)
                        }
                        .padding(24)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                    } else {
                        ContentUnavailableView {
                            Label("浏览器尚未启动", systemImage: "display")
                        } description: {
                            Text("启动实例后，在这里查看和操作浏览器。")
                        } actions: {
                            StartStopButton(viewModel: viewModel, profile: profile)
                        }
                    }
                    if viewModel.navigatingIDs.contains(profile.id) {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在加载页面…").font(.caption)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                        .shadow(radius: 4)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: showsControls ? 10 : 0))
                .task(id: "\(profile.id.uuidString)-\(activeTargetID)-\(isRunning)") {
                    guard isRunning else { return }
                    await viewModel.attachLiveStream(for: profile.id, viewport: ViewportSize(width: canvasW, height: canvasH))
                }
                .task(id: "\(profile.id.uuidString)-\(canvasW)x\(canvasH)-\(isRunning)") {
                    guard isRunning else { return }
                    try? await Task.sleep(for: .milliseconds(200))
                    guard !Task.isCancelled else { return }
                    await viewModel.syncCanvasViewport(profile.id, viewport: ViewportSize(width: canvasW, height: canvasH))
                }
                .onDisappear {
                    Task { await viewModel.detachLiveStream(ifMatching: profile.id) }
                }
            }
        }
    }

    private func targetRect(for available: CGSize) -> CGRect {
        guard available.width > 0, available.height > 0 else { return .zero }
        if profile.headless && !isPinnedViewport {
            return CGRect(origin: .zero, size: available)
        }
        let imageSize: CGSize
        if let viewport = viewModel.screenshotViewports[profile.id], viewport.width > 0, viewport.height > 0 {
            imageSize = CGSize(width: viewport.width, height: viewport.height)
        } else {
            imageSize = viewModel.screenshots[profile.id]?.size ?? CGSize(width: available.width, height: available.height)
        }
        guard imageSize.width > 0, imageSize.height > 0 else { return CGRect(origin: .zero, size: available) }
        let scale = min(available.width / imageSize.width, available.height / imageSize.height)
        let width = imageSize.width * scale
        let height = imageSize.height * scale
        return CGRect(x: (available.width - width) / 2, y: (available.height - height) / 2, width: width, height: height)
    }
}

@MainActor
private struct VideoSurfaceView: NSViewRepresentable {
    var profileID: UUID
    var viewModel: AppViewModel
    var fallbackImage: NSImage?
    var activeRect: CGRect

    func makeNSView(context: Context) -> VideoSurfaceNSView {
        let view = VideoSurfaceNSView()
        update(view)
        return view
    }

    func updateNSView(_ nsView: VideoSurfaceNSView, context: Context) {
        update(nsView)
    }

    private func update(_ view: VideoSurfaceNSView) {
        view.activeRect = activeRect
        if !view.hasPresentedLiveFrame, let fallbackImage,
           let cgImage = fallbackImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            view.present(cgImage: cgImage, markLive: false)
        }
        viewModel.liveFrameRenderer = { [weak view] frameProfileID, cgImage, _ in
            guard frameProfileID == profileID else { return }
            view?.present(cgImage: cgImage, markLive: true)
        }
    }
}

@MainActor
private final class VideoSurfaceNSView: NSView {
    private let videoLayer = CALayer()
    var activeRect: CGRect = .zero { didSet { syncFrame() } }
    var hasPresentedLiveFrame = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        videoLayer.contentsGravity = .resize
        videoLayer.magnificationFilter = .linear
        videoLayer.minificationFilter = .linear
        videoLayer.drawsAsynchronously = true
        videoLayer.isOpaque = true
        videoLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        layer?.addSublayer(videoLayer)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        videoLayer.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
    }

    override func layout() {
        super.layout()
        syncFrame()
    }

    private func syncFrame() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let target = activeRect.width > 0 && activeRect.height > 0 ? activeRect : bounds
        let flippedY = bounds.height - target.maxY
        videoLayer.frame = CGRect(x: target.minX, y: flippedY, width: target.width, height: target.height)
        CATransaction.commit()
    }

    func present(cgImage: CGImage, markLive: Bool) {
        if markLive { hasPresentedLiveFrame = true }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.contents = cgImage
        CATransaction.commit()
    }
}

@MainActor
private struct CanvasInteractionView: NSViewRepresentable {
    var activeRect: CGRect
    var viewport: ViewportSize
    var onMouseMove: @MainActor (Double, Double, Int) -> Void
    var onMouseDown: @MainActor (Double, Double, String, Int) -> Void
    var onMouseUp: @MainActor (Double, Double, String, Int) -> Void
    var onScroll: @MainActor (Double, Double, Double, Double) -> Void
    var onText: @MainActor (String) -> Void
    var onKey: @MainActor (String, String, Int, String?, Int, [String]?) -> Void
    var onCopy: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> InteractionNSView {
        let view = InteractionNSView()
        update(view)
        return view
    }

    func updateNSView(_ nsView: InteractionNSView, context: Context) {
        update(nsView)
    }

    private func update(_ view: InteractionNSView) {
        view.activeRect = activeRect
        view.viewport = viewport
        view.onMouseMove = onMouseMove
        view.onMouseDown = onMouseDown
        view.onMouseUp = onMouseUp
        view.onScroll = onScroll
        view.onText = onText
        view.onKey = onKey
        view.onCopy = onCopy
    }
}

@MainActor
private final class InteractionNSView: NSView, @preconcurrency NSTextInputClient {
    var activeRect: CGRect = .zero
    var viewport: ViewportSize = .desktop1440
    var onMouseMove: (@MainActor (Double, Double, Int) -> Void)?
    var onMouseDown: (@MainActor (Double, Double, String, Int) -> Void)?
    var onMouseUp: (@MainActor (Double, Double, String, Int) -> Void)?
    var onScroll: (@MainActor (Double, Double, Double, Double) -> Void)?
    var onText: (@MainActor (String) -> Void)?
    var onKey: (@MainActor (String, String, Int, String?, Int, [String]?) -> Void)?
    var onCopy: (@MainActor (Bool) -> Void)?

    private var markedTextStorage = ""
    private var lastClickViewPoint: CGPoint = CGPoint(x: 200, y: 200)
    private var lastSentMovePoint: CGPoint = .zero
    private var lastMoveTime: TimeInterval = 0
    private var pendingScrollX: Double = 0
    private var pendingScrollY: Double = 0
    private var lastScrollLocation: CGPoint = .zero
    private var scrollTask: Task<Void, Never>?
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        guard let point = mappedPoint(from: location) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastMoveTime >= 0.025,
              hypot(point.x - lastSentMovePoint.x, point.y - lastSentMovePoint.y) >= 2 else { return }
        lastMoveTime = now
        lastSentMovePoint = point
        onMouseMove?(point.x, point.y, 0)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let location = convert(event.locationInWindow, from: nil)
        lastClickViewPoint = location
        guard let point = mappedPoint(from: location) else { return }
        onMouseDown?(point.x, point.y, "left", max(1, event.clickCount))
    }

    override func mouseDragged(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        guard let point = mappedPoint(from: location) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastMoveTime >= 0.016 else { return }
        lastMoveTime = now
        onMouseMove?(point.x, point.y, 1)
    }

    override func mouseUp(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        guard let point = mappedPoint(from: location) else { return }
        onMouseUp?(point.x, point.y, "left", max(1, event.clickCount))
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let location = convert(event.locationInWindow, from: nil)
        lastClickViewPoint = location
        guard let point = mappedPoint(from: location) else { return }
        onMouseDown?(point.x, point.y, "right", max(1, event.clickCount))
    }

    override func rightMouseUp(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        guard let point = mappedPoint(from: location) else { return }
        onMouseUp?(point.x, point.y, "right", max(1, event.clickCount))
    }

    override func scrollWheel(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        guard let point = mappedPoint(from: location) else { return }
        let factor = event.hasPreciseScrollingDeltas ? 1.0 : 12.0
        pendingScrollX += -event.scrollingDeltaX * factor
        pendingScrollY += -event.scrollingDeltaY * factor
        lastScrollLocation = point
        guard scrollTask == nil else { return }
        scrollTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard let self else { return }
            let dx = self.pendingScrollX
            let dy = self.pendingScrollY
            let pos = self.lastScrollLocation
            self.pendingScrollX = 0
            self.pendingScrollY = 0
            self.scrollTask = nil
            guard abs(dx) > 0.5 || abs(dy) > 0.5 else { return }
            self.onScroll?(pos.x, pos.y, dx, dy)
        }
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "v":
                if let paste = NSPasteboard.general.string(forType: .string), !paste.isEmpty {
                    onText?(paste)
                }
                return
            case "a":
                onKey?("a", "KeyA", 65, nil, 4, ["selectAll"])
                return
            case "c":
                onCopy?(false)
                return
            case "x":
                onCopy?(true)
                return
            case "z":
                if flags.contains(.shift) {
                    onKey?("z", "KeyZ", 90, nil, 12, ["redo"])
                } else {
                    onKey?("z", "KeyZ", 90, nil, 4, ["undo"])
                }
                return
            default:
                super.keyDown(with: event)
                return
            }
        }
        if inputContext?.handleEvent(event) == true { return }
        if !handleSpecialKeyCode(event.keyCode),
           let chars = event.characters, !chars.isEmpty,
           chars.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }) {
            onText?(chars)
        }
    }

    // MARK: - NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        markedTextStorage = ""
        let text = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        guard !text.isEmpty else { return }
        onText?(text)
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        markedTextStorage = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
    }

    func unmarkText() {
        markedTextStorage = ""
    }

    func selectedRange() -> NSRange {
        NSRange(location: NSNotFound, length: 0)
    }

    func markedRange() -> NSRange {
        markedTextStorage.isEmpty
            ? NSRange(location: NSNotFound, length: 0)
            : NSRange(location: 0, length: (markedTextStorage as NSString).length)
    }

    func hasMarkedText() -> Bool {
        !markedTextStorage.isEmpty
    }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        nil
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        []
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let localRect = NSRect(x: lastClickViewPoint.x, y: lastClickViewPoint.y + 18, width: 1, height: 18)
        let windowRect = convert(localRect, to: nil)
        return window?.convertToScreen(windowRect) ?? windowRect
    }

    func characterIndex(for point: NSPoint) -> Int {
        NSNotFound
    }

    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(insertNewline(_:)), #selector(insertLineBreak(_:)):
            onKey?("Enter", "Enter", 13, "\r", 0, nil)
        case #selector(deleteBackward(_:)):
            onKey?("Backspace", "Backspace", 8, nil, 0, nil)
        case #selector(deleteForward(_:)):
            onKey?("Delete", "Delete", 46, nil, 0, nil)
        case #selector(insertTab(_:)):
            onKey?("Tab", "Tab", 9, nil, 0, nil)
        case #selector(insertBacktab(_:)):
            onKey?("Tab", "Tab", 9, nil, 8, nil)
        case #selector(cancelOperation(_:)):
            onKey?("Escape", "Escape", 27, nil, 0, nil)
        case #selector(moveLeft(_:)):
            onKey?("ArrowLeft", "ArrowLeft", 37, nil, 0, nil)
        case #selector(moveRight(_:)):
            onKey?("ArrowRight", "ArrowRight", 39, nil, 0, nil)
        case #selector(moveUp(_:)):
            onKey?("ArrowUp", "ArrowUp", 38, nil, 0, nil)
        case #selector(moveDown(_:)):
            onKey?("ArrowDown", "ArrowDown", 40, nil, 0, nil)
        case #selector(moveToBeginningOfLine(_:)), #selector(moveToBeginningOfDocument(_:)):
            onKey?("Home", "Home", 36, nil, 0, nil)
        case #selector(moveToEndOfLine(_:)), #selector(moveToEndOfDocument(_:)):
            onKey?("End", "End", 35, nil, 0, nil)
        case #selector(pageUp(_:)):
            onKey?("PageUp", "PageUp", 33, nil, 0, nil)
        case #selector(pageDown(_:)):
            onKey?("PageDown", "PageDown", 34, nil, 0, nil)
        default:
            break
        }
    }

    private func handleSpecialKeyCode(_ keyCode: UInt16) -> Bool {
        switch keyCode {
        case 36, 76: onKey?("Enter", "Enter", 13, "\r", 0, nil)
        case 51: onKey?("Backspace", "Backspace", 8, nil, 0, nil)
        case 117: onKey?("Delete", "Delete", 46, nil, 0, nil)
        case 48: onKey?("Tab", "Tab", 9, nil, 0, nil)
        case 53: onKey?("Escape", "Escape", 27, nil, 0, nil)
        case 123: onKey?("ArrowLeft", "ArrowLeft", 37, nil, 0, nil)
        case 124: onKey?("ArrowRight", "ArrowRight", 39, nil, 0, nil)
        case 126: onKey?("ArrowUp", "ArrowUp", 38, nil, 0, nil)
        case 125: onKey?("ArrowDown", "ArrowDown", 40, nil, 0, nil)
        default: return false
        }
        return true
    }

    private func mappedPoint(from location: CGPoint) -> CGPoint? {
        guard activeRect.contains(location), activeRect.width > 0, activeRect.height > 0 else { return nil }
        let x = Double((location.x - activeRect.minX) / activeRect.width) * Double(viewport.width)
        let y = Double((location.y - activeRect.minY) / activeRect.height) * Double(viewport.height)
        return CGPoint(
            x: min(Double(max(1, viewport.width) - 1), max(0, x)),
            y: min(Double(max(1, viewport.height) - 1), max(0, y))
        )
    }
}
