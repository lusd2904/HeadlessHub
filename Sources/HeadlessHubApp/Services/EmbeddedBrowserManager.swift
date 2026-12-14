import AppKit
import Foundation
import HeadlessHubCore
import Network
import WebKit

@MainActor
final class EmbeddedBrowserTab: Identifiable {
    let id: String
    let webView: WKWebView
    var title: String
    var url: String
    var isLoading: Bool
    var estimatedProgress: Double
    var canGoBack: Bool
    var canGoForward: Bool
    var observations: [NSKeyValueObservation] = []

    init(
        id: String = UUID().uuidString,
        webView: WKWebView,
        title: String = "新标签页",
        url: String = "about:blank",
        isLoading: Bool = false,
        estimatedProgress: Double = 0,
        canGoBack: Bool = false,
        canGoForward: Bool = false
    ) {
        self.id = id
        self.webView = webView
        self.title = title
        self.url = url
        self.isLoading = isLoading
        self.estimatedProgress = estimatedProgress
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
    }

    deinit {
        observations.removeAll()
    }
}

@MainActor
final class EmbeddedBrowserSession {
    let profileID: UUID
    let dataStore: WKWebsiteDataStore
    let dataDirMode: DataDirMode
    var ignoreCertificateErrors: Bool
    var customUserAgent: String?
    var proxyDescription: String?
    var tabs: [EmbeddedBrowserTab] = []
    var activeTabID: String?
    var logs: [InstanceLogEntry] = []
    var startedAt: Date
    var lastError: String?
    var delegate: EmbeddedWebDelegate?

    init(
        profileID: UUID,
        dataStore: WKWebsiteDataStore,
        dataDirMode: DataDirMode,
        ignoreCertificateErrors: Bool,
        customUserAgent: String?,
        proxyDescription: String?,
        startedAt: Date = Date()
    ) {
        self.profileID = profileID
        self.dataStore = dataStore
        self.dataDirMode = dataDirMode
        self.ignoreCertificateErrors = ignoreCertificateErrors
        self.customUserAgent = customUserAgent
        self.proxyDescription = proxyDescription
        self.startedAt = startedAt
    }

    var activeTab: EmbeddedBrowserTab? {
        tabs.first(where: { $0.id == activeTabID }) ?? tabs.first
    }

    func appendLog(_ message: String, stream: LogStream = .system) {
        logs.append(InstanceLogEntry(stream: stream, message: message))
        if logs.count > 500 {
            logs.removeFirst(logs.count - 500)
        }
    }

    func toRuntime() -> BrowserInstanceRuntime {
        let targets = tabs.map { tab in
            CDPTarget(
                id: tab.id,
                type: "page",
                title: tab.title.isEmpty ? "空白标签页" : tab.title,
                url: tab.url.isEmpty ? "about:blank" : tab.url,
                webSocketDebuggerUrl: nil
            )
        }
        let effectiveDir = dataDirMode == .persistent
            ? "WebKit 持久化隔离存储（\(profileID.uuidString)）"
            : "临时内存隔离会话"
        return BrowserInstanceRuntime(
            profileID: profileID,
            status: .running,
            pid: nil,
            debugPort: nil,
            enginePath: BrowserEngine.embeddedWebKitPath,
            effectiveDataDir: effectiveDir,
            launchCommand: [],
            startedAt: startedAt,
            exitCode: nil,
            lastError: lastError,
            versionInfo: nil,
            targets: targets,
            activeTargetID: activeTab?.id,
            metrics: nil,
            logs: logs
        )
    }
}

