import AppKit
import HeadlessHubCore
import SwiftUI
import WebKit

@MainActor
struct EmbeddedWebViewContainer: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> HostView {
        let host = HostView()
        host.attach(webView)
        return host
    }

    func updateNSView(_ nsView: HostView, context: Context) {
        nsView.attach(webView)
    }

    static func dismantleNSView(_ nsView: HostView, coordinator: ()) {
        for subview in nsView.subviews {
            subview.removeFromSuperview()
        }
    }

    @MainActor
    final class HostView: NSView {
        func attach(_ target: WKWebView) {
            if target.superview === self {
                if target.frame != bounds {
                    target.frame = bounds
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
            addSubview(target)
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

    var body: some View {
        let runtime = viewModel.runtime(profile.id)
        let isRunning = runtime.status == .running
        let isSuspended = runtime.status == .suspended
        let _ = viewModel.embeddedNavRevision
        if isRunning, let webView = viewModel.embeddedBrowserManager.activeWebView(for: profile.id) {
            EmbeddedWebViewContainer(webView: webView)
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
                    Text("已保存当前 \(viewModel.pageTargets(profile.id).count) 个标签页、浏览历史与会话登录态，内存已释放。")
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
