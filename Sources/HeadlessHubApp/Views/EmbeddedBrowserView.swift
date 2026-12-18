import AppKit
import HeadlessHubCore
import SwiftUI
import WebKit

@MainActor
struct EmbeddedWebViewContainer: NSViewRepresentable {
    let webView: WKWebView
    var isHostHidden: Bool = false

    func makeNSView(context: Context) -> HostView {
        let host = HostView()
        host.isHidden = isHostHidden
        host.attach(webView)
        return host
    }

    func updateNSView(_ nsView: HostView, context: Context) {
        let wasHidden = nsView.isHidden
        if nsView.isHidden != isHostHidden {
            nsView.isHidden = isHostHidden
        }
        nsView.attach(webView)
        if wasHidden && !isHostHidden {
            nsView.needsLayout = true
            webView.needsDisplay = true
        }
    }

    static func dismantleNSView(_ nsView: HostView, coordinator: ()) {
        nsView.isDismantled = true
        nsView.expectedWebView = nil
        for subview in nsView.subviews where subview.superview === nsView {
            subview.removeFromSuperview()
        }
    }

    @MainActor
    final class HostView: NSView {
        fileprivate weak var expectedWebView: WKWebView?
        fileprivate var isDismantled = false

        func attach(_ target: WKWebView) {
            guard !isDismantled else { return }
            expectedWebView = target

            if self.window == nil,
               let currentSuperview = target.superview,
               currentSuperview !== self,
               currentSuperview.window != nil {
                return
            }

            if target.superview === self {
                if target.frame != bounds {
                    target.frame = bounds
                    target.needsLayout = true
                }
                if target.isHidden {
                    target.isHidden = false
                    target.needsDisplay = true
                }
                return
            }

            for subview in subviews where subview !== target {
                subview.removeFromSuperview()
            }
            if target.superview != nil {
                target.removeFromSuperview()
            }
            target.frame = bounds
            target.autoresizingMask = [.width, .height]
            target.isHidden = false
            addSubview(target)
            needsLayout = true
            target.needsLayout = true
            target.needsDisplay = true
        }

        private func ensureAttachedIfInWindow() {
            guard !isDismantled, window != nil, let target = expectedWebView else { return }
            if target.superview !== self || target.frame != bounds || target.isHidden {
                attach(target)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, !isDismantled else { return }
            ensureAttachedIfInWindow()
            Task { @MainActor [weak self] in
                self?.ensureAttachedIfInWindow()
            }
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            for subview in subviews where subview.frame != bounds {
                subview.frame = bounds
            }
        }

        override func layout() {
            super.layout()
            for subview in subviews where subview.frame != bounds {
                subview.frame = bounds
            }
        }
    }
}

@MainActor
struct EmbeddedBrowserView: View {
    let viewModel: AppViewModel
    let profile: BrowserProfile
    var isHostHidden: Bool = false

    var body: some View {
        let runtime = viewModel.runtime(profile.id)
        let isRunning = runtime.status == .running
        let isSuspended = runtime.status == .suspended
        let _ = viewModel.embeddedNavRevision
        if isRunning, let webView = viewModel.embeddedBrowserManager.activeWebView(for: profile.id) {
            EmbeddedWebViewContainer(webView: webView, isHostHidden: isHostHidden)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isSuspended {
            ZStack {
                Color(nsColor: .textBackgroundColor)
                if let snapshotImage = viewModel.screenshots[profile.id] {
                    Image(nsImage: snapshotImage)
                        .resizable()
                        .scaledToFit()
                        .opacity(0.28)
                }
                ContentUnavailableView {
                    Label("浏览器实例已挂起", systemImage: "pause.circle.fill")
                } description: {
                    Text("已保存当前网页状态、浏览历史与会话登录态，内存已释放。")
                } actions: {
                    StartStopButton(viewModel: viewModel, profile: profile)
                        .buttonStyle(.borderedProminent)
                }
                .padding(24)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                .padding(24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label("内置隔离浏览器尚未启动", systemImage: "macwindow")
            } description: {
                Text("启动实例后，将直接在本客户端内打开独立隔离的浏览器会话，无需弹出外部窗口。")
            } actions: {
                StartStopButton(viewModel: viewModel, profile: profile)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
    }
}
