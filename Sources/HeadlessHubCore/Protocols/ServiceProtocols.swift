import Foundation

public protocol EngineDetecting: Sendable {
    func detectEngines(customPaths: [String]) async -> [BrowserEngine]
    func inspectEngine(at path: String) async -> BrowserEngine?
}

/// 同步存储操作的实现须自行保护共享状态，保证并发调用安全。
public protocol ProfileStoring: Sendable {
    func loadProfiles() throws -> [BrowserProfile]
    func saveProfiles(_ profiles: [BrowserProfile]) throws
    func loadSettings() throws -> AppSettings
    func saveSettings(_ settings: AppSettings) throws
    func loadWorkspaceSession() throws -> WorkspaceSessionSnapshot?
    func saveWorkspaceSession(_ snapshot: WorkspaceSessionSnapshot) throws
    func saveSuspendedArtifact(_ data: Data, profileID: UUID, filename: String) throws
    func loadSuspendedArtifact(profileID: UUID, filename: String) -> Data?
    func saveSessionCookies(_ cookies: [SavedCookieSnapshot], for profileID: UUID) throws
    func loadSessionCookies(for profileID: UUID) -> [SavedCookieSnapshot]
    func removeSuspendedArtifacts(for profileID: UUID)
    func pruneSuspendedArtifacts(keeping validProfileIDs: Set<UUID>)
    func persistentDataDirectory(for profileID: UUID, root: String) -> URL
    func ephemeralDataDirectory(for profileID: UUID) -> URL
    func removeDataDirectory(at url: URL) throws
}

/// 返回当前可用端口；实际绑定前仍应处理端口被其他进程占用的情况。
public protocol PortAllocating: Sendable {
    func allocatePort(preferred: Int?, range: ClosedRange<Int>, excluding: Set<Int>) throws -> Int
    func isPortAvailable(_ port: Int) -> Bool
    func releasePort(_ port: Int)
}

public protocol CDPClientProtocol: Sendable {
    func fetchVersion(port: Int) async throws -> CDPVersionInfo
    func listTargets(port: Int) async throws -> [CDPTarget]
    func createTarget(port: Int, url: String?) async throws -> CDPTarget
    func closeTarget(port: Int, targetId: String) async throws
    func activateTarget(port: Int, targetId: String) async throws
    func navigate(wsURL: URL, to url: String) async throws
    func reload(wsURL: URL, ignoreCache: Bool) async throws
    func goBack(wsURL: URL) async throws
    func goForward(wsURL: URL) async throws
    func captureScreenshot(wsURL: URL, format: String, quality: Int?) async throws -> Data
    func setViewport(wsURL: URL, width: Int, height: Int, deviceScaleFactor: Double, mobile: Bool) async throws
    func evaluateJS(wsURL: URL, expression: String) async throws -> CDPEvalResult
    func dispatchClick(wsURL: URL, x: Double, y: Double) async throws
    func dispatchWheel(wsURL: URL, x: Double, y: Double, deltaX: Double, deltaY: Double) async throws
    func insertText(wsURL: URL, text: String) async throws
    func dispatchKeyPress(wsURL: URL, key: String, code: String, windowsVirtualKeyCode: Int) async throws
    func setDownloadBehavior(browserWSURL: URL, behavior: String, downloadPath: String, eventsEnabled: Bool) async throws
}

public protocol BrowserProcessManaging: Sendable {
    func runtime(for profileID: UUID) async -> BrowserInstanceRuntime
    func allRuntimes() async -> [UUID: BrowserInstanceRuntime]
    func runtimeUpdates() async -> AsyncStream<BrowserInstanceRuntime>
    func startInstance(profile: BrowserProfile, engine: BrowserEngine, settings: AppSettings) async throws -> BrowserInstanceRuntime
    func reattachInstance(profile: BrowserProfile, pid: Int32, port: Int, enginePath: String, dataDir: String) async throws -> BrowserInstanceRuntime
    func stopInstance(profileID: UUID) async
    func restartInstance(profile: BrowserProfile, engine: BrowserEngine, settings: AppSettings) async throws -> BrowserInstanceRuntime
    func startAll(profiles: [BrowserProfile], engineResolver: @Sendable (BrowserProfile) -> BrowserEngine?, settings: AppSettings) async
    func stopAll() async
    func detachAllWithoutTerminating() async
    func refreshTargets(for profileID: UUID) async throws -> [CDPTarget]
    func updateActiveTarget(profileID: UUID, targetID: String?) async
    func refreshAllMetrics() async
    func clearLogs(for profileID: UUID) async
    /// 必须支持同步退出清理；actor 实现应提供并发安全的 nonisolated 方法。
    func terminateAllSynchronously()
}

public enum PortAllocatorError: LocalizedError, Sendable, Equatable {
    case invalidPort(Int)
    case invalidRange(start: Int, end: Int)
    case preferredPortUnavailable(Int)
    case noAvailablePort(start: Int, end: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidPort(let port): "端口号无效：\(port)，请输入 1 至 65535 之间的整数。"
        case .invalidRange(let start, let end): "端口范围无效：\(start) 至 \(end)。"
        case .preferredPortUnavailable(let port): "指定端口 \(port) 不可用。"
        case .noAvailablePort(let start, let end): "端口范围 \(start) 至 \(end) 内没有可用端口。"
        }
    }
}

public enum BrowserProcessError: LocalizedError, Sendable, Equatable {
    case alreadyRunning(UUID)
    case notRunning(UUID)
    case invalidExecutable(String)
    case invalidConfiguration(String)
    case dataDirectoryCreationFailed(path: String, message: String)
    case launchFailed(String)
    case startupTimeout
    case processExited(code: Int32)
    case missingDebugPort(UUID)

    public var errorDescription: String? {
        switch self {
        case .alreadyRunning(let id): "浏览器实例已启动：\(id)。"
        case .notRunning(let id): "浏览器实例尚未运行：\(id)。"
        case .invalidExecutable(let path): "浏览器可执行文件不可用：\(path)"
        case .invalidConfiguration(let message): "浏览器启动配置无效：\(message)"
        case .dataDirectoryCreationFailed(let path, let message): "无法创建数据目录 \(path)：\(message)"
        case .launchFailed(let message): "浏览器启动失败：\(message)"
        case .startupTimeout: "浏览器启动超时，调试服务未能及时就绪。"
        case .processExited(let code): "浏览器进程已退出，退出码：\(code)。"
        case .missingDebugPort(let id): "浏览器实例缺少调试端口：\(id)。"
        }
    }
}

public enum ProfileStoreError: LocalizedError, Sendable, Equatable {
    case readFailed(path: String, message: String)
    case writeFailed(path: String, message: String)
    case decodingFailed(path: String, message: String)
    case encodingFailed(String)
    case invalidDataDirectory(String)
    case removeDataDirectoryFailed(path: String, message: String)

    public var errorDescription: String? {
        switch self {
        case .readFailed(let path, let message): "无法读取配置文件 \(path)：\(message)"
        case .writeFailed(let path, let message): "无法保存配置文件 \(path)：\(message)"
        case .decodingFailed(let path, let message): "配置文件 \(path) 的内容无效：\(message)"
        case .encodingFailed(let message): "无法编码配置数据：\(message)"
        case .invalidDataDirectory(let path): "数据目录无效：\(path)"
        case .removeDataDirectoryFailed(let path, let message): "无法删除数据目录 \(path)：\(message)"
        }
    }
}