@MainActor
final class EmbeddedWebDelegate: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    private weak var manager: EmbeddedBrowserManager?
    private let profileID: UUID
    private var downloadNames: [ObjectIdentifier: String] = [:]

    init(manager: EmbeddedBrowserManager, profileID: UUID) {
        self.manager = manager
        self.profileID = profileID
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if manager?.shouldIgnoreCertificateErrors(for: profileID) == true,
           challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        manager?.clearError(for: profileID)
        manager?.syncFromWebView(webView, profileID: profileID)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleNavigationError(error, webView: webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleNavigationError(error, webView: webView)
    }

    private func handleNavigationError(_ error: Error, webView: WKWebView) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return }
        manager?.recordError(error.localizedDescription, for: profileID)
        manager?.syncFromWebView(webView, profileID: profileID)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if navigationResponse.canShowMIMEType { return .allow }
        return .download
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        manager?.openPopupTab(for: profileID, configuration: configuration, sourceWebView: webView)
    }

    func webViewDidClose(_ webView: WKWebView) {
        manager?.closeTab(matching: webView, profileID: profileID)
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = true
        return panel.runModal() == .OK ? panel.urls : nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "确定")
        alert.runModal()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        let alert = NSAlert()
        alert.messageText = prompt
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        guard let downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
            return nil
        }
        let safeName = suggestedFilename.isEmpty ? "download" : (suggestedFilename as NSString).lastPathComponent
        let destination = uniqueFileURL(in: downloadsDir, filename: safeName)
        downloadNames[ObjectIdentifier(download)] = destination.lastPathComponent
        manager?.appendLog("开始下载：\(destination.lastPathComponent)", for: profileID)
        return destination
    }

    func downloadDidFinish(_ download: WKDownload) {
        let name = downloadNames.removeValue(forKey: ObjectIdentifier(download)) ?? "文件"
        manager?.appendLog("下载完成：\(name)（已保存至「下载」文件夹）", for: profileID)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        let name = downloadNames.removeValue(forKey: ObjectIdentifier(download)) ?? "文件"
        manager?.appendLog("下载失败（\(name)）：\(error.localizedDescription)", stream: .stderr, for: profileID)
    }

    private func uniqueFileURL(in directory: URL, filename: String) -> URL {
        let fm = FileManager.default
        let baseURL = directory.appendingPathComponent(filename)
        if !fm.fileExists(atPath: baseURL.path) { return baseURL }
        let stem = baseURL.deletingPathExtension().lastPathComponent
        let ext = baseURL.pathExtension
        for index in 1...999 {
            let candidateName = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return directory.appendingPathComponent("\(UUID().uuidString)-\(filename)")
    }
}

@MainActor
final class EmbeddedBrowserManager {
    private var sessions: [UUID: EmbeddedBrowserSession] = [:]
    var onSessionChange: ((UUID, BrowserInstanceRuntime) -> Void)?

    func hasSession(for profileID: UUID) -> Bool {
        sessions[profileID] != nil
    }

    func runtime(for profileID: UUID) -> BrowserInstanceRuntime? {
        sessions[profileID]?.toRuntime()
    }

    func activeWebView(for profileID: UUID) -> WKWebView? {
        sessions[profileID]?.activeTab?.webView
    }

    func activeTabState(for profileID: UUID) -> (canGoBack: Bool, canGoForward: Bool, isLoading: Bool, progress: Double) {
        guard let tab = sessions[profileID]?.activeTab else {
            return (false, false, false, 0)
        }
        return (tab.canGoBack, tab.canGoForward, tab.isLoading, tab.estimatedProgress)
    }

    @discardableResult
    func start(profile: BrowserProfile) -> BrowserInstanceRuntime {
        if let existing = sessions[profile.id] {
            return existing.toRuntime()
        }
        let dataStore: WKWebsiteDataStore = profile.dataDirMode == .persistent
            ? WKWebsiteDataStore(forIdentifier: profile.id)
            : .nonPersistent()

        let trimmedProxy = profile.proxyServer?.trimmingCharacters(in: .whitespacesAndNewlines)
        let (proxyConfig, proxyWarning) = Self.parseProxyConfiguration(trimmedProxy)
        if let proxyConfig {
            dataStore.proxyConfigurations = [proxyConfig]
        } else {
            dataStore.proxyConfigurations = []
        }

        let trimmedUA = profile.userAgent?.trimmingCharacters(in: .whitespacesAndNewlines)
        let customUA = (trimmedUA?.isEmpty == false) ? trimmedUA : nil

        let session = EmbeddedBrowserSession(
            profileID: profile.id,
            dataStore: dataStore,
            dataDirMode: profile.dataDirMode,
            ignoreCertificateErrors: profile.ignoreCertificateErrors,
            customUserAgent: customUA,
            proxyDescription: trimmedProxy?.isEmpty == false ? trimmedProxy : nil
        )
        let delegate = EmbeddedWebDelegate(manager: self, profileID: profile.id)
        session.delegate = delegate
        session.appendLog("已启动内置原生隔离浏览器（\(profile.dataDirMode == .persistent ? "持久化数据" : "临时会话")）")
        if let proxyConfig {
            _ = proxyConfig
            session.appendLog("已启用独立代理：\(trimmedProxy ?? "")")
        } else if let proxyWarning {
            session.appendLog("代理配置无效（已忽略）：\(proxyWarning)", stream: .stderr)
            session.lastError = "代理配置无效：\(proxyWarning)"
        }
        sessions[profile.id] = session

        let initialAddress = LaunchArgumentsBuilder.normalizedURLString(profile.initialURL) ?? "about:blank"
        let config = makeWebViewConfiguration(dataStore: dataStore)
        let initialFrame = NSRect(x: 0, y: 0, width: max(800, profile.viewport.width), height: max(600, profile.viewport.height))
        let tab = createTabInstance(for: session, configuration: config, frame: initialFrame)
        session.tabs.append(tab)
        session.activeTabID = tab.id

        if let url = URL(string: initialAddress) {
            tab.url = url.absoluteString
            tab.webView.load(URLRequest(url: url))
        }

        let runtime = session.toRuntime()
        onSessionChange?(profile.id, runtime)
        return runtime
    }

