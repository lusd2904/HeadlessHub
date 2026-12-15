import Foundation

public struct ViewportSize: Codable, Equatable, Hashable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public static let desktop1440 = ViewportSize(width: 1440, height: 900)
    public static let desktop1280 = ViewportSize(width: 1280, height: 720)
    public static let mobile390 = ViewportSize(width: 390, height: 844)
    public static let allPresets: [ViewportSize] = [.desktop1440, .desktop1280, .mobile390]
}

public enum DataDirMode: String, Codable, CaseIterable, Sendable, Hashable {
    case persistent
    case ephemeral

    public var displayName: String {
        switch self {
        case .persistent: "持久化目录"
        case .ephemeral: "临时目录"
        }
    }
}

public struct BrowserProfile: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var group: String
    public var enginePath: String?
    public var initialURL: String
    public var headless: Bool
    public var dataDirMode: DataDirMode
    public var customDataDir: String?
    public var preferredPort: Int?
    public var viewport: ViewportSize
    public var userAgent: String?
    public var proxyServer: String?
    public var ignoreCertificateErrors: Bool
    public var disableGPU: Bool
    public var extraArguments: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String = "新建配置",
        group: String = "默认分组",
        enginePath: String? = nil,
        initialURL: String = "https://hark.com",
        headless: Bool = false,
        dataDirMode: DataDirMode = .persistent,
        customDataDir: String? = nil,
        preferredPort: Int? = nil,
        viewport: ViewportSize = .desktop1440,
        userAgent: String? = nil,
        proxyServer: String? = nil,
        ignoreCertificateErrors: Bool = false,
        disableGPU: Bool = false,
        extraArguments: String = "",
        createdAt: Date = Date(),
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.group = group
        self.enginePath = enginePath
        self.initialURL = initialURL
        self.headless = headless
        self.dataDirMode = dataDirMode
        self.customDataDir = customDataDir
        self.preferredPort = preferredPort
        self.viewport = viewport
        self.userAgent = userAgent
        self.proxyServer = proxyServer
        self.ignoreCertificateErrors = ignoreCertificateErrors
        self.disableGPU = disableGPU
        self.extraArguments = extraArguments
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }
}
