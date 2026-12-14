import Foundation

public enum BrowserEngineKind: String, Codable, CaseIterable, Sendable, Hashable {
    case embeddedWebKit
    case chromeHeadlessShell
    case chromeForTesting
    case googleChrome
    case microsoftEdge
    case brave
    case chromium
    case custom

    public var displayName: String {
        switch self {
        case .embeddedWebKit: "内置原生浏览器（WebKit）"
        case .chromeHeadlessShell: "Chrome 无头专用版"
        case .chromeForTesting: "Chrome 测试版"
        case .googleChrome: "Google Chrome 浏览器"
        case .microsoftEdge: "微软 Edge 浏览器"
        case .brave: "Brave 浏览器"
        case .chromium: "Chromium 浏览器"
        case .custom: "自定义浏览器"
        }
    }

    public var shortLabel: String {
        switch self {
        case .embeddedWebKit: "内置浏览器"
        case .chromeHeadlessShell: "无头版"
        case .chromeForTesting: "测试版"
        case .googleChrome: "Chrome"
        case .microsoftEdge: "Edge"
        case .brave: "Brave"
        case .chromium: "Chromium"
        case .custom: "自定义"
        }
    }
}

public struct BrowserEngine: Identifiable, Codable, Equatable, Hashable, Sendable {
    public static let embeddedWebKitPath = "builtin://webkit"

    public var id: String
    public var name: String
    public var kind: BrowserEngineKind
    public var executablePath: String
    public var version: String?
    public var isHeadlessOnly: Bool
    public var isAvailable: Bool

    public var isEmbedded: Bool { kind == .embeddedWebKit }

    public static var embeddedWebKit: BrowserEngine {
        let safariVersion = Self.installedSafariVersion()
        return BrowserEngine(
            id: embeddedWebKitPath,
            name: "内置原生浏览器（WebKit）",
            kind: .embeddedWebKit,
            executablePath: embeddedWebKitPath,
            version: safariVersion.map { "Safari \($0) 内核" } ?? "WebKit 原生内核",
            isHeadlessOnly: false,
            isAvailable: true
        )
    }

    public static func installedSafariVersion() -> String? {
        let plistURL = URL(fileURLWithPath: "/Applications/Safari.app/Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let values = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
              let version = values["CFBundleShortVersionString"] as? String,
              !version.isEmpty else {
            return nil
        }
        return version
    }

    public init(
        id: String,
        name: String,
        kind: BrowserEngineKind,
        executablePath: String,
        version: String? = nil,
        isHeadlessOnly: Bool = false,
        isAvailable: Bool = true
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.executablePath = executablePath
        self.version = version
        self.isHeadlessOnly = isHeadlessOnly
        self.isAvailable = isAvailable
    }
}