    @discardableResult
    func stop(profileID: UUID) -> BrowserInstanceRuntime {
        guard let session = sessions.removeValue(forKey: profileID) else {
            return BrowserInstanceRuntime(profileID: profileID, status: .stopped)
        }
        for tab in session.tabs {
            tab.observations.removeAll()
            tab.webView.stopLoading()
            tab.webView.navigationDelegate = nil
            tab.webView.uiDelegate = nil
            tab.webView.removeFromSuperview()
        }
        session.tabs.removeAll()
        session.delegate = nil
        session.appendLog("内置实例已停止。")
        let stopped = BrowserInstanceRuntime(
            profileID: profileID,
            status: .stopped,
            enginePath: BrowserEngine.embeddedWebKitPath,
            logs: session.logs
        )
        onSessionChange?(profileID, stopped)
        return stopped
    }

    func stopAll() {
        let ids = Array(sessions.keys)
        for id in ids {
            _ = stop(profileID: id)
        }
    }

    func clearWebsiteData(for profileID: UUID) async {
        if let session = sessions[profileID] {
            let types = WKWebsiteDataStore.allWebsiteDataTypes()
            let records = await session.dataStore.dataRecords(ofTypes: types)
            await session.dataStore.removeData(ofTypes: types, for: records)
            session.appendLog("已清空此实例的站点 Cookie、缓存与本地存储。")
            notifyChange(for: profileID)
        } else {
            try? await WKWebsiteDataStore.remove(forIdentifier: profileID)
        }
    }

    func selectTab(_ tabID: String, for profileID: UUID) {
        guard let session = sessions[profileID], session.tabs.contains(where: { $0.id == tabID }) else { return }
        session.activeTabID = tabID
        notifyChange(for: profileID)
    }

    func createTab(for profileID: UUID, url: String? = nil) {
        guard let session = sessions[profileID] else { return }
        let frame = session.activeTab?.webView.bounds ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let config = makeWebViewConfiguration(dataStore: session.dataStore)
        let tab = createTabInstance(for: session, configuration: config, frame: frame)
        session.tabs.append(tab)
        session.activeTabID = tab.id
        let address = LaunchArgumentsBuilder.normalizedURLString(url ?? "about:blank") ?? "about:blank"
        if let targetURL = URL(string: address) {
            tab.url = targetURL.absoluteString
            tab.webView.load(URLRequest(url: targetURL))
        }
        notifyChange(for: profileID)
    }

    func closeTab(_ tabID: String, for profileID: UUID) {
        guard let session = sessions[profileID], let index = session.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let removed = session.tabs.remove(at: index)
        removed.observations.removeAll()
        removed.webView.stopLoading()
        removed.webView.navigationDelegate = nil
        removed.webView.uiDelegate = nil
        removed.webView.removeFromSuperview()
        if session.activeTabID == tabID {
            session.activeTabID = session.tabs.indices.contains(index) ? session.tabs[index].id : session.tabs.last?.id
        }
        if session.tabs.isEmpty {
            createTab(for: profileID, url: "about:blank")
            return
        }
        notifyChange(for: profileID)
    }

