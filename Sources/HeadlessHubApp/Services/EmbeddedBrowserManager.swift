import AppKit
import Foundation
import HeadlessHubCore
import Network
import WebKit

@MainActor
final class EmbeddedBrowserTab: Identifiable {
    let id: String
    let openerTabID: String?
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
        openerTabID: String? = nil,
        webView: WKWebView,
        title: String = "新标签页",
        url: String = "about:blank",
        isLoading: Bool = false,
        estimatedProgress: Double = 0,
        canGoBack: Bool = false,
        canGoForward: Bool = false
    ) {
        self.id = id
        self.openerTabID = openerTabID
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

struct EmbeddedSessionCapture: Sendable {
    var tabs: [SavedTabSnapshot]
    var activeTabID: String?
    var interactionStates: [String: Data]
    var sessionCookies: [SavedCookieSnapshot]
    var previewPNG: Data?
}

@MainActor
private final class ActiveEmbeddedDownload {
    let download: WKDownload
    let profileID: UUID
    var item: DownloadItem
    var observations: [NSKeyValueObservation] = []

    init(download: WKDownload, profileID: UUID, item: DownloadItem) {
        self.download = download
        self.profileID = profileID
        self.item = item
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

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        if navigationAction.shouldPerformDownload {
            return (.download, preferences)
        }
        if navigationAction.navigationType == .linkActivated,
           navigationAction.modifierFlags.contains(.command),
           navigationAction.targetFrame?.isMainFrame == true,
           let url = navigationAction.request.url,
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            manager?.openLinkInNewTab(
                for: profileID,
                url: url,
                after: webView,
                activate: navigationAction.modifierFlags.contains(.shift)
            )
            return (.cancel, preferences)
        }
        return (.allow, preferences)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
        manager?.registerDownload(download, for: profileID)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if navigationResponse.canShowMIMEType { return .allow }
        return .download
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
        manager?.registerDownload(download, for: profileID)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        manager?.openPopupTab(
            for: profileID,
            configuration: configuration,
            sourceWebView: webView,
            initialURL: navigationAction.request.url
        )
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
        guard let manager else { return nil }
        let directory = manager.downloadDirectory(for: profileID)
        let destination = DownloadPathHelper.uniqueDestinationURL(in: directory, suggestedFilename: suggestedFilename)
        manager.beginDownload(download, destination: destination, response: response, for: profileID)
        return destination
    }

    func downloadDidFinish(_ download: WKDownload) {
        manager?.finishDownload(download)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        manager?.failDownload(download, error: error)
    }
}

@MainActor
final class EmbeddedBrowserManager {
    private var sessions: [UUID: EmbeddedBrowserSession] = [:]
    private var activeDownloads: [ObjectIdentifier: ActiveEmbeddedDownload] = [:]
    private var downloadIDMap: [String: ObjectIdentifier] = [:]
    var onSessionChange: ((UUID, BrowserInstanceRuntime) -> Void)?
    var downloadDirectoryProvider: ((UUID) -> URL)?
    var profileNameProvider: ((UUID) -> String)?
    var onDownloadUpdate: ((DownloadItem) -> Void)?

    func hasSession(for profileID: UUID) -> Bool {
        sessions[profileID] != nil
    }

