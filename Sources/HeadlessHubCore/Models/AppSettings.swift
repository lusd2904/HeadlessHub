import Foundation

public struct AppSettings: Codable, Equatable, Sendable {
    public var defaultEnginePath: String?
    public var portRangeStart: Int
    public var portRangeEnd: Int
    public var dataRootDirectory: String
    public var autoRefreshIntervalSeconds: Double
    public var customEnginePaths: [String]
    public var confirmOnQuitWithRunningInstances: Bool
    public var enableGPUAcceleration: Bool
    public var defaultHeadlessMode: Bool
    public var restoreSessionOnLaunch: Bool
    public var lazyWakeSuspendedOnLaunch: Bool
    public var keepChromiumRunningOnQuit: Bool
    public var closeWindowHidesToMenuBar: Bool
    public var downloadDirectory: String
    public var organizeDownloadsByInstance: Bool

    enum CodingKeys: String, CodingKey {
        case defaultEnginePath
        case portRangeStart
        case portRangeEnd
        case dataRootDirectory
        case autoRefreshIntervalSeconds
        case customEnginePaths
        case confirmOnQuitWithRunningInstances
        case enableGPUAcceleration
        case defaultHeadlessMode
        case restoreSessionOnLaunch
        case lazyWakeSuspendedOnLaunch
        case keepChromiumRunningOnQuit
        case closeWindowHidesToMenuBar
        case downloadDirectory
        case organizeDownloadsByInstance
    }

    public init(
        defaultEnginePath: String? = nil,
        portRangeStart: Int = 9222,
        portRangeEnd: Int = 9399,
        dataRootDirectory: String = AppSettings.defaultDataRootDirectory(),
        autoRefreshIntervalSeconds: Double = 3.0,
        customEnginePaths: [String] = [],
        confirmOnQuitWithRunningInstances: Bool = false,
        enableGPUAcceleration: Bool = true,
        defaultHeadlessMode: Bool = false,
        restoreSessionOnLaunch: Bool = true,
        lazyWakeSuspendedOnLaunch: Bool = false,
        keepChromiumRunningOnQuit: Bool = false,
        closeWindowHidesToMenuBar: Bool = true,
        downloadDirectory: String = AppSettings.defaultDownloadDirectory(),
        organizeDownloadsByInstance: Bool = false
    ) {
        self.defaultEnginePath = defaultEnginePath
        self.portRangeStart = portRangeStart
        self.portRangeEnd = portRangeEnd
        self.dataRootDirectory = dataRootDirectory
        self.autoRefreshIntervalSeconds = autoRefreshIntervalSeconds
        self.customEnginePaths = customEnginePaths
        self.confirmOnQuitWithRunningInstances = confirmOnQuitWithRunningInstances
        self.enableGPUAcceleration = enableGPUAcceleration
        self.defaultHeadlessMode = defaultHeadlessMode
        self.restoreSessionOnLaunch = restoreSessionOnLaunch
        self.lazyWakeSuspendedOnLaunch = lazyWakeSuspendedOnLaunch
        self.keepChromiumRunningOnQuit = keepChromiumRunningOnQuit
        self.closeWindowHidesToMenuBar = closeWindowHidesToMenuBar
        self.downloadDirectory = downloadDirectory
        self.organizeDownloadsByInstance = organizeDownloadsByInstance
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.defaultEnginePath = try container.decodeIfPresent(String.self, forKey: .defaultEnginePath)
        self.portRangeStart = try container.decodeIfPresent(Int.self, forKey: .portRangeStart) ?? 9222
        self.portRangeEnd = try container.decodeIfPresent(Int.self, forKey: .portRangeEnd) ?? 9399
        self.dataRootDirectory = try container.decodeIfPresent(String.self, forKey: .dataRootDirectory) ?? AppSettings.defaultDataRootDirectory()
        self.autoRefreshIntervalSeconds = try container.decodeIfPresent(Double.self, forKey: .autoRefreshIntervalSeconds) ?? 3.0
        self.customEnginePaths = try container.decodeIfPresent([String].self, forKey: .customEnginePaths) ?? []
        self.confirmOnQuitWithRunningInstances = try container.decodeIfPresent(Bool.self, forKey: .confirmOnQuitWithRunningInstances) ?? false
        self.enableGPUAcceleration = try container.decodeIfPresent(Bool.self, forKey: .enableGPUAcceleration) ?? true
        self.defaultHeadlessMode = try container.decodeIfPresent(Bool.self, forKey: .defaultHeadlessMode) ?? false
        self.restoreSessionOnLaunch = try container.decodeIfPresent(Bool.self, forKey: .restoreSessionOnLaunch) ?? true
        self.lazyWakeSuspendedOnLaunch = try container.decodeIfPresent(Bool.self, forKey: .lazyWakeSuspendedOnLaunch) ?? false
        self.keepChromiumRunningOnQuit = try container.decodeIfPresent(Bool.self, forKey: .keepChromiumRunningOnQuit) ?? false
        self.closeWindowHidesToMenuBar = try container.decodeIfPresent(Bool.self, forKey: .closeWindowHidesToMenuBar) ?? true
        self.downloadDirectory = try container.decodeIfPresent(String.self, forKey: .downloadDirectory) ?? AppSettings.defaultDownloadDirectory()
        self.organizeDownloadsByInstance = try container.decodeIfPresent(Bool.self, forKey: .organizeDownloadsByInstance) ?? false
    }

    public static func defaultDataRootDirectory() -> String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("HeadlessHub", isDirectory: true)
            .appendingPathComponent("Data", isDirectory: true)
            .path
    }

    public static func defaultDownloadDirectory() -> String {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true).path
    }
}