    func navigate(_ profileID: UUID, to urlString: String) {
        guard let session = sessions[profileID],
              let address = LaunchArgumentsBuilder.normalizedURLString(urlString),
              let url = URL(string: address) else { return }
        if session.activeTab == nil {
            createTab(for: profileID, url: address)
            return
        }
        session.lastError = nil
        session.activeTab?.webView.load(URLRequest(url: url))
        notifyChange(for: profileID)
    }

    func goBack(_ profileID: UUID) {
        guard let tab = sessions[profileID]?.activeTab, tab.webView.canGoBack else { return }
        tab.webView.goBack()
    }

    func goForward(_ profileID: UUID) {
        guard let tab = sessions[profileID]?.activeTab, tab.webView.canGoForward else { return }
        tab.webView.goForward()
    }

    func reload(_ profileID: UUID) {
        sessions[profileID]?.activeTab?.webView.reload()
    }

    func evaluateJS(_ profileID: UUID, expression: String) async -> (output: String, isError: Bool) {
        guard let webView = sessions[profileID]?.activeTab?.webView else {
            return ("当前实例未运行或没有可用标签页。", true)
        }
        do {
            let value = try await webView.evaluateJavaScript(expression)
            return (Self.formatJSResult(value), false)
        } catch {
            return (error.localizedDescription, true)
        }
    }

