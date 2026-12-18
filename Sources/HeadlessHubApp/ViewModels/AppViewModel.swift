import AppKit
import Foundation
import HeadlessHubCore
import Observation
import UniformTypeIdentifiers

enum WorkspaceSelection: Hashable {
    case overview
    case docker
    case instance(UUID)
}

enum InstanceFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case running = "运行中"
    case stopped = "已停止"
    var id: Self { self }
}

struct ConsoleRecord: Identifiable {
    let id = UUID()
    let timestamp = Date()
    let expression: String
    let output: String
    let isError: Bool
}

@MainActor
@Observable
final class AppViewModel {
    var profiles: [BrowserProfile] = []
    var settings = AppSettings()
    var engines: [BrowserEngine] = []
    var runtimes: [UUID: BrowserInstanceRuntime] = [:]
    var screenshots: [UUID: NSImage] = [:]
    var screenshotData: [UUID: Data] = [:]
    var screenshotViewports: [UUID: ViewportSize] = [:]
    var consoleHistory: [UUID: [ConsoleRecord]] = [:]
    var canvasRefreshIntervals: [UUID: Double] = [:]
    var overviewAutoRefresh = true
    var selection: WorkspaceSelection? = .overview
    var searchText = ""
    var statusFilter: InstanceFilter = .all
    var focusSearchRequest = UUID()
    var editorProfile: BrowserProfile?
    var showsBatchCreate = false
    var pendingDeletion: BrowserProfile?
    var errorMessage: String?
    var isLoading = false
    var isDetectingEngines = false
    var showsInspectorPanels = false
    var busyIDs: Set<UUID> = []
    var suspendingIDs: Set<UUID> = []
    var navigatingIDs: Set<UUID> = []
    var pinnedViewports: [UUID: ViewportSize] = [:]
    var targetStreamFPS: Int = 60
    var liveFPS: [UUID: Int] = [:]
    var overviewLiveGrid = false
    var embeddedNavRevision = 0
    var downloads: [DownloadItem] = []
    var showsDownloadsPopover = false
    var showsSettingsPopover = false
    var settingsPopoverTab: Int = 0
    var suspendedSnapshots: [UUID: SuspendedInstanceSnapshot] = [:]
    var isSidebarCollapsed = false
    var sidebarWidth = SidebarLayoutMetrics.defaultExpandedWidth
    @ObservationIgnored let embeddedBrowserManager = EmbeddedBrowserManager()
    var dockerBaseURL = "http://127.0.0.1:18787" {
        didSet {
            guard oldValue != dockerBaseURL else { return }
            dockerHealth = nil
            dockerInstances = []
            dockerScreenshots = [:]
            dockerScreenshotViewports = [:]
            dockerError = nil
        }
    }
    var dockerHealth: DockerHealthInfo?
    var dockerInstances: [DockerBrowserInstance] = []
    var dockerError: String?
    var dockerBusy = false
    var dockerScreenshots: [String: NSImage] = [:]
    var dockerScreenshotViewports: [String: ViewportSize] = [:]

    @ObservationIgnored private let engineDetector: any EngineDetecting
    @ObservationIgnored private let profileStore: any ProfileStoring
    @ObservationIgnored let processManager: any BrowserProcessManaging
    @ObservationIgnored private let cdpClient: any CDPClientProtocol
    @ObservationIgnored private var didInitialize = false
    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    @ObservationIgnored private var pollingTask: Task<Void, Never>?
    @ObservationIgnored private var capturingIDs: Set<UUID> = []
    @ObservationIgnored private var pendingCaptureErrors: [UUID: Bool] = [:]
    @ObservationIgnored private var lastScreenshotDates: [UUID: Date] = [:]
    @ObservationIgnored private var appliedViewports: [UUID: [String: ViewportSize]] = [:]
    @ObservationIgnored private var liveCanvasViewports: [UUID: ViewportSize] = [:]
    @ObservationIgnored private var postNavigateTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var activeStreamProfileID: UUID?
    @ObservationIgnored private var activeStreamTargetID: String?
    @ObservationIgnored private var activeStream: CDPPageStream?
    @ObservationIgnored private var streamConsumeTask: Task<Void, Never>?
    @ObservationIgnored private var interactionQueue: Task<Void, Never>?
    @ObservationIgnored var liveFrameRenderer: (@MainActor (UUID, CGImage, ViewportSize) -> Void)?
    @ObservationIgnored private let dockerClient = DockerBridgeClient()
    @ObservationIgnored private var dockerCapturingIDs: Set<String> = []
    @ObservationIgnored private var cdpDownloadMonitors: [UUID: CDPDownloadMonitor] = [:]
    @ObservationIgnored private var lastCheckpointDate = Date.distantPast
    @ObservationIgnored private var isTerminating = false

    private static let sidebarCollapsedKey = "ghostdeck.sidebar.collapsed"
    private static let sidebarWidthKey = "ghostdeck.sidebar.width"
    private static let themeSkinKey = "ghostdeck.theme.skin"
    private static let themeAppearanceKey = "ghostdeck.theme.appearance"
    private static let themeCustomHexKey = "ghostdeck.theme.customHex"

    init(engineDetector: any EngineDetecting, profileStore: any ProfileStoring, processManager: any BrowserProcessManaging, cdpClient: any CDPClientProtocol) {
        self.engineDetector = engineDetector
        self.profileStore = profileStore
        self.processManager = processManager
        self.cdpClient = cdpClient
        let defaults = UserDefaults.standard
        if let rawSkin = defaults.string(forKey: Self.themeSkinKey),
           let skin = AppSkin(rawValue: rawSkin) {
            self.settings.skin = skin
        }
        if let rawAppearance = defaults.string(forKey: Self.themeAppearanceKey),
           let mode = AppAppearanceMode(rawValue: rawAppearance) {
            self.settings.appearanceMode = mode
        }
        if let normalizedHex = SkinHexColor.normalizedHex(defaults.string(forKey: Self.themeCustomHexKey)) {
            self.settings.customSkinHex = normalizedHex
        }
        self.isSidebarCollapsed = defaults.bool(forKey: Self.sidebarCollapsedKey)
        if defaults.object(forKey: Self.sidebarWidthKey) != nil {
            let savedWidth = defaults.double(forKey: Self.sidebarWidthKey)
            self.sidebarWidth = min(
                max(savedWidth, SidebarLayoutMetrics.minExpandedWidth),
                SidebarLayoutMetrics.maxExpandedWidth
            )
        } else {
            self.sidebarWidth = SidebarLayoutMetrics.defaultExpandedWidth
        }
        self.embeddedBrowserManager.onSessionChange = { [weak self] profileID, runtime in
            guard let self else { return }
            self.runtimes[profileID] = runtime
            self.embeddedNavRevision += 1
        }
        self.embeddedBrowserManager.downloadDirectoryProvider = { [weak self] profileID in
            self?.resolveDownloadDirectory(for: profileID)
                ?? URL(fileURLWithPath: AppSettings.defaultDownloadDirectory(), isDirectory: true)
        }
        self.embeddedBrowserManager.profileNameProvider = { [weak self] profileID in
            self?.profile(profileID)?.name ?? "内置浏览器"
        }
        self.embeddedBrowserManager.onDownloadUpdate = { [weak self] item in
            self?.upsertDownload(item)
        }
    }

    var runningCount: Int { runtimes.values.filter { $0.status == .running }.count }
    var suspendedCount: Int { runtimes.values.filter { $0.status == .suspended }.count }
    var activeDownloadCount: Int { downloads.filter { $0.status == .inProgress }.count }
    var totalMemoryMB: Double { runtimes.values.filter { $0.status == .running }.reduce(0) { $0 + ($1.metrics?.memoryMB ?? 0) } }
    var filteredProfiles: [BrowserProfile] {
        profiles.filter { profile in
            let matchesSearch = searchText.isEmpty || [profile.name, profile.group, profile.initialURL].contains { $0.localizedCaseInsensitiveContains(searchText) }
            let status = runtime(profile.id).status
            let matchesStatus = statusFilter == .all || (statusFilter == .running && status == .running) || (statusFilter == .stopped && !status.isActive)
            return matchesSearch && matchesStatus
        }
    }
    var selectedID: UUID? {
        if case let .instance(id) = selection { return id }
        return nil
    }

    func runtime(_ id: UUID) -> BrowserInstanceRuntime { runtimes[id] ?? BrowserInstanceRuntime(profileID: id) }
    func profile(_ id: UUID) -> BrowserProfile? { profiles.first { $0.id == id } }
    func engine(for profile: BrowserProfile) -> BrowserEngine? {
        if let path = profile.enginePath ?? settings.defaultEnginePath {
            return engines.first { $0.executablePath == path && $0.isAvailable }
        }
        return engines.first { $0.isAvailable }
    }
    func isEmbedded(_ profile: BrowserProfile) -> Bool {
        engine(for: profile)?.isEmbedded == true
    }
    func isEmbedded(_ id: UUID) -> Bool {
        if embeddedBrowserManager.hasSession(for: id) { return true }
        return profile(id).map(isEmbedded) ?? false
    }
    func embeddedTabState(_ id: UUID) -> (canGoBack: Bool, canGoForward: Bool, isLoading: Bool, progress: Double) {
        _ = embeddedNavRevision
        return embeddedBrowserManager.activeTabState(for: id)
    }
    func isEmbeddedTabLoading(_ tabID: String, for id: UUID) -> Bool {
        _ = embeddedNavRevision
        return embeddedBrowserManager.isTabLoading(tabID, for: id)
    }
    func pageTargets(_ id: UUID) -> [CDPTarget] { runtime(id).targets.filter { $0.type == "page" } }
    func activeTarget(_ id: UUID) -> CDPTarget? {
        let current = runtime(id)
        return pageTargets(id).first { $0.id == current.activeTargetID } ?? pageTargets(id).first
    }
    func endpoint(_ id: UUID) -> String { runtime(id).debugPort.map { "http://127.0.0.1:\($0)" } ?? "" }
    func playwrightCode(_ id: UUID) -> String { "const browser = await chromium.connectOverCDP(" + quotedJS(endpoint(id)) + ");" }
    func puppeteerCode(_ id: UUID) -> String { "const browser = await puppeteer.connect({ browserURL: " + quotedJS(endpoint(id)) + " });" }
    private func quotedJS(_ value: String) -> String {
        guard let data = try? JSONEncoder().encode(value), let encoded = String(data: data, encoding: .utf8) else { return "\"\"" }
        return encoded
    }

