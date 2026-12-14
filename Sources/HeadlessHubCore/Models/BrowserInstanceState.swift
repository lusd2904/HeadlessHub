import Foundation

public enum InstanceStatus: String, Codable, Equatable, Hashable, Sendable {
    case stopped
    case suspended
    case starting
    case running
    case stopping
    case error

    public var displayName: String {
        switch self {
        case .stopped: "已停止"
        case .suspended: "已挂起"
        case .starting: "启动中"
        case .running: "运行中"
        case .stopping: "停止中"
        case .error: "发生错误"
        }
    }

    public var isActive: Bool {
        switch self {
        case .starting, .running, .stopping: true
        case .stopped, .suspended, .error: false
        }
    }

    public var canStart: Bool { !isActive }
    public var canStop: Bool { self == .starting || self == .running }
}

public enum LogStream: String, Codable, Equatable, Hashable, Sendable {
    case stdout
    case stderr
    case system
}

public struct InstanceLogEntry: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var timestamp: Date
    public var stream: LogStream
    public var message: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        stream: LogStream = .system,
        message: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.stream = stream
        self.message = message
    }
}

public struct ProcessMetrics: Codable, Equatable, Hashable, Sendable {
    public var memoryMB: Double
    public var cpuPercent: Double
    public var updatedAt: Date

    public init(memoryMB: Double = 0, cpuPercent: Double = 0, updatedAt: Date = Date()) {
        self.memoryMB = memoryMB
        self.cpuPercent = cpuPercent
        self.updatedAt = updatedAt
    }
}

public struct BrowserInstanceRuntime: Identifiable, Equatable, Sendable {
    public var id: UUID { profileID }
    public var profileID: UUID
    public var status: InstanceStatus
    public var pid: Int32?
    public var debugPort: Int?
    public var enginePath: String?
    public var effectiveDataDir: String?
    public var launchCommand: [String]
    public var startedAt: Date?
    public var exitCode: Int32?
    public var lastError: String?
    public var versionInfo: CDPVersionInfo?
    public var targets: [CDPTarget]
    public var activeTargetID: String?
    public var metrics: ProcessMetrics?
    public var logs: [InstanceLogEntry]

    public init(
        profileID: UUID,
        status: InstanceStatus = .stopped,
        pid: Int32? = nil,
        debugPort: Int? = nil,
        enginePath: String? = nil,
        effectiveDataDir: String? = nil,
        launchCommand: [String] = [],
        startedAt: Date? = nil,
        exitCode: Int32? = nil,
        lastError: String? = nil,
        versionInfo: CDPVersionInfo? = nil,
        targets: [CDPTarget] = [],
        activeTargetID: String? = nil,
        metrics: ProcessMetrics? = nil,
        logs: [InstanceLogEntry] = []
    ) {
        self.profileID = profileID
        self.status = status
        self.pid = pid
        self.debugPort = debugPort
        self.enginePath = enginePath
        self.effectiveDataDir = effectiveDataDir
        self.launchCommand = launchCommand
        self.startedAt = startedAt
        self.exitCode = exitCode
        self.lastError = lastError
        self.versionInfo = versionInfo
        self.targets = targets
        self.activeTargetID = activeTargetID
        self.metrics = metrics
        self.logs = logs
    }
}