    func activeSessionProfileIDs() -> [UUID] {
        Array(sessions.keys)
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

    func isTabLoading(_ tabID: String, for profileID: UUID) -> Bool {
        sessions[profileID]?.tabs.first(where: { $0.id == tabID })?.isLoading ?? false
    }

    @discardableResult
    func start(profile: BrowserProfile) -> BrowserInstanceRuntime {
        if let existing = sessions[profile.id] {
            return existing.toRuntime()
        }
        let session = createSession(for: profile, logMessage: "已启动内置原生隔离浏览器（\(profile.dataDirMode == .persistent ? "持久化数据" : "临时会话")）")
        sessions[profile.id] = session

        let initialAddress = LaunchArgumentsBuilder.normalizedURLString(profile.initialURL) ?? "https://hark.com"
        let config = makeWebViewConfiguration(dataStore: session.dataStore)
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
    func startRestored(
        profile: BrowserProfile,
        snapshot: SuspendedInstanceSnapshot,
        interactionStates: [String: Data],
        sessionCookies: [SavedCookieSnapshot]
    ) async -> BrowserInstanceRuntime {
        if let existing = sessions[profile.id] {
            return existing.toRuntime()
        }
        let session = createSession(for: profile, logMessage: "正在从挂起快照恢复内置浏览器…")
        if profile.dataDirMode == .persistent && !sessionCookies.isEmpty {
            let cookieStore = session.dataStore.httpCookieStore
            for saved in sessionCookies {
                if let cookie = saved.toHTTPCookie() {
                    await cookieStore.setCookie(cookie)
                }
            }
            session.appendLog("已还原 \(sessionCookies.count) 条会话 Cookie。")
        }

        sessions[profile.id] = session
        let config = makeWebViewConfiguration(dataStore: session.dataStore)
        let initialFrame = NSRect(x: 0, y: 0, width: max(800, profile.viewport.width), height: max(600, profile.viewport.height))

        let fallbackURL = TabNavigationHelper.normalizedHomeURL(for: profile.initialURL)
        let savedTabs = snapshot.tabs.isEmpty
            ? [SavedTabSnapshot(id: UUID().uuidString, title: "新标签页", url: fallbackURL)]
            : snapshot.tabs

        for savedTab in savedTabs {
            let tab = createTabInstance(id: savedTab.id, for: session, configuration: config, frame: initialFrame)
            let normalizedHost = TabNavigationHelper.normalizedHost(for: savedTab.url)
            tab.title = savedTab.title.isEmpty ? (normalizedHost.isEmpty ? "新标签页" : normalizedHost) : savedTab.title
            tab.url = savedTab.url
            if let stateData = interactionStates[savedTab.id] {
                tab.webView.interactionState = stateData
            }
            if tab.webView.url == nil,
               let normalized = LaunchArgumentsBuilder.normalizedURLString(savedTab.url),
               let url = URL(string: normalized) {
                tab.webView.load(URLRequest(url: url))
            }
            session.tabs.append(tab)
        }

        if let activeID = snapshot.activeTabID, session.tabs.contains(where: { $0.id == activeID }) {
            session.activeTabID = activeID
        } else {
            session.activeTabID = session.tabs.first?.id
        }
        session.appendLog("已从挂起快照恢复 \(session.tabs.count) 个标签页。")
        let runtime = session.toRuntime()
        onSessionChange?(profile.id, runtime)
        return runtime
    }

    func captureState(for profileID: UUID, includePreview: Bool, includeCookies: Bool) async -> EmbeddedSessionCapture? {
        guard let session = sessions[profileID] else { return nil }
        var tabs: [SavedTabSnapshot] = []
        var interactionStates: [String: Data] = [:]
        for tab in session.tabs {
            let currentURL = tab.webView.url?.absoluteString ?? tab.url
            let rawTitle = tab.webView.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let currentTitle = rawTitle.isEmpty ? tab.title : rawTitle
            let stateFile = "tab-\(tab.id).state"
            if let data = tab.webView.interactionState as? Data, !data.isEmpty {
                interactionStates[tab.id] = data
                tabs.append(SavedTabSnapshot(id: tab.id, title: currentTitle, url: currentURL, interactionStateFile: stateFile))
            } else {
                tabs.append(SavedTabSnapshot(id: tab.id, title: currentTitle, url: currentURL, interactionStateFile: nil))
            }
        }
        var sessionCookies: [SavedCookieSnapshot] = []
        if includeCookies && session.dataDirMode == .persistent {
            let allCookies = await session.dataStore.httpCookieStore.allCookies()
            sessionCookies = allCookies.filter(\.isSessionOnly).map(SavedCookieSnapshot.init(cookie:))
        }
        let previewPNG = includePreview ? await takeSnapshot(profileID)?.pngData : nil
        return EmbeddedSessionCapture(
            tabs: tabs,
            activeTabID: session.activeTabID ?? tabs.first?.id,
            interactionStates: interactionStates,
            sessionCookies: sessionCookies,
            previewPNG: previewPNG
        )
    }

    private func createSession(for profile: BrowserProfile, logMessage: String) -> EmbeddedBrowserSession {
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
        session.delegate = EmbeddedWebDelegate(manager: self, profileID: profile.id)
        session.appendLog(logMessage)
        if let proxyConfig {
            _ = proxyConfig
            session.appendLog("已启用独立代理：\(trimmedProxy ?? "")")
        } else if let proxyWarning {
            session.appendLog("代理配置无效（已忽略）：\(proxyWarning)", stream: .stderr)
            session.lastError = "代理配置无效：\(proxyWarning)"
        }
        return session
    }

    func cancelDownload(id: String) {
        guard let key = downloadIDMap[id], let record = activeDownloads[key] else { return }
        record.download.cancel { _ in }
        record.observations.removeAll()
        activeDownloads.removeValue(forKey: key)
        downloadIDMap.removeValue(forKey: id)
        var updated = record.item
        updated.status = .canceled
        updated.completedAt = Date()
        onDownloadUpdate?(updated)
    }

    fileprivate func downloadDirectory(for profileID: UUID) -> URL {
        if let provided = downloadDirectoryProvider?(profileID) {
            return provided
        }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    }

    fileprivate func registerDownload(_ download: WKDownload, for profileID: UUID) {
        let key = ObjectIdentifier(download)
        guard activeDownloads[key] == nil else { return }
        let downloadID = UUID().uuidString
        let profileName = profileNameProvider?(profileID) ?? "内置浏览器"
        let item = DownloadItem(
            id: downloadID,
            profileID: profileID,
            profileName: profileName,
            sourceKind: .embeddedWebKit,
            filename: "准备下载…",
            sourceURL: download.originalRequest?.url?.absoluteString,
            status: .inProgress
        )
        let record = ActiveEmbeddedDownload(download: download, profileID: profileID, item: item)
        let progress = download.progress
        let completedObs = progress.observe(\.completedUnitCount, options: [.new]) { [weak self, weak download] _, _ in
            Task { @MainActor [weak self, weak download] in
                guard let self, let download else { return }
                self.syncDownloadProgress(download)
            }
        }
        let totalObs = progress.observe(\.totalUnitCount, options: [.new]) { [weak self, weak download] _, _ in
            Task { @MainActor [weak self, weak download] in
                guard let self, let download else { return }
                self.syncDownloadProgress(download)
            }
        }
        record.observations = [completedObs, totalObs]
        activeDownloads[key] = record
        downloadIDMap[downloadID] = key
        onDownloadUpdate?(item)
    }

    fileprivate func beginDownload(_ download: WKDownload, destination: URL, response: URLResponse, for profileID: UUID) {
        let key = ObjectIdentifier(download)
        if activeDownloads[key] == nil {
            registerDownload(download, for: profileID)
        }
        guard let record = activeDownloads[key] else { return }
        record.item.filename = destination.lastPathComponent
        record.item.destinationPath = destination.path
        if record.item.sourceURL == nil {
            record.item.sourceURL = response.url?.absoluteString
        }
        if response.expectedContentLength > 0 {
            record.item.totalBytes = response.expectedContentLength
        }
        appendLog("开始下载：\(destination.lastPathComponent) -> \(destination.path)", for: profileID)
        onDownloadUpdate?(record.item)
    }

    private func syncDownloadProgress(_ download: WKDownload) {
        let key = ObjectIdentifier(download)
        guard let record = activeDownloads[key] else { return }
        let completed = download.progress.completedUnitCount
        let total = download.progress.totalUnitCount
        if completed >= 0 { record.item.receivedBytes = completed }
        if total > 0 { record.item.totalBytes = total }
        onDownloadUpdate?(record.item)
    }

    fileprivate func finishDownload(_ download: WKDownload) {
        let key = ObjectIdentifier(download)
        guard let record = activeDownloads.removeValue(forKey: key) else { return }
        downloadIDMap.removeValue(forKey: record.item.id)
        record.observations.removeAll()
        var item = record.item
        item.status = .completed
        item.completedAt = Date()
        if let path = item.destinationPath,
           let attrs = try? FileManager.default.attributesOfItem(atPath: path),
           let size = attrs[.size] as? Int64 {
            item.receivedBytes = size
            if item.totalBytes <= 0 { item.totalBytes = size }
        }
        onDownloadUpdate?(item)
        appendLog("下载完成：\(item.filename)（已保存至 \(item.destinationPath ?? "本地文件夹")）", for: record.profileID)
    }

    fileprivate func failDownload(_ download: WKDownload, error: Error) {
        let key = ObjectIdentifier(download)
        guard let record = activeDownloads.removeValue(forKey: key) else { return }
        downloadIDMap.removeValue(forKey: record.item.id)
        record.observations.removeAll()
        let nsError = error as NSError
        let isCanceled = nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
        var item = record.item
        item.status = isCanceled ? .canceled : .failed
        item.errorMessage = isCanceled ? nil : error.localizedDescription
        item.completedAt = Date()
        onDownloadUpdate?(item)
        if isCanceled {
            appendLog("已取消下载：\(item.filename)", for: record.profileID)
        } else {
            appendLog("下载失败（\(item.filename)）：\(error.localizedDescription)", stream: .stderr, for: record.profileID)
        }
    }

    @discardableResult
    func stop(profileID: UUID) -> BrowserInstanceRuntime {
        let matchingDownloads = activeDownloads.values.filter { $0.profileID == profileID }.map(\.item.id)
        for downloadID in matchingDownloads {
            cancelDownload(id: downloadID)
        }
        guard let session = sessions.removeValue(forKey: profileID) else {
            return BrowserInstanceRuntime(profileID: profileID, status: .stopped)
        }
        for tab in session.tabs {
            cleanupClosedTab(tab)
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

    func createTab(
        for profileID: UUID,
        url: String? = nil,
        after sourceWebView: WKWebView? = nil,
        activate: Bool = true
    ) {
        guard let session = sessions[profileID] else { return }
        let frame = session.activeTab?.webView.bounds ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let config = makeWebViewConfiguration(dataStore: session.dataStore)
        let openerTab = sourceWebView.flatMap { source in session.tabs.first(where: { $0.webView === source }) }
        let tab = createTabInstance(
            for: session,
            configuration: config,
            frame: frame,
            openerTabID: openerTab?.id
        )
        if let openerTab, let openerIndex = session.tabs.firstIndex(where: { $0.id == openerTab.id }) {
            session.tabs.insert(tab, at: openerIndex + 1)
        } else {
            session.tabs.append(tab)
        }
        if activate || session.activeTabID == nil {
            session.activeTabID = tab.id
        }
        let address = LaunchArgumentsBuilder.normalizedURLString(url ?? "https://hark.com") ?? "https://hark.com"
        let hostTitle = TabNavigationHelper.normalizedHost(for: address)
        if !hostTitle.isEmpty {
            tab.title = hostTitle
        }
        if let targetURL = URL(string: address) {
            tab.url = targetURL.absoluteString
            tab.webView.load(URLRequest(url: targetURL))
        }
        notifyChange(for: profileID)
    }

    func closeTab(_ tabID: String, for profileID: UUID, fallbackURL: String = "https://hark.com") {
        guard let session = sessions[profileID] else { return }
        if session.tabs.count <= 1 {
            navigate(profileID, to: fallbackURL)
            return
        }
        guard let index = session.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let removed = session.tabs.remove(at: index)
        cleanupClosedTab(removed)
        if session.activeTabID == tabID {
            if let openerID = removed.openerTabID,
               session.tabs.contains(where: { $0.id == openerID }) {
                session.activeTabID = openerID
            } else {
                let nextIndex = max(0, min(index - 1, session.tabs.count - 1))
                session.activeTabID = session.tabs[nextIndex].id
            }
        }
        notifyChange(for: profileID)
    }

    func closeOtherTabs(keeping tabID: String, for profileID: UUID) {
        guard let session = sessions[profileID],
              let kept = session.tabs.first(where: { $0.id == tabID }) else { return }
        for tab in session.tabs where tab.id != tabID {
            cleanupClosedTab(tab)
        }
        session.tabs = [kept]
        session.activeTabID = kept.id
        notifyChange(for: profileID)
    }

    private func cleanupClosedTab(_ tab: EmbeddedBrowserTab) {
        tab.observations.removeAll()
        tab.webView.stopLoading()
        tab.webView.navigationDelegate = nil
        tab.webView.uiDelegate = nil
        tab.webView.removeFromSuperview()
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

    fileprivate func openLinkInNewTab(for profileID: UUID, url: URL, after sourceWebView: WKWebView, activate: Bool) {
        createTab(for: profileID, url: url.absoluteString, after: sourceWebView, activate: activate)
    }

    fileprivate func openPopupTab(
        for profileID: UUID,
        configuration: WKWebViewConfiguration,
        sourceWebView: WKWebView,
        initialURL: URL?
    ) -> WKWebView? {
        guard let session = sessions[profileID] else { return nil }
        let openerTab = session.tabs.first(where: { $0.webView === sourceWebView })
        let tab = createTabInstance(
            for: session,
            configuration: configuration,
            frame: sourceWebView.bounds,
            openerTabID: openerTab?.id
        )
        if let openerTab, let openerIndex = session.tabs.firstIndex(where: { $0.id == openerTab.id }) {
            session.tabs.insert(tab, at: openerIndex + 1)
        } else {
            session.tabs.append(tab)
        }
        if let initialURL {
            let address = initialURL.absoluteString
            tab.url = address
            let hostTitle = TabNavigationHelper.normalizedHost(for: address)
            if !hostTitle.isEmpty {
                tab.title = hostTitle
            }
        }
        session.activeTabID = tab.id
        notifyChange(for: profileID)
        return tab.webView
    }

    fileprivate func closeTab(matching webView: WKWebView, profileID: UUID) {
        guard let session = sessions[profileID],
              session.tabs.count > 1,
              let tab = session.tabs.first(where: { $0.webView === webView }) else { return }
        closeTab(tab.id, for: profileID)
    }

    fileprivate func syncFromWebView(_ webView: WKWebView, profileID: UUID) {
        guard let session = sessions[profileID],
              let tab = session.tabs.first(where: { $0.webView === webView }) else { return }
        if let nextURL = webView.url?.absoluteString, !nextURL.isEmpty {
            tab.url = nextURL
        }
        let trimmedTitle = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedTitle.isEmpty {
            tab.title = trimmedTitle
        } else if tab.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let host = TabNavigationHelper.normalizedHost(for: tab.url)
            if !host.isEmpty {
                tab.title = host
            }
        }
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

    private func createTabInstance(
        id: String = UUID().uuidString,
        for session: EmbeddedBrowserSession,
        configuration: WKWebViewConfiguration,
        frame: NSRect,
        openerTabID: String? = nil
    ) -> EmbeddedBrowserTab {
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

        let tab = EmbeddedBrowserTab(id: id, openerTabID: openerTabID, webView: webView)
        let sessionID = session.profileID
        tab.observations = [
            webView.observe(\.title, options: [.initial, .new]) { [weak self, weak tab] _, _ in
                Task { @MainActor [weak self, weak tab] in
                    guard let self, let tab else { return }
                    let nextTitle = (tab.webView.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !nextTitle.isEmpty, nextTitle != tab.title else { return }
                    tab.title = nextTitle
                    self.notifyChange(for: sessionID)
                }
            },
            webView.observe(\.url, options: [.initial, .new]) { [weak self, weak tab] _, _ in
                Task { @MainActor [weak self, weak tab] in
                    guard let self, let tab else { return }
                    guard let nextURL = tab.webView.url?.absoluteString,
                          !nextURL.isEmpty,
                          nextURL != tab.url else { return }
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