    func initialize() async {
        guard !didInitialize else { return }
        didInitialize = true
        Task { [weak self] in await self?.refreshDocker(silently: true) }
        isLoading = true
        defer { isLoading = false }
        do {
            settings = try profileStore.loadSettings()
            syncThemeDefaults(from: settings)
            applySystemAppearance(settings.appearanceMode)
        } catch {
            report(error)
        }
        do { profiles = try profileStore.loadProfiles() } catch { report(error) }
        updatesTask = Task { [weak self, processManager] in
            let stream = await processManager.runtimeUpdates()
            for await runtime in stream {
                guard !Task.isCancelled, let self else { break }
                if self.embeddedBrowserManager.hasSession(for: runtime.profileID) {
                    continue
                }
                if runtime.status == .stopped && (self.suspendingIDs.contains(runtime.profileID) || self.runtimes[runtime.profileID]?.status == .suspended) {
                    continue
                }
                self.runtimes[runtime.profileID] = runtime
                if runtime.status != .running {
                    self.screenshots[runtime.profileID] = nil
                    self.screenshotData[runtime.profileID] = nil
                    self.screenshotViewports[runtime.profileID] = nil
                    self.appliedViewports[runtime.profileID] = nil
                    Task { [weak self] in await self?.closeCDPDownloadMonitor(for: runtime.profileID) }
                }
            }
        }
        await detectEngines()
        if settings.restoreSessionOnLaunch {
            await restoreWorkspaceSessionOnLaunch()
        }
        pollingTask = Task { [weak self] in
            var lastMetrics = Date.distantPast
            var lastDockerCheck = Date()
            var lastTargetSync = Date.distantPast
            while !Task.isCancelled {
                guard let self else { break }
                let now = Date()
                if now.timeIntervalSince(lastMetrics) >= max(1, self.settings.autoRefreshIntervalSeconds) {
                    await self.processManager.refreshAllMetrics()
                    lastMetrics = now
                }
                if !self.isTerminating && now.timeIntervalSince(self.lastCheckpointDate) >= 15 {
                    self.lastCheckpointDate = now
                    await self.checkpointWorkspaceSession(includeScreenshots: false, includeCookies: true)
                }
                if !self.dockerBusy && self.selection != .docker && now.timeIntervalSince(lastDockerCheck) >= 10 {
                    lastDockerCheck = now
                    await self.refreshDocker(silently: true)
                }
                if let streamID = self.activeStreamProfileID,
                   self.runtime(streamID).status == .running,
                   now.timeIntervalSince(lastTargetSync) >= 2.0 {
                    lastTargetSync = now
                    try? await self.refreshTargets(streamID)
                }
                for profile in self.profiles where self.runtime(profile.id).status == .running {
                    if self.embeddedBrowserManager.hasSession(for: profile.id) {
                        if self.selection == .overview && self.overviewAutoRefresh && !self.overviewLiveGrid,
                           now.timeIntervalSince(self.lastScreenshotDates[profile.id] ?? .distantPast) >= max(1, self.settings.autoRefreshIntervalSeconds) {
                            await self.capture(profile.id, reportErrors: false)
                        }
                        continue
                    }
                    if self.activeStreamProfileID == profile.id { continue }
                    let interval: Double
                    if self.selectedID == profile.id {
                        interval = self.canvasRefreshIntervals[profile.id] ?? 3
                    } else if self.selection == .overview && self.overviewAutoRefresh {
                        interval = max(1, self.settings.autoRefreshIntervalSeconds)
                    } else { interval = 0 }
                    if interval > 0, now.timeIntervalSince(self.lastScreenshotDates[profile.id] ?? .distantPast) >= interval {
                        await self.capture(profile.id, reportErrors: false)
                    }
                }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { break }
            }
        }
    }