    func takeSnapshot(_ profileID: UUID) async -> (image: NSImage, pngData: Data)? {
        guard let webView = sessions[profileID]?.activeTab?.webView else { return nil }
        guard webView.bounds.width >= 20, webView.bounds.height >= 20 else { return nil }
        do {
            let image = try await webView.takeSnapshot(configuration: nil)
            guard let tiff = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff),
                  let pngData = bitmap.representation(using: .png, properties: [:]) else {
                return nil
            }
            return (image, pngData)
        } catch {
            return nil
        }
    }

    func clearLogs(for profileID: UUID) {
        guard let session = sessions[profileID] else { return }
        session.logs.removeAll()
        notifyChange(for: profileID)
    }

    fileprivate func shouldIgnoreCertificateErrors(for profileID: UUID) -> Bool {
        sessions[profileID]?.ignoreCertificateErrors ?? false
    }

    fileprivate func appendLog(_ message: String, stream: LogStream = .system, for profileID: UUID) {
        guard let session = sessions[profileID] else { return }
        session.appendLog(message, stream: stream)
        notifyChange(for: profileID)
    }

    fileprivate func recordError(_ message: String, for profileID: UUID) {
        guard let session = sessions[profileID] else { return }
        session.lastError = message
        session.appendLog("页面加载失败：\(message)", stream: .stderr)
        notifyChange(for: profileID)
    }

    fileprivate func clearError(for profileID: UUID) {
        guard let session = sessions[profileID], session.lastError != nil else { return }
        session.lastError = nil
        notifyChange(for: profileID)
    }

    fileprivate func openPopupTab(for profileID: UUID, configuration: WKWebViewConfiguration, sourceWebView: WKWebView) -> WKWebView? {
        guard let session = sessions[profileID] else { return nil }
        let tab = createTabInstance(for: session, configuration: configuration, frame: sourceWebView.bounds)
        session.tabs.append(tab)
        session.activeTabID = tab.id
        notifyChange(for: profileID)
        return tab.webView
    }

    fileprivate func closeTab(matching webView: WKWebView, profileID: UUID) {
        guard let session = sessions[profileID],
              let tab = session.tabs.first(where: { $0.webView === webView }) else { return }
        closeTab(tab.id, for: profileID)
    }

    fileprivate func syncFromWebView(_ webView: WKWebView, profileID: UUID) {
        guard let session = sessions[profileID],
              let tab = session.tabs.first(where: { $0.webView === webView }) else { return }
        tab.title = webView.title ?? tab.title
        tab.url = webView.url?.absoluteString ?? tab.url
        tab.isLoading = webView.isLoading
        tab.estimatedProgress = webView.estimatedProgress
        tab.canGoBack = webView.canGoBack
        tab.canGoForward = webView.canGoForward
        notifyChange(for: profileID)
    }

    fileprivate func notifyChange(for profileID: UUID) {
        guard let session = sessions[profileID] else { return }
        onSessionChange?(profileID, session.toRuntime())
    }

    private func makeWebViewConfiguration(dataStore: WKWebsiteDataStore) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        let safariVersion = BrowserEngine.installedSafariVersion() ?? "18.3"
        config.applicationNameForUserAgent = "Version/\(safariVersion) Safari/605.1.15"
        return config
    }

    private func createTabInstance(for session: EmbeddedBrowserSession, configuration: WKWebViewConfiguration, frame: NSRect) -> EmbeddedBrowserTab {
        let safeFrame = NSRect(
            x: 0,
            y: 0,
            width: max(320, frame.width),
            height: max(240, frame.height)
        )
        let webView = WKWebView(frame: safeFrame, configuration: configuration)
        webView.isInspectable = true
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        if let ua = session.customUserAgent {
            webView.customUserAgent = ua
        }
        webView.navigationDelegate = session.delegate
        webView.uiDelegate = session.delegate

        let tab = EmbeddedBrowserTab(webView: webView)
        let sessionID = session.profileID
        tab.observations = [
            webView.observe(\.title, options: [.initial, .new]) { [weak self, weak tab] _, _ in
                Task { @MainActor [weak self, weak tab] in
                    guard let self, let tab else { return }
                    let nextTitle = tab.webView.title ?? ""
                    guard nextTitle != tab.title else { return }
                    tab.title = nextTitle
                    self.notifyChange(for: sessionID)
                }
            },
            webView.observe(\.url, options: [.initial, .new]) { [weak self, weak tab] _, _ in
                Task { @MainActor [weak self, weak tab] in
                    guard let self, let tab else { return }
                    let nextURL = tab.webView.url?.absoluteString ?? "about:blank"
                    guard nextURL != tab.url else { return }
                    tab.url = nextURL
                    self.notifyChange(for: sessionID)
                }
            },
            webView.observe(\.isLoading, options: [.initial, .new]) { [weak self, weak tab] _, _ in
                Task { @MainActor [weak self, weak tab] in
                    guard let self, let tab else { return }
                    let loading = tab.webView.isLoading
                    guard loading != tab.isLoading else { return }
                    tab.isLoading = loading
                    self.notifyChange(for: sessionID)
                }
            },
            webView.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self, weak tab] _, _ in
                Task { @MainActor [weak self, weak tab] in
                    guard let self, let tab else { return }
                    let progress = tab.webView.estimatedProgress
                    guard abs(progress - tab.estimatedProgress) >= 0.02 || progress == 1.0 else { return }
                    tab.estimatedProgress = progress
                    self.notifyChange(for: sessionID)
                }
            },
            webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self, weak tab] _, _ in
                Task { @MainActor [weak self, weak tab] in
                    guard let self, let tab else { return }
                    let value = tab.webView.canGoBack
                    guard value != tab.canGoBack else { return }
                    tab.canGoBack = value
                    self.notifyChange(for: sessionID)
                }
            },
            webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self, weak tab] _, _ in
                Task { @MainActor [weak self, weak tab] in
                    guard let self, let tab else { return }
                    let value = tab.webView.canGoForward
                    guard value != tab.canGoForward else { return }
                    tab.canGoForward = value
                    self.notifyChange(for: sessionID)
                }
            }
        ]
        return tab
    }

    static func parseProxyConfiguration(_ raw: String?) -> (ProxyConfiguration?, String?) {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return (nil, nil)
        }
        let normalized = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
        guard let components = URLComponents(string: normalized),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty,
              let portInt = components.port, (1...65535).contains(portInt),
              let nwPort = NWEndpoint.Port(rawValue: UInt16(portInt)) else {
            return (nil, "格式应为 http://127.0.0.1:7890 或 socks5://127.0.0.1:1080")
        }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: nwPort)
        let baseProxy: ProxyConfiguration
        switch scheme {
        case "http", "https":
            baseProxy = ProxyConfiguration(httpCONNECTProxy: endpoint)
        case "socks", "socks5", "socks5h":
            baseProxy = ProxyConfiguration(socksv5Proxy: endpoint)
        default:
            return (nil, "不支持的代理协议：\(scheme)")
        }
        if let user = components.user, !user.isEmpty {
            baseProxy.applyCredential(username: user, password: components.password ?? "")
        }
        return (baseProxy, nil)
    }

    private static func formatJSResult(_ value: Any?) -> String {
        guard let value else { return "undefined" }
        if value is NSNull { return "null" }
        if let string = value as? String { return string }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "true" : "false"
            }
            return number.stringValue
        }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return String(describing: value)
    }
}