    func detectEngines() async {
        guard !isDetectingEngines else { return }
        isDetectingEngines = true
        engines = await engineDetector.detectEngines(customPaths: settings.customEnginePaths)
        isDetectingEngines = false
    }
    func newProfile() {
        editorProfile = BrowserProfile(
            enginePath: settings.defaultEnginePath,
            initialURL: "https://hark.com",
            headless: settings.defaultHeadlessMode,
            disableGPU: !settings.enableGPUAcceleration
        )
    }
    @discardableResult
    func saveProfile(_ profile: BrowserProfile, selectAfterSave: Bool = true) -> Bool {
        do {
            try validate(profile)
            var updated = profile
            updated.updatedAt = Date()
            var next = profiles
            if let index = next.firstIndex(where: { $0.id == profile.id }) { next[index] = updated } else { next.append(updated) }
            try profileStore.saveProfiles(next)
            profiles = next
            if selectAfterSave { selection = .instance(profile.id) }
            return true
        } catch { report(error); return false }
    }
    func validate(_ profile: BrowserProfile) throws {
        guard !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw BrowserProcessError.invalidConfiguration("请输入实例名称。") }
        guard (1...16384).contains(profile.viewport.width), (1...16384).contains(profile.viewport.height) else { throw BrowserProcessError.invalidConfiguration("视口宽高必须在 1 至 16384 之间。") }
        if let port = profile.preferredPort, !(1...65535).contains(port) { throw PortAllocatorError.invalidPort(port) }
    }
    func clone(_ profile: BrowserProfile) {
        var copy = profile
        copy.id = UUID()
        copy.name += " 副本"
        copy.preferredPort = nil
        copy.customDataDir = nil
        copy.createdAt = Date()
        copy.updatedAt = Date()
        _ = saveProfile(copy)
    }
    func moveFilteredProfiles(fromOffsets: IndexSet, toOffset: Int) {
        let next = ProfileOrdering.reordering(
            profiles,
            visibleIDs: filteredProfiles.map(\.id),
            fromOffsets: fromOffsets,
            toOffset: toOffset
        )
        commitProfileOrder(next)
    }
    func moveProfileToTop(_ id: UUID) {
        let next = ProfileOrdering.movingToTop(profiles, id: id)
        commitProfileOrder(next)
    }
    func moveProfile(draggedID: UUID, toTargetID targetID: UUID) {
        let next = ProfileOrdering.moving(profiles, draggedID: draggedID, toTargetID: targetID)
        commitProfileOrder(next)
    }
    private func commitProfileOrder(_ next: [BrowserProfile]) {
        guard next != profiles else { return }
        do {
            try profileStore.saveProfiles(next)
            profiles = next
        } catch {
            report(error)
        }
    }
    func setSidebarCollapsed(_ collapsed: Bool) {
        guard isSidebarCollapsed != collapsed else { return }
        isSidebarCollapsed = collapsed
        UserDefaults.standard.set(collapsed, forKey: Self.sidebarCollapsedKey)
    }
    func setSidebarWidth(_ width: Double) {
        let clamped = min(
            max(width, SidebarLayoutMetrics.minExpandedWidth),
            SidebarLayoutMetrics.maxExpandedWidth
        )
        guard clamped != sidebarWidth else { return }
        sidebarWidth = clamped
        UserDefaults.standard.set(clamped, forKey: Self.sidebarWidthKey)
    }
    func toggleSidebarCollapsed() {
        setSidebarCollapsed(!isSidebarCollapsed)
    }
    func openThemeSettingsPopover() {
        settingsPopoverTab = 1
        showsSettingsPopover = true
    }
    func toggleSettingsPopover() {
        if showsSettingsPopover {
            showsSettingsPopover = false
        } else {
            settingsPopoverTab = 0
            showsSettingsPopover = true
        }
    }
    func requestSearchFocus() {
        if isSidebarCollapsed {
            setSidebarCollapsed(false)
        }
        focusSearchRequest = UUID()
    }
    func delete(_ profile: BrowserProfile, removeData: Bool) async {
        guard !busyIDs.contains(profile.id) else { return }
        busyIDs.insert(profile.id)
        defer { busyIDs.remove(profile.id) }
        let oldRuntime = runtime(profile.id)
        if activeStreamProfileID == profile.id { await detachLiveStream() }
        await closeCDPDownloadMonitor(for: profile.id)
        if embeddedBrowserManager.hasSession(for: profile.id) {
            _ = embeddedBrowserManager.stop(profileID: profile.id)
        }
        await processManager.stopInstance(profileID: profile.id)
        do {
            if removeData && profile.dataDirMode == .persistent {
                if isEmbedded(profile) {
                    await embeddedBrowserManager.clearWebsiteData(for: profile.id)
                } else {
                    let directory = oldRuntime.effectiveDataDir.map { URL(fileURLWithPath: $0) }
                        ?? profile.customDataDir.map { URL(fileURLWithPath: $0) }
                        ?? profileStore.persistentDataDirectory(for: profile.id, root: settings.dataRootDirectory)
                    try profileStore.removeDataDirectory(at: directory)
                }
            }
            profileStore.removeSuspendedArtifacts(for: profile.id)
            suspendedSnapshots.removeValue(forKey: profile.id)
            let next = profiles.filter { $0.id != profile.id }
            try profileStore.saveProfiles(next)
            profiles = next
            runtimes[profile.id] = nil
            screenshots[profile.id] = nil
            screenshotData[profile.id] = nil
            screenshotViewports[profile.id] = nil
            consoleHistory[profile.id] = nil
            if selectedID == profile.id { selection = .overview }
        } catch { report(error) }
    }
    func createBatch(template: BrowserProfile, count: Int, startIndex: Int, startImmediately: Bool) async -> Bool {
        do {
            try validate(template)
            let additions = (0..<min(20, max(1, count))).map { offset in
                var profile = template
                profile.id = UUID()
                profile.name = "\(template.name) \(startIndex + offset)"
                profile.preferredPort = nil
                profile.customDataDir = nil
                return profile
            }
            try profileStore.saveProfiles(profiles + additions)
            profiles += additions
            selection = .overview
            if startImmediately {
                await withTaskGroup(of: Void.self) { group in
                    for profile in additions {
                        group.addTask { await self.start(profile) }
                    }
                }
            }
            return true
        } catch { report(error); return false }
    }
    func start(_ profile: BrowserProfile, restart: Bool = false) async {
        if !restart, let snapshot = suspendedSnapshots[profile.id] {
            await resumeFromSnapshot(profile, snapshot: snapshot)
            return
        }
        guard !busyIDs.contains(profile.id) else { return }
        guard let engine = engine(for: profile) else { errorMessage = "找不到可用浏览器引擎，请在设置中探测或手动添加。"; return }
        busyIDs.insert(profile.id)
        defer { busyIDs.remove(profile.id) }
        suspendedSnapshots.removeValue(forKey: profile.id)
        if engine.isEmbedded {
            if restart || embeddedBrowserManager.hasSession(for: profile.id) {
                _ = embeddedBrowserManager.stop(profileID: profile.id)
            }
            if runtime(profile.id).status.isActive {
                await closeCDPDownloadMonitor(for: profile.id)
                await processManager.stopInstance(profileID: profile.id)
            }
            runtimes[profile.id] = embeddedBrowserManager.start(profile: profile)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.embeddedBrowserManager.hasSession(for: profile.id) else { return }
                await self.capture(profile.id, reportErrors: false)
            }
            return
        }
        if embeddedBrowserManager.hasSession(for: profile.id) {
            _ = embeddedBrowserManager.stop(profileID: profile.id)
        }
        do {
            let result: BrowserInstanceRuntime
            if restart {
                if activeStreamProfileID == profile.id { await detachLiveStream() }
                await closeCDPDownloadMonitor(for: profile.id)
                result = try await processManager.restartInstance(profile: profile, engine: engine, settings: settings)
            } else {
                result = try await processManager.startInstance(profile: profile, engine: engine, settings: settings)
            }
            runtimes[profile.id] = result
            await attachCDPDownloadMonitor(for: profile.id, runtime: result)
            await capture(profile.id)
        } catch { report(error) }
    }
    func clearEmbeddedData(_ id: UUID) async {
        guard !busyIDs.contains(id) else { return }
        busyIDs.insert(id)
        defer { busyIDs.remove(id) }
        await embeddedBrowserManager.clearWebsiteData(for: id)
        profileStore.removeSuspendedArtifacts(for: id)
        suspendedSnapshots.removeValue(forKey: id)
        screenshots[id] = nil
        screenshotData[id] = nil
        if embeddedBrowserManager.hasSession(for: id) {
            embeddedBrowserManager.reload(id)
        }
    }
    func toggleGPUAcceleration(_ id: UUID) async {
        guard !busyIDs.contains(id), var updated = profile(id) else { return }
        updated.disableGPU.toggle()
        guard saveProfile(updated, selectAfterSave: false) else { return }
        if runtime(id).status.isActive {
            await start(updated, restart: true)
        }
    }
    func focusBrowserWindow(_ id: UUID) {
        let current = runtime(id)
        guard current.status == .running, let pid = current.pid else { return }
        if let app = NSRunningApplication(processIdentifier: pid) {
            app.unhide()
            app.activate(options: [.activateAllWindows])
        }
        if let port = current.debugPort, let targetID = activeTarget(id)?.id {
            Task { try? await cdpClient.activateTarget(port: port, targetId: targetID) }
        }
    }
    func toggleHeadlessMode(_ id: UUID) async {
        guard !busyIDs.contains(id), var updated = profile(id) else { return }
        if updated.headless, engine(for: updated)?.isHeadlessOnly == true {
            errorMessage = "当前引擎仅支持无头模式，请先在实例配置中切换为 Google Chrome 等桌面浏览器。"
            return
        }
        updated.headless.toggle()
        guard saveProfile(updated, selectAfterSave: false) else { return }
        if runtime(id).status.isActive {
            await start(updated, restart: true)
        }
    }
    func stop(_ id: UUID) async {
        guard !busyIDs.contains(id) else { return }
        busyIDs.insert(id)
        suspendedSnapshots.removeValue(forKey: id)
        profileStore.removeSuspendedArtifacts(for: id)
        if embeddedBrowserManager.hasSession(for: id) {
            runtimes[id] = embeddedBrowserManager.stop(profileID: id)
            screenshots[id] = nil
            screenshotData[id] = nil
            screenshotViewports[id] = nil
            busyIDs.remove(id)
            await checkpointWorkspaceSession(includeScreenshots: false, includeCookies: false)
            return
        }
        if activeStreamProfileID == id { await detachLiveStream() }
        await closeCDPDownloadMonitor(for: id)
        await processManager.stopInstance(profileID: id)
        runtimes[id] = await processManager.runtime(for: id)
        busyIDs.remove(id)
        await checkpointWorkspaceSession(includeScreenshots: false, includeCookies: false)
    }
    func startAll() async {
        let candidates = profiles.filter { runtime($0.id).status.canStart }
        await withTaskGroup(of: Void.self) { group in
            for profile in candidates {
                group.addTask { await self.start(profile) }
            }
        }
    }
    func stopAll() async {
        embeddedBrowserManager.stopAll()
        await detachLiveStream()
        await closeAllCDPDownloadMonitors()
        await processManager.stopAll()
        suspendedSnapshots.removeAll()
        await checkpointWorkspaceSession(includeScreenshots: false, includeCookies: false)
    }
    func refreshTargets(_ id: UUID) async throws {
        guard let port = runtime(id).debugPort else { throw BrowserProcessError.missingDebugPort(id) }
        let targets = try await cdpClient.listTargets(port: port)
        guard runtime(id).status == .running else { throw BrowserProcessError.notRunning(id) }
        _ = try await processManager.refreshTargets(for: id)
        var current = runtime(id)
        guard current.status == .running else { throw BrowserProcessError.notRunning(id) }
        current.targets = targets
        if !targets.contains(where: { $0.id == current.activeTargetID && $0.type == "page" }) {
            current.activeTargetID = targets.first(where: { $0.type == "page" })?.id
            await processManager.updateActiveTarget(profileID: id, targetID: current.activeTargetID)
        }
        guard runtime(id).status == .running else { throw BrowserProcessError.notRunning(id) }
        runtimes[id] = current
    }
    func selectTarget(_ target: CDPTarget, for id: UUID) async {
        if embeddedBrowserManager.hasSession(for: id) {
            embeddedBrowserManager.selectTab(target.id, for: id)
            return
        }
        await perform {
            if self.activeStreamProfileID == id { await self.detachLiveStream() }
            guard let port = self.runtime(id).debugPort else { throw BrowserProcessError.missingDebugPort(id) }
            try await self.cdpClient.activateTarget(port: port, targetId: target.id)
            await self.processManager.updateActiveTarget(profileID: id, targetID: target.id)
            self.runtimes[id]?.activeTargetID = target.id
            self.screenshots[id] = nil
            self.screenshotData[id] = nil
            await self.capture(id)
        }
    }
    func newTarget(_ id: UUID) async {
        let defaultURL = TabNavigationHelper.normalizedHomeURL(for: profile(id)?.initialURL ?? "https://hark.com")
        if embeddedBrowserManager.hasSession(for: id) {
            embeddedBrowserManager.createTab(for: id, url: defaultURL)
            return
        }
        await perform {
            guard let port = self.runtime(id).debugPort else { throw BrowserProcessError.missingDebugPort(id) }
            let target = try await self.cdpClient.createTarget(port: port, url: defaultURL)
            try await self.refreshTargets(id)
            await self.selectTarget(target, for: id)
        }
    }
    func closeTarget(_ target: CDPTarget, for id: UUID) async {
        let defaultURL = TabNavigationHelper.normalizedHomeURL(for: profile(id)?.initialURL ?? "https://hark.com")
        if embeddedBrowserManager.hasSession(for: id) {
            embeddedBrowserManager.closeTab(target.id, for: id, fallbackURL: defaultURL)
            return
        }
        await perform {
            if self.pageTargets(id).count <= 1 {
                await self.navigate(id, to: defaultURL)
                return
            }
            if self.activeStreamProfileID == id { await self.detachLiveStream() }
            guard let port = self.runtime(id).debugPort else { throw BrowserProcessError.missingDebugPort(id) }
            try await self.cdpClient.closeTarget(port: port, targetId: target.id)
            self.screenshots[id] = nil
            self.screenshotData[id] = nil
            try await self.refreshTargets(id)
            await self.capture(id)
        }
    }
    func closeOtherTargets(keeping target: CDPTarget, for id: UUID) async {
        if embeddedBrowserManager.hasSession(for: id) {
            embeddedBrowserManager.closeOtherTabs(keeping: target.id, for: id)
            return
        }
        await perform {
            let targetsToClose = self.pageTargets(id).filter { $0.id != target.id }
            guard !targetsToClose.isEmpty else { return }
            if self.activeStreamProfileID == id { await self.detachLiveStream() }
            guard let port = self.runtime(id).debugPort else { throw BrowserProcessError.missingDebugPort(id) }
            for item in targetsToClose {
                try? await self.cdpClient.closeTarget(port: port, targetId: item.id)
            }
            try await self.refreshTargets(id)
            let targetToSelect = self.pageTargets(id).first(where: { $0.id == target.id }) ?? target
            await self.selectTarget(targetToSelect, for: id)
        }
    }
    func selectAdjacentTarget(_ id: UUID, delta: Int) async {
        let targets = pageTargets(id)
        guard targets.count > 1 else { return }
        let currentIndex = activeTarget(id).flatMap { active in
            targets.firstIndex(where: { $0.id == active.id })
        } ?? 0
        let count = targets.count
        let nextIndex = ((currentIndex + delta) % count + count) % count
        await selectTarget(targets[nextIndex], for: id)
    }
    func goHome(_ id: UUID) async {
        guard runtime(id).status == .running, let profile = profile(id) else { return }
        let homeURL = TabNavigationHelper.normalizedHomeURL(for: profile.initialURL)
        let targets = pageTargets(id)
        let current = activeTarget(id)
        let isCurrentAway = TabNavigationHelper.isAwayFromHome(currentURL: current?.url, initialURL: profile.initialURL)
        if isCurrentAway,
           targets.count > 1,
           let existingHomeTab = targets.first(where: { candidate in
               candidate.id != current?.id
                   && !TabNavigationHelper.isBlankURL(candidate.url)
                   && !TabNavigationHelper.isAwayFromHome(currentURL: candidate.url, initialURL: profile.initialURL)
           }) {
            await selectTarget(existingHomeTab, for: id)
            return
        }
        await navigate(id, to: homeURL)
    }
    private func targetURL(_ id: UUID) async throws -> URL {
        guard runtime(id).status == .running else { throw BrowserProcessError.notRunning(id) }
        if activeTarget(id) == nil { try await refreshTargets(id) }
        guard let value = activeTarget(id)?.webSocketDebuggerUrl, let url = URL(string: value) else { throw CDPClientError.targetUnavailable("请先新建标签页") }
        return url
    }
    func capture(_ id: UUID, reportErrors: Bool = true) async {
        if embeddedBrowserManager.hasSession(for: id) {
            guard !capturingIDs.contains(id) else { return }
            capturingIDs.insert(id)
            lastScreenshotDates[id] = Date()
            defer { capturingIDs.remove(id) }
            if let snap = await embeddedBrowserManager.takeSnapshot(id) {
                screenshots[id] = snap.image
                screenshotData[id] = snap.pngData
                screenshotViewports[id] = ViewportSize(
                    width: max(1, Int(snap.image.size.width)),
                    height: max(1, Int(snap.image.size.height))
                )
            }
            return
        }
        guard runtime(id).status == .running else { return }
        if capturingIDs.contains(id) {
            pendingCaptureErrors[id] = (pendingCaptureErrors[id] ?? false) || reportErrors
            return
        }
        capturingIDs.insert(id)
        lastScreenshotDates[id] = Date()
        defer {
            capturingIDs.remove(id)
            if let shouldReport = pendingCaptureErrors.removeValue(forKey: id) {
                Task { [weak self] in await self?.capture(id, reportErrors: shouldReport) }
            }
        }
        do {
            try await refreshTargets(id)
            guard activeTarget(id) != nil else { return }
            let url = try await targetURL(id)
            let targetID = activeTarget(id)?.id
            let shouldOverrideViewport = (profile(id)?.headless ?? false) || pinnedViewports[id] != nil
            let viewport = pinnedViewports[id] ?? liveCanvasViewports[id] ?? profile(id)?.viewport ?? .desktop1440
            let scale = min(2.0, max(1.0, Double(NSScreen.main?.backingScaleFactor ?? 1.0)))
            if shouldOverrideViewport, let targetID, appliedViewports[id]?[targetID] != viewport {
                try await cdpClient.setViewport(wsURL: url, width: viewport.width, height: viewport.height, deviceScaleFactor: scale, mobile: viewport.width < 600)
                appliedViewports[id, default: [:]][targetID] = viewport
            }
            let data = try await cdpClient.captureScreenshot(wsURL: url, format: "png", quality: nil)
            guard runtime(id).status == .running, activeTarget(id)?.id == targetID else { return }
            guard let image = NSImage(data: data) else { throw CDPClientError.invalidResponse("截图图像无法解码") }
            screenshots[id] = image
            screenshotData[id] = data
            if shouldOverrideViewport {
                screenshotViewports[id] = viewport
            } else if screenshotViewports[id] == nil {
                screenshotViewports[id] = ViewportSize(width: max(1, Int(image.size.width)), height: max(1, Int(image.size.height)))
            }
            if errorMessage?.contains("Page.captureScreenshot") == true { errorMessage = nil }
        } catch { if reportErrors { report(error) } }
    }
    func syncCanvasViewport(_ id: UUID, viewport: ViewportSize) async {
        guard viewport.width >= 100, viewport.height >= 100 else { return }
        guard liveCanvasViewports[id] != viewport else { return }
        liveCanvasViewports[id] = viewport
        if profile(id)?.headless == false && pinnedViewports[id] == nil { return }
        guard pinnedViewports[id] == nil, runtime(id).status == .running else { return }
        if activeStreamProfileID == id, let stream = activeStream {
            let scale = min(2.0, max(1.0, Double(NSScreen.main?.backingScaleFactor ?? 1.0)))
            await stream.resize(width: viewport.width, height: viewport.height, scale: scale, quality: 78, targetFPS: targetStreamFPS)
        } else {
            await capture(id, reportErrors: false)
        }
    }
    func resetAutoViewport(_ id: UUID) async {
        pinnedViewports[id] = nil
        appliedViewports[id] = nil
        let viewport = liveCanvasViewports[id] ?? profile(id)?.viewport ?? .desktop1440
        if activeStreamProfileID == id, let stream = activeStream {
            let scale = min(2.0, max(1.0, Double(NSScreen.main?.backingScaleFactor ?? 1.0)))
            await stream.resize(width: viewport.width, height: viewport.height, scale: scale, quality: 78, targetFPS: targetStreamFPS)
        } else {
            await capture(id, reportErrors: false)
        }
    }
    func setTargetStreamFPS(_ fps: Int) async {
        targetStreamFPS = fps
        await activeStream?.setTargetFPS(fps)
    }
    func attachLiveStream(for id: UUID, viewport: ViewportSize) async {
        guard runtime(id).status == .running else { return }
        let effectiveViewport = pinnedViewports[id] ?? (viewport.width >= 100 && viewport.height >= 100 ? viewport : (liveCanvasViewports[id] ?? profile(id)?.viewport ?? .desktop1440))
        liveCanvasViewports[id] = effectiveViewport
        let scale = min(2.0, max(1.0, Double(NSScreen.main?.backingScaleFactor ?? 1.0)))
        if activeTarget(id) == nil { try? await refreshTargets(id) }
        guard let target = activeTarget(id), let rawWS = target.webSocketDebuggerUrl, let wsURL = URL(string: rawWS) else { return }
        let shouldOverrideViewport = (profile(id)?.headless ?? false) || pinnedViewports[id] != nil
        if activeStreamProfileID == id, activeStreamTargetID == target.id, let stream = activeStream {
            await stream.resize(width: effectiveViewport.width, height: effectiveViewport.height, scale: scale, quality: 78, targetFPS: targetStreamFPS)
            return
        }
        await detachLiveStream()
        let stream = CDPPageStream(wsURL: wsURL)
        activeStreamProfileID = id
        activeStreamTargetID = target.id
        activeStream = stream
        streamConsumeTask = Task { [weak self, stream] in
            let frames = await stream.frames()
            var windowCount = 0
            var windowStart = Date()
            var lastSnapshotSync = Date.distantPast
            for await frame in frames {
                guard !Task.isCancelled, let self, self.activeStreamProfileID == id else { break }
                let frameViewport = ViewportSize(width: max(1, frame.deviceWidth), height: max(1, frame.deviceHeight))
                if self.screenshotViewports[id] != frameViewport {
                    self.screenshotViewports[id] = frameViewport
                }
                if let cgImage = frame.cgImage {
                    self.liveFrameRenderer?(id, cgImage, frameViewport)
                }
                let now = Date()
                if self.screenshots[id] == nil || now.timeIntervalSince(lastSnapshotSync) >= 2.0 {
                    lastSnapshotSync = now
                    if let cgImage = frame.cgImage {
                        self.screenshots[id] = NSImage(cgImage: cgImage, size: NSSize(width: frameViewport.width, height: frameViewport.height))
                    } else if let image = NSImage(data: frame.jpegData) {
                        self.screenshots[id] = image
                    }
                    self.screenshotData[id] = frame.jpegData
                    self.screenshotViewports[id] = frameViewport
                    if self.errorMessage?.contains("Page.captureScreenshot") == true { self.errorMessage = nil }
                }
                windowCount += 1
                let elapsed = now.timeIntervalSince(windowStart)
                if elapsed >= 1.0 {
                    self.liveFPS[id] = max(1, Int((Double(windowCount) / elapsed).rounded()))
                    windowCount = 0
                    windowStart = now
                }
            }
        }
        do {
            try await stream.start(width: effectiveViewport.width, height: effectiveViewport.height, scale: scale, quality: 78, targetFPS: targetStreamFPS, overrideViewport: shouldOverrideViewport)
            if shouldOverrideViewport, let targetID = activeTarget(id)?.id {
                appliedViewports[id, default: [:]][targetID] = effectiveViewport
            }
            if screenshots[id] == nil {
                await capture(id, reportErrors: false)
            }
        } catch {
            if activeStreamProfileID == id {
                await detachLiveStream()
            }
        }
    }
    func detachLiveStream(ifMatching id: UUID? = nil) async {
        if let id, activeStreamProfileID != id { return }
        let oldID = activeStreamProfileID
        streamConsumeTask?.cancel()
        streamConsumeTask = nil
        interactionQueue?.cancel()
        interactionQueue = nil
        let stream = activeStream
        activeStream = nil
        activeStreamProfileID = nil
        activeStreamTargetID = nil
        if let oldID { liveFPS[oldID] = nil }
        await stream?.close()
    }
    private func enqueueInteraction(_ operation: @escaping @MainActor (CDPPageStream) async -> Void) {
        let previous = interactionQueue
        interactionQueue = Task { @MainActor [weak self] in
            _ = await previous?.result
            guard !Task.isCancelled, let self, let stream = self.activeStream else { return }
            await operation(stream)
        }
    }
    func streamMouseMove(_ id: UUID, x: Double, y: Double, buttons: Int = 0) {
        guard activeStreamProfileID == id else { return }
        enqueueInteraction { stream in await stream.sendMouseMove(x: x, y: y, buttons: buttons) }
    }
    func streamMouseDown(_ id: UUID, x: Double, y: Double, button: String = "left", clickCount: Int = 1) {
        if activeStreamProfileID == id {
            enqueueInteraction { stream in await stream.sendMouseDown(x: x, y: y, button: button, clickCount: clickCount) }
        }
    }
    func streamMouseUp(_ id: UUID, x: Double, y: Double, button: String = "left", clickCount: Int = 1) {
        if activeStreamProfileID == id {
            enqueueInteraction { stream in await stream.sendMouseUp(x: x, y: y, button: button, clickCount: clickCount) }
        } else {
            Task { await click(id, x: x, y: y) }
        }
    }
    func streamScroll(_ id: UUID, x: Double, y: Double, deltaX: Double, deltaY: Double) {
        if activeStreamProfileID == id {
            enqueueInteraction { stream in await stream.sendWheel(x: x, y: y, deltaX: deltaX, deltaY: deltaY) }
        } else {
            Task { await scroll(id, x: x, y: y, deltaX: deltaX, deltaY: deltaY) }
        }
    }
    func streamInsertText(_ id: UUID, text: String) {
        guard !text.isEmpty else { return }
        if activeStreamProfileID == id {
            enqueueInteraction { stream in await stream.sendInsertText(text) }
        } else {
            Task { await insertText(id, text: text, pressEnter: false) }
        }
    }
    func streamKeyPress(_ id: UUID, key: String, code: String, vkCode: Int, text: String? = nil, modifiers: Int = 0, commands: [String]? = nil) {
        if activeStreamProfileID == id {
            enqueueInteraction { stream in
                await stream.sendKeyPress(key: key, code: code, vkCode: vkCode, text: text, modifiers: modifiers, commands: commands)
            }
        } else {
            Task { await pressKey(id, key: key, code: code, vkCode: vkCode) }
        }
    }
    func streamCopySelection(_ id: UUID, cutAfterCopy: Bool = false) {
        guard activeStreamProfileID == id else { return }
        enqueueInteraction { stream in
            if let text = await stream.evaluateSelectionText(), !text.isEmpty {
                self.copy(text)
            }
            if cutAfterCopy {
                await stream.sendKeyPress(key: "x", code: "KeyX", vkCode: 88, modifiers: 4, commands: ["cut"])
            }
        }
    }
    func refreshAllScreenshots() async { for profile in profiles where runtime(profile.id).status == .running { await capture(profile.id) } }
    func navigate(_ id: UUID, to value: String) async {
        guard let address = LaunchArgumentsBuilder.normalizedURLString(value) else { return }
        errorMessage = nil
        if embeddedBrowserManager.hasSession(for: id) {
            embeddedBrowserManager.navigate(id, to: address)
            return
        }
        await navigationAction(id) { client, url in try await client.navigate(wsURL: url, to: address) }
    }
    func goBack(_ id: UUID) async {
        if embeddedBrowserManager.hasSession(for: id) { embeddedBrowserManager.goBack(id); return }
        await navigationAction(id) { client, url in try await client.goBack(wsURL: url) }
    }
    func goForward(_ id: UUID) async {
        if embeddedBrowserManager.hasSession(for: id) { embeddedBrowserManager.goForward(id); return }
        await navigationAction(id) { client, url in try await client.goForward(wsURL: url) }
    }
    func reload(_ id: UUID) async {
        if embeddedBrowserManager.hasSession(for: id) { embeddedBrowserManager.reload(id); return }
        await navigationAction(id) { client, url in try await client.reload(wsURL: url, ignoreCache: false) }
    }
    func click(_ id: UUID, x: Double, y: Double) async { await pageAction(id) { client, url in try await client.dispatchClick(wsURL: url, x: x, y: y) } }
    func scroll(_ id: UUID, x: Double, y: Double, deltaX: Double, deltaY: Double) async {
        await pageAction(id) { client, url in try await client.dispatchWheel(wsURL: url, x: x, y: y, deltaX: deltaX, deltaY: deltaY) }
    }
    func pressKey(_ id: UUID, key: String, code: String, vkCode: Int) async {
        await pageAction(id) { client, url in try await client.dispatchKeyPress(wsURL: url, key: key, code: code, windowsVirtualKeyCode: vkCode) }
    }
    func insertText(_ id: UUID, text: String, pressEnter: Bool) async {
        await pageAction(id) { client, url in
            if !text.isEmpty { try await client.insertText(wsURL: url, text: text) }
            if pressEnter { try await client.dispatchKeyPress(wsURL: url, key: "Enter", code: "Enter", windowsVirtualKeyCode: 13) }
        }
    }
    func setViewport(_ id: UUID, viewport: ViewportSize) async {
        await perform {
            let scale = min(2.0, max(1.0, Double(NSScreen.main?.backingScaleFactor ?? 1.0)))
            self.pinnedViewports[id] = viewport
            if var profile = self.profile(id) { profile.viewport = viewport; _ = self.saveProfile(profile) }
            if self.activeStreamProfileID == id, let stream = self.activeStream {
                await stream.resize(width: viewport.width, height: viewport.height, scale: scale, quality: 78, targetFPS: self.targetStreamFPS)
                if let targetID = self.activeTarget(id)?.id {
                    self.appliedViewports[id, default: [:]][targetID] = viewport
                }
            } else {
                let url = try await self.targetURL(id)
                try await self.cdpClient.setViewport(wsURL: url, width: viewport.width, height: viewport.height, deviceScaleFactor: scale, mobile: viewport.width < 600)
                if let targetID = self.activeTarget(id)?.id {
                    self.appliedViewports[id, default: [:]][targetID] = viewport
                }
                self.screenshots[id] = nil
                self.screenshotData[id] = nil
                await self.capture(id)
            }
        }
    }
    private func navigationAction(_ id: UUID, action: @MainActor (any CDPClientProtocol, URL) async throws -> Void) async {
        postNavigateTasks[id]?.cancel()
        navigatingIDs.insert(id)
        await perform {
            let url = try await self.targetURL(id)
            try await action(self.cdpClient, url)
        }
        guard runtime(id).status == .running else {
            navigatingIDs.remove(id)
            return
        }
        postNavigateTasks[id] = Task { [weak self] in
            guard let self else { return }
            defer { self.navigatingIDs.remove(id) }
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, self.runtime(id).status == .running else { return }
            if self.activeStreamProfileID != id { await self.capture(id, reportErrors: false) }
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled, self.runtime(id).status == .running else { return }
                if let url = try? await self.targetURL(id),
                   let res = try? await self.cdpClient.evaluateJS(wsURL: url, expression: "document.readyState"),
                   res.valueJSON?.contains("complete") == true {
                    break
                }
            }
            guard !Task.isCancelled, self.runtime(id).status == .running else { return }
            if self.activeStreamProfileID != id { await self.capture(id, reportErrors: false) }
        }
    }
    private func pageAction(_ id: UUID, action: @MainActor (any CDPClientProtocol, URL) async throws -> Void) async {
        await perform {
            let url = try await self.targetURL(id)
            try await action(self.cdpClient, url)
            try? await Task.sleep(for: .milliseconds(250))
            await self.capture(id, reportErrors: false)
        }
    }
    func evaluate(_ id: UUID, expression: String) async {
        guard !expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let record: ConsoleRecord
        if embeddedBrowserManager.hasSession(for: id) {
            let result = await embeddedBrowserManager.evaluateJS(id, expression: expression)
            record = ConsoleRecord(expression: expression, output: result.output, isError: result.isError)
        } else {
            do {
                let url = try await targetURL(id)
                let result = try await cdpClient.evaluateJS(wsURL: url, expression: expression)
                record = ConsoleRecord(expression: expression, output: result.exceptionText ?? result.valueJSON ?? result.description ?? result.type, isError: result.isError)
            } catch { record = ConsoleRecord(expression: expression, output: error.localizedDescription, isError: true) }
        }
        consoleHistory[id, default: []].insert(record, at: 0)
        if consoleHistory[id, default: []].count > 200 { consoleHistory[id]?.removeLast() }
    }
    func clearLogs(_ id: UUID) async {
        if embeddedBrowserManager.hasSession(for: id) {
            embeddedBrowserManager.clearLogs(for: id)
            return
        }
        await processManager.clearLogs(for: id)
        runtimes[id]?.logs = []
    }
    func exportScreenshot(_ id: UUID) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "\(profile(id)?.name ?? "浏览器截图").png"
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        Task {
            do {
                let data: Data
                if embeddedBrowserManager.hasSession(for: id),
                   let snap = await embeddedBrowserManager.takeSnapshot(id) {
                    data = snap.pngData
                } else if let wsURL = try? await targetURL(id) {
                    data = try await cdpClient.captureScreenshot(wsURL: wsURL, format: "png", quality: nil)
                } else if let cached = screenshotData[id] {
                    data = cached
                } else {
                    return
                }
                try data.write(to: dest, options: .atomic)
            } catch { report(error) }
        }
    }
    func copy(_ text: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
    func revealData(_ id: UUID) {
        guard let path = runtime(id).effectiveDataDir else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
    @discardableResult
    func saveSettings(_ candidate: AppSettings) -> Bool {
        do {
            guard (1...65535).contains(candidate.portRangeStart), (candidate.portRangeStart...65535).contains(candidate.portRangeEnd) else { throw PortAllocatorError.invalidRange(start: candidate.portRangeStart, end: candidate.portRangeEnd) }
            guard candidate.autoRefreshIntervalSeconds.isFinite, candidate.autoRefreshIntervalSeconds >= 1 else { throw BrowserProcessError.invalidConfiguration("自动刷新间隔至少为 1 秒。") }
            guard candidate.dataRootDirectory.hasPrefix("/") else { throw BrowserProcessError.invalidConfiguration("数据根目录必须为绝对路径。") }
            let expandedDownloadDir = (candidate.downloadDirectory as NSString).expandingTildeInPath
            guard !expandedDownloadDir.isEmpty, expandedDownloadDir.hasPrefix("/") else {
                throw BrowserProcessError.invalidConfiguration("下载保存目录必须为有效的绝对路径（或以 ~/ 开头）。")
            }
            try profileStore.saveSettings(candidate)
            settings = candidate
            syncThemeDefaults(from: candidate)
            applySystemAppearance(candidate.appearanceMode)
            for (profileID, monitor) in cdpDownloadMonitors {
                let dir = resolveDownloadDirectory(for: profileID)
                Task { try? await monitor.updateDownloadDirectory(dir) }
            }
            return true
        } catch { report(error); return false }
    }

    func applySkin(_ skin: AppSkin) {
        guard settings.skin != skin else { return }
        settings.skin = skin
        persistThemeOnly()
    }

    func applyAppearanceMode(_ mode: AppAppearanceMode) {
        guard settings.appearanceMode != mode else { return }
        settings.appearanceMode = mode
        applySystemAppearance(mode)
        persistThemeOnly()
    }

    func applyCustomSkinHex(_ hex: String) {
        guard let normalized = SkinHexColor.normalizedHex(hex) else { return }
        var changed = false
        if settings.customSkinHex != normalized {
            settings.customSkinHex = normalized
            changed = true
        }
        if settings.skin != .custom {
            settings.skin = .custom
            changed = true
        }
        if changed {
            persistThemeOnly()
        }
    }

    func applyTabBarDisplayMode(_ mode: AppTabBarDisplayMode) {
        guard settings.tabBarDisplayMode != mode else { return }
        settings.tabBarDisplayMode = mode
        try? profileStore.saveSettings(settings)
    }

    func applySystemAppearance(_ mode: AppAppearanceMode) {
        guard let app: NSApplication = NSApp else { return }
        switch mode {
        case .system:
            app.appearance = nil
        case .light:
            app.appearance = NSAppearance(named: .aqua)
        case .dark:
            app.appearance = NSAppearance(named: .darkAqua)
        }
    }

    private func syncThemeDefaults(from candidate: AppSettings) {
        let defaults = UserDefaults.standard
        defaults.set(candidate.skin.rawValue, forKey: Self.themeSkinKey)
        defaults.set(candidate.appearanceMode.rawValue, forKey: Self.themeAppearanceKey)
        defaults.set(candidate.customSkinHex, forKey: Self.themeCustomHexKey)
    }

    private func persistThemeOnly() {
        syncThemeDefaults(from: settings)
        try? profileStore.saveSettings(settings)
    }
    func addCustomEngine() async {
        let panel = NSOpenPanel()
        panel.message = "选择浏览器应用或可执行文件"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let executableURL = url.pathExtension.lowercased() == "app" ? Bundle(url: url)?.executableURL : url
        guard let executableURL, let engine = await engineDetector.inspectEngine(at: executableURL.path) else { errorMessage = "该文件不是可用的 Chromium 浏览器引擎。"; return }
        var candidate = settings
        if !candidate.customEnginePaths.contains(engine.executablePath) { candidate.customEnginePaths.append(engine.executablePath) }
        if saveSettings(candidate) { await detectEngines() }
    }
    func removeCustomEngine(_ path: String) async {
        var candidate = settings
        candidate.customEnginePaths.removeAll { $0 == path }
        if candidate.defaultEnginePath == path { candidate.defaultEnginePath = nil }
        if saveSettings(candidate) { await detectEngines() }
    }
    func perform(_ action: @MainActor () async throws -> Void) async { do { try await action() } catch { report(error) } }
    func report(_ error: Error) { errorMessage = error.localizedDescription }

    var dockerIsOnline: Bool { dockerHealth?.ok == true }

    func dockerNodeURL() throws -> URL {
        guard let url = URL(string: dockerBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
            throw DockerBridgeError.invalidAddress
        }
        return url
    }

    func refreshDocker(silently: Bool = false) async {
        guard !dockerBusy else { return }
        dockerBusy = true
        defer { dockerBusy = false }
        let address = dockerBaseURL
        do {
            let url = try dockerNodeURL()
            try await loadDocker(baseURL: url, address: address)
        } catch {
            guard dockerBaseURL == address, !Task.isCancelled else { return }
            dockerHealth = nil
            dockerInstances = []
            dockerScreenshots = [:]
            dockerScreenshotViewports = [:]
            dockerError = silently ? nil : error.localizedDescription
        }
    }

    private func loadDocker(baseURL: URL, address: String) async throws {
        let health = try await dockerClient.health(baseURL: baseURL)
        guard health.ok else { throw DockerBridgeError.invalidResponse }
        let instances = try await dockerClient.listInstances(baseURL: baseURL)
        guard dockerBaseURL == address, !Task.isCancelled else { return }
        dockerHealth = health
        dockerInstances = instances
        let runningIDs = Set(instances.filter(\.isRunning).map(\.id))
        dockerScreenshots = dockerScreenshots.filter { runningIDs.contains($0.key) }
        dockerScreenshotViewports = dockerScreenshotViewports.filter { runningIDs.contains($0.key) }
        dockerError = nil
    }

    @discardableResult
    private func dockerAction(_ action: @MainActor (DockerBridgeClient, URL) async throws -> Void) async -> Bool {
        guard !dockerBusy else { return false }
        dockerBusy = true
        defer { dockerBusy = false }
        let address = dockerBaseURL
        do {
            let url = try dockerNodeURL()
            try await action(dockerClient, url)
            try await loadDocker(baseURL: url, address: address)
            return dockerBaseURL == address && !Task.isCancelled
        } catch {
            if dockerBaseURL == address, !Task.isCancelled { dockerError = error.localizedDescription }
            return false
        }
    }

    func createDockerBatch(namePrefix: String, count: Int, startIndex: Int = 1, initialURL: String, viewport: ViewportSize = .desktop1280, startImmediately: Bool) async -> Bool {
        await dockerAction { client, url in
            _ = try await client.createBatch(baseURL: url, namePrefix: namePrefix, count: min(10, max(1, count)), startIndex: startIndex, initialURL: initialURL, viewport: viewport, startImmediately: startImmediately)
        }
    }

    func startDockerInstance(_ id: String) async {
        await dockerAction { try await $0.startInstance(baseURL: $1, id: id) }
    }
    func stopDockerInstance(_ id: String) async {
        await dockerAction { try await $0.stopInstance(baseURL: $1, id: id) }
    }
    func deleteDockerInstance(_ id: String) async {
        await dockerAction { try await $0.deleteInstance(baseURL: $1, id: id) }
    }
    func startAllDockerInstances() async {
        await dockerAction { try await $0.startAll(baseURL: $1) }
    }
    func stopAllDockerInstances() async {
        await dockerAction { try await $0.stopAll(baseURL: $1) }
    }
    func navigateDocker(_ id: String, to value: String) async {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let address = URL(string: trimmed)?.scheme == nil ? "https://\(trimmed)" : trimmed
        if await dockerAction({ try await $0.navigate(baseURL: $1, id: id, url: address) }) {
            await captureDocker(id)
        }
    }
    func clickDocker(_ id: String, x: Double, y: Double) async {
        if await dockerAction({ try await $0.click(baseURL: $1, id: id, x: x, y: y) }) {
            await captureDocker(id)
        }
    }
    func insertDockerText(_ id: String, text: String, pressEnter: Bool) async {
        if await dockerAction({ try await $0.insertText(baseURL: $1, id: id, text: text, pressEnter: pressEnter) }) {
            await captureDocker(id)
        }
    }

    func captureDocker(_ id: String, reportErrors: Bool = true) async {
        guard let instance = dockerInstances.first(where: { $0.id == id }), instance.isRunning,
              !dockerCapturingIDs.contains(id) else { return }
        dockerCapturingIDs.insert(id)
        defer { dockerCapturingIDs.remove(id) }
        let address = dockerBaseURL
        do {
            let url = try dockerNodeURL()
            let data = try await dockerClient.captureScreenshot(baseURL: url, id: id)
            guard dockerBaseURL == address, !Task.isCancelled,
                  dockerInstances.contains(where: { $0.id == id && $0.isRunning }) else { return }
            guard let image = NSImage(data: data) else { throw DockerBridgeError.invalidResponse }
            dockerScreenshots[id] = image
            dockerScreenshotViewports[id] = instance.viewport
        } catch {
            if reportErrors, dockerBaseURL == address, !Task.isCancelled { dockerError = error.localizedDescription }
        }
    }

    func evaluateDocker(_ id: String, expression: String) async -> DockerEvalResponse? {
        var result: DockerEvalResponse?
        let success = await dockerAction { client, url in
            result = try await client.evalJS(baseURL: url, id: id, expression: expression)
        }
        return success ? result : nil
    }

    func dockerLogs(_ id: String) async -> [DockerLogEntry]? {
        let address = dockerBaseURL
        do {
            let url = try dockerNodeURL()
            let entries = try await dockerClient.logs(baseURL: url, id: id)
            return dockerBaseURL == address && !Task.isCancelled ? entries : nil
        } catch {
            if dockerBaseURL == address, !Task.isCancelled { dockerError = error.localizedDescription }
            return nil
        }
    }

    func dockerEndpoint(_ instance: DockerBrowserInstance) -> String {
        instance.debugPort.map { "http://127.0.0.1:\($0)" } ?? ""
    }

    func dockerPlaywrightCode(_ instance: DockerBrowserInstance) -> String {
        "import { chromium } from 'playwright';\nconst browser = await chromium.connectOverCDP(" + quotedJS(dockerEndpoint(instance)) + ");\nconst context = browser.contexts()[0];\nconst page = context.pages()[0];"
    }

    func dockerDownloads(_ id: String) async -> [DockerDownloadFile]? {
        let address = dockerBaseURL
        do {
            let url = try dockerNodeURL()
            let files = try await dockerClient.listDownloads(baseURL: url, id: id)
            return dockerBaseURL == address && !Task.isCancelled ? files : nil
        } catch {
            if dockerBaseURL == address, !Task.isCancelled { dockerError = error.localizedDescription }
            return nil
        }
    }

    func saveDockerDownloadToLocal(instance: DockerBrowserInstance, file: DockerDownloadFile) async {
        let downloadID = "docker-\(instance.id)-\(file.name)-\(UUID().uuidString.prefix(6))"
        let initial = DownloadItem(
            id: downloadID,
            profileID: nil,
            profileName: "Docker · \(instance.name)",
            sourceKind: .dockerNode,
            filename: file.name,
            totalBytes: file.size,
            status: .inProgress
        )
        upsertDownload(initial)
        let address = dockerBaseURL
        do {
            let url = try dockerNodeURL()
            let data = try await dockerClient.downloadFile(baseURL: url, id: instance.id, filename: file.name)
            guard dockerBaseURL == address else { return }
            let targetDir = resolveDownloadDirectory(for: nil, subfolderName: settings.organizeDownloadsByInstance ? instance.name : nil)
            let dest = DownloadPathHelper.uniqueDestinationURL(in: targetDir, suggestedFilename: file.name)
            try data.write(to: dest, options: .atomic)
            var finished = initial
            finished.filename = dest.lastPathComponent
            finished.destinationPath = dest.path
            finished.receivedBytes = Int64(data.count)
            finished.totalBytes = Int64(data.count)
            finished.status = .completed
            finished.completedAt = Date()
            upsertDownload(finished)
        } catch {
            var failed = initial
            failed.status = .failed
            failed.errorMessage = error.localizedDescription
            failed.completedAt = Date()
            upsertDownload(failed)
            dockerError = error.localizedDescription
        }
    }

    // MARK: - 本地下载管理

    func resolveDownloadDirectory(for profileID: UUID?, subfolderName: String? = nil) -> URL {
        let raw = settings.downloadDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = raw.isEmpty ? AppSettings.defaultDownloadDirectory() : (raw as NSString).expandingTildeInPath
        var url = URL(fileURLWithPath: path, isDirectory: true)
        let folder: String? = if let subfolderName, !subfolderName.isEmpty {
            subfolderName
        } else if settings.organizeDownloadsByInstance, let profileID, let name = profile(profileID)?.name {
            name
        } else {
            nil
        }
        if let folder {
            url = url.appendingPathComponent(DownloadPathHelper.sanitizedFolderComponent(folder), isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func upsertDownload(_ item: DownloadItem) {
        if let index = downloads.firstIndex(where: { $0.id == item.id }) {
            downloads[index] = item
        } else {
            downloads.insert(item, at: 0)
            if downloads.count > 100 {
                downloads.removeLast(downloads.count - 100)
            }
        }
    }

    func attachCDPDownloadMonitor(for profileID: UUID, runtime: BrowserInstanceRuntime) async {
        await closeCDPDownloadMonitor(for: profileID)
        guard let wsString = runtime.versionInfo?.webSocketDebuggerUrl,
              let wsURL = URL(string: wsString) else {
            return
        }
        let dir = resolveDownloadDirectory(for: profileID)
        let name = profile(profileID)?.name ?? "Chromium"
        let monitor = CDPDownloadMonitor(
            profileID: profileID,
            profileName: name,
            browserWSURL: wsURL,
            downloadDirectory: dir,
            onUpdate: { [weak self] item in
                Task { @MainActor [weak self] in
                    self?.upsertDownload(item)
                }
            }
        )
        cdpDownloadMonitors[profileID] = monitor
        try? await monitor.start()
    }

    func closeCDPDownloadMonitor(for profileID: UUID) async {
        guard let monitor = cdpDownloadMonitors.removeValue(forKey: profileID) else { return }
        await monitor.close()
    }

    func closeAllCDPDownloadMonitors() async {
        let monitors = Array(cdpDownloadMonitors.values)
        cdpDownloadMonitors.removeAll()
        for monitor in monitors {
            await monitor.close()
        }
    }

    func cancelDownload(_ item: DownloadItem) {
        guard item.status == .inProgress else { return }
        switch item.sourceKind {
        case .embeddedWebKit:
            embeddedBrowserManager.cancelDownload(id: item.id)
        case .localChromium:
            if let profileID = item.profileID, let monitor = cdpDownloadMonitors[profileID] {
                Task { await monitor.cancelDownload(guid: item.id) }
            }
        case .dockerNode:
            break
        }
    }

    func revealDownload(_ item: DownloadItem) {
        guard let path = item.destinationPath else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func openDownload(_ item: DownloadItem) {
        guard let path = item.destinationPath else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    func clearCompletedDownloads() {
        downloads.removeAll { $0.status != .inProgress }
    }

    func openDownloadsFolder() {
        let dir = resolveDownloadDirectory(for: nil)
        NSWorkspace.shared.open(dir)
    }

    // MARK: - 虚拟机式挂起、恢复与退出保护

    func suspend(_ id: UUID) async {
        guard !busyIDs.contains(id), runtime(id).status == .running, let profile = profile(id) else { return }
        busyIDs.insert(id)
        suspendingIDs.insert(id)
        defer {
            busyIDs.remove(id)
            suspendingIDs.remove(id)
        }
        guard let snapshot = await captureAndPersistInstanceSnapshot(for: profile, includeScreenshots: true, includeCookies: true, includeDetachedProcess: false) else {
            return
        }
        let savedScreenshot = screenshots[id]
        let savedScreenshotData = screenshotData[id]
        if embeddedBrowserManager.hasSession(for: id) {
            _ = embeddedBrowserManager.stop(profileID: id)
        } else {
            if activeStreamProfileID == id { await detachLiveStream() }
            await closeCDPDownloadMonitor(for: id)
            await processManager.stopInstance(profileID: id)
        }
        suspendedSnapshots[id] = snapshot
        if let savedScreenshot { screenshots[id] = savedScreenshot }
        if let savedScreenshotData { screenshotData[id] = savedScreenshotData }
        let savedTargets = snapshot.tabs.map { CDPTarget(id: $0.id, type: "page", title: $0.title, url: $0.url, webSocketDebuggerUrl: nil) }
        runtimes[id] = BrowserInstanceRuntime(
            profileID: id,
            status: .suspended,
            enginePath: profile.enginePath ?? settings.defaultEnginePath,
            targets: savedTargets,
            activeTargetID: snapshot.activeTabID,
            logs: runtimes[id]?.logs ?? []
        )
        await checkpointWorkspaceSession(includeScreenshots: false, includeCookies: false)
    }

    func suspendAll() async {
        let runningIDs = profiles.filter { runtime($0.id).status == .running }.map(\.id)
        for id in runningIDs {
            await suspend(id)
        }
    }

    func resumeAllSuspended() async {
        let suspended = profiles.filter { runtime($0.id).status == .suspended }
        for profile in suspended {
            if let snapshot = suspendedSnapshots[profile.id] {
                await resumeFromSnapshot(profile, snapshot: snapshot)
            } else {
                await start(profile)
            }
        }
    }

    func resumeFromSnapshot(_ profile: BrowserProfile, snapshot: SuspendedInstanceSnapshot) async {
        guard !busyIDs.contains(profile.id) else { return }
        guard let engine = engine(for: profile) else {
            errorMessage = "找不到可用浏览器引擎，无法唤醒“\(profile.name)”。"
            return
        }
        busyIDs.insert(profile.id)
        defer { busyIDs.remove(profile.id) }
        suspendedSnapshots.removeValue(forKey: profile.id)

        if engine.isEmbedded {
            if runtime(profile.id).status.isActive {
                await closeCDPDownloadMonitor(for: profile.id)
                await processManager.stopInstance(profileID: profile.id)
            }
            var states: [String: Data] = [:]
            for tab in snapshot.tabs {
                if let file = tab.interactionStateFile,
                   let data = profileStore.loadSuspendedArtifact(profileID: profile.id, filename: file) {
                    states[tab.id] = data
                }
            }
            let cookies = profile.dataDirMode == .persistent
                ? profileStore.loadSessionCookies(for: profile.id)
                : []
            let runtime = await embeddedBrowserManager.startRestored(
                profile: profile,
                snapshot: snapshot,
                interactionStates: states,
                sessionCookies: cookies
            )
            runtimes[profile.id] = runtime
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1200))
                guard !Task.isCancelled, let self, self.embeddedBrowserManager.hasSession(for: profile.id) else { return }
                await self.capture(profile.id, reportErrors: false)
            }
            return
        }

        if embeddedBrowserManager.hasSession(for: profile.id) {
            _ = embeddedBrowserManager.stop(profileID: profile.id)
        }
        do {
            var launchProfile = profile
            if let firstURL = snapshot.tabs.first?.url, !firstURL.isEmpty {
                launchProfile.initialURL = firstURL
            }
            let result = try await processManager.startInstance(profile: launchProfile, engine: engine, settings: settings)
            runtimes[profile.id] = result
            await attachCDPDownloadMonitor(for: profile.id, runtime: result)
            if let port = result.debugPort, snapshot.tabs.count > 1 {
                for extraTab in snapshot.tabs.dropFirst() {
                    if let targetURL = LaunchArgumentsBuilder.normalizedURLString(extraTab.url) {
                        _ = try? await cdpClient.createTarget(port: port, url: targetURL)
                    }
                }
                try? await refreshTargets(profile.id)
                if let activeID = snapshot.activeTabID,
                   let activeTab = snapshot.tabs.first(where: { $0.id == activeID }) {
                    let pages = pageTargets(profile.id)
                    let matched = pages.first(where: { $0.url == activeTab.url })
                        ?? snapshot.tabs.firstIndex(where: { $0.id == activeID }).flatMap { idx in
                            pages.indices.contains(idx) ? pages[idx] : nil
                        }
                    if let matched {
                        try? await cdpClient.activateTarget(port: port, targetId: matched.id)
                        await processManager.updateActiveTarget(profileID: profile.id, targetID: matched.id)
                        runtimes[profile.id]?.activeTargetID = matched.id
                    }
                }
            }
            await capture(profile.id, reportErrors: false)
        } catch {
            report(error)
        }
    }

    func restoreWorkspaceSessionOnLaunch() async {
        guard let workspace = try? profileStore.loadWorkspaceSession() else { return }
        overviewLiveGrid = workspace.overviewLiveGrid
        switch workspace.selectedWorkspaceKind {
        case "instance":
            if let sid = workspace.selectedProfileID, profiles.contains(where: { $0.id == sid }) {
                selection = .instance(sid)
            } else {
                selection = .overview
            }
        default:
            selection = .overview
        }
        profileStore.pruneSuspendedArtifacts(keeping: Set(profiles.map(\.id)))

        for item in workspace.instances where item.wasRunning {
            guard let profile = profiles.first(where: { $0.id == item.profileID }) else { continue }
            if let file = item.previewImageFile,
               let previewData = profileStore.loadSuspendedArtifact(profileID: profile.id, filename: file),
               let image = NSImage(data: previewData) {
                screenshots[profile.id] = image
                screenshotData[profile.id] = previewData
            }
            if !item.isEmbedded,
               let pid = item.detachedPID,
               let port = item.detachedDebugPort,
               let enginePath = item.detachedEnginePath,
               let dataDir = item.detachedDataDir {
                if let reattached = try? await processManager.reattachInstance(profile: profile, pid: pid, port: port, enginePath: enginePath, dataDir: dataDir) {
                    runtimes[profile.id] = reattached
                    await attachCDPDownloadMonitor(for: profile.id, runtime: reattached)
                    await capture(profile.id, reportErrors: false)
                    continue
                }
            }
            if settings.lazyWakeSuspendedOnLaunch {
                suspendedSnapshots[profile.id] = item
                let savedTargets = item.tabs.map { CDPTarget(id: $0.id, type: "page", title: $0.title, url: $0.url, webSocketDebuggerUrl: nil) }
                runtimes[profile.id] = BrowserInstanceRuntime(
                    profileID: profile.id,
                    status: .suspended,
                    enginePath: profile.enginePath ?? settings.defaultEnginePath,
                    targets: savedTargets,
                    activeTargetID: item.activeTabID
                )
            } else {
                await resumeFromSnapshot(profile, snapshot: item)
            }
        }
    }

    func checkpointWorkspaceSession(includeScreenshots: Bool, includeCookies: Bool, includeDetachedProcess: Bool = false) async {
        var instances: [SuspendedInstanceSnapshot] = []
        for profile in profiles {
            if let snapshot = await captureAndPersistInstanceSnapshot(
                for: profile,
                includeScreenshots: includeScreenshots,
                includeCookies: includeCookies,
                includeDetachedProcess: includeDetachedProcess
            ) {
                instances.append(snapshot)
            }
        }
        let kind: String
        let selectedPID: UUID?
        switch selection {
        case .docker:
            kind = "docker"
            selectedPID = nil
        case .instance(let id):
            kind = "instance"
            selectedPID = id
        case .overview, nil:
            kind = "overview"
            selectedPID = nil
        }
        let workspace = WorkspaceSessionSnapshot(
            selectedWorkspaceKind: kind,
            selectedProfileID: selectedPID,
            overviewLiveGrid: overviewLiveGrid,
            instances: instances,
            savedAt: Date()
        )
        try? profileStore.saveWorkspaceSession(workspace)
    }

    private func captureAndPersistInstanceSnapshot(
        for profile: BrowserProfile,
        includeScreenshots: Bool,
        includeCookies: Bool,
        includeDetachedProcess: Bool
    ) async -> SuspendedInstanceSnapshot? {
        let id = profile.id
        if embeddedBrowserManager.hasSession(for: id) {
            guard let capture = await embeddedBrowserManager.captureState(for: id, includePreview: includeScreenshots, includeCookies: includeCookies) else {
                return nil
            }
            for (tabID, stateData) in capture.interactionStates {
                try? profileStore.saveSuspendedArtifact(stateData, profileID: id, filename: "tab-\(tabID).state")
            }
            if includeCookies && profile.dataDirMode == .persistent {
                try? profileStore.saveSessionCookies(capture.sessionCookies, for: id)
            }
            var previewFile: String?
            if let png = capture.previewPNG ?? screenshotData[id] {
                try? profileStore.saveSuspendedArtifact(png, profileID: id, filename: "preview.png")
                if let img = NSImage(data: png) {
                    screenshots[id] = img
                    screenshotData[id] = png
                }
                previewFile = "preview.png"
            }
            return SuspendedInstanceSnapshot(
                profileID: id,
                wasRunning: true,
                isEmbedded: true,
                tabs: capture.tabs,
                activeTabID: capture.activeTabID,
                previewImageFile: previewFile,
                suspendedAt: Date()
            )
        }

        let rt = runtime(id)
        if rt.status == .running {
            let pages = rt.targets.filter { $0.type == "page" }.map {
                SavedTabSnapshot(id: $0.id, title: $0.title, url: $0.url, interactionStateFile: nil)
            }
            var previewFile: String?
            if includeScreenshots {
                if screenshotData[id] == nil {
                    await capture(id, reportErrors: false)
                }
                if let png = screenshotData[id] {
                    try? profileStore.saveSuspendedArtifact(png, profileID: id, filename: "preview.png")
                    previewFile = "preview.png"
                }
            } else if screenshotData[id] != nil {
                previewFile = "preview.png"
            }
            let keepAlive = includeDetachedProcess && settings.keepChromiumRunningOnQuit
            return SuspendedInstanceSnapshot(
                profileID: id,
                wasRunning: true,
                isEmbedded: false,
                tabs: pages,
                activeTabID: rt.activeTargetID,
                previewImageFile: previewFile,
                suspendedAt: Date(),
                detachedPID: keepAlive ? rt.pid : nil,
                detachedDebugPort: keepAlive ? rt.debugPort : nil,
                detachedEnginePath: keepAlive ? rt.enginePath : nil,
                detachedDataDir: keepAlive ? rt.effectiveDataDir : nil
            )
        }

        if rt.status == .suspended, let existing = suspendedSnapshots[id] {
            return existing
        }
        return nil
    }

    func prepareForTermination() async {
        guard !isTerminating else { return }
        isTerminating = true
        pollingTask?.cancel()
        pollingTask = nil
        await checkpointWorkspaceSession(
            includeScreenshots: true,
            includeCookies: true,
            includeDetachedProcess: settings.keepChromiumRunningOnQuit
        )
        await detachLiveStream()
        await closeAllCDPDownloadMonitors()
        if settings.keepChromiumRunningOnQuit {
            await processManager.detachAllWithoutTerminating()
        } else {
            await processManager.stopAll()
        }
        embeddedBrowserManager.stopAll()
    }
}
