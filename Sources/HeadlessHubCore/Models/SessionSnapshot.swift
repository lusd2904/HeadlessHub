import Foundation

public struct SavedTabSnapshot: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var url: String
    public var interactionStateFile: String?

    public init(
        id: String,
        title: String = "",
        url: String = "about:blank",
        interactionStateFile: String? = nil
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.interactionStateFile = interactionStateFile
    }
}

public struct SavedCookieSnapshot: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var value: String
    public var domain: String
    public var path: String
    public var expiresDate: Date?
    public var isSecure: Bool
    public var isHTTPOnly: Bool
    public var isSessionOnly: Bool
    public var version: Int
    public var sameSitePolicy: String?

    public init(
        name: String,
        value: String,
        domain: String,
        path: String = "/",
        expiresDate: Date? = nil,
        isSecure: Bool = false,
        isHTTPOnly: Bool = false,
        isSessionOnly: Bool = true,
        version: Int = 0,
        sameSitePolicy: String? = nil
    ) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expiresDate = expiresDate
        self.isSecure = isSecure
        self.isHTTPOnly = isHTTPOnly
        self.isSessionOnly = isSessionOnly
        self.version = version
        self.sameSitePolicy = sameSitePolicy
    }

    public init(cookie: HTTPCookie) {
        self.name = cookie.name
        self.value = cookie.value
        self.domain = cookie.domain
        self.path = cookie.path
        self.expiresDate = cookie.expiresDate
        self.isSecure = cookie.isSecure
        self.isHTTPOnly = cookie.isHTTPOnly
        self.isSessionOnly = cookie.isSessionOnly
        self.version = cookie.version
        self.sameSitePolicy = cookie.sameSitePolicy?.rawValue
    }

    public func toHTTPCookie() -> HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: value,
            .domain: domain,
            .path: path.isEmpty ? "/" : path,
            .version: String(version)
        ]
        if isSecure {
            properties[.secure] = "TRUE"
        }
        if isHTTPOnly {
            properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE"
        }
        if let expiresDate {
            properties[.expires] = expiresDate
        }
        if let sameSitePolicy, !sameSitePolicy.isEmpty {
            properties[.sameSitePolicy] = HTTPCookieStringPolicy(rawValue: sameSitePolicy)
        }
        return HTTPCookie(properties: properties)
    }
}

public struct SuspendedInstanceSnapshot: Codable, Equatable, Hashable, Sendable {
    public var profileID: UUID
    public var wasRunning: Bool
    public var isEmbedded: Bool
    public var tabs: [SavedTabSnapshot]
    public var activeTabID: String?
    public var previewImageFile: String?
    public var suspendedAt: Date
    public var detachedPID: Int32?
    public var detachedDebugPort: Int?
    public var detachedEnginePath: String?
    public var detachedDataDir: String?

    public init(
        profileID: UUID,
        wasRunning: Bool = true,
        isEmbedded: Bool = true,
        tabs: [SavedTabSnapshot] = [],
        activeTabID: String? = nil,
        previewImageFile: String? = nil,
        suspendedAt: Date = Date(),
        detachedPID: Int32? = nil,
        detachedDebugPort: Int? = nil,
        detachedEnginePath: String? = nil,
        detachedDataDir: String? = nil
    ) {
        self.profileID = profileID
        self.wasRunning = wasRunning
        self.isEmbedded = isEmbedded
        self.tabs = tabs
        self.activeTabID = activeTabID
        self.previewImageFile = previewImageFile
        self.suspendedAt = suspendedAt
        self.detachedPID = detachedPID
        self.detachedDebugPort = detachedDebugPort
        self.detachedEnginePath = detachedEnginePath
        self.detachedDataDir = detachedDataDir
    }
}

public struct WorkspaceSessionSnapshot: Codable, Equatable, Sendable {
    public var version: Int
    public var selectedWorkspaceKind: String
    public var selectedProfileID: UUID?
    public var overviewLiveGrid: Bool
    public var instances: [SuspendedInstanceSnapshot]
    public var savedAt: Date

    public init(
        version: Int = 1,
        selectedWorkspaceKind: String = "overview",
        selectedProfileID: UUID? = nil,
        overviewLiveGrid: Bool = false,
        instances: [SuspendedInstanceSnapshot] = [],
        savedAt: Date = Date()
    ) {
        self.version = version
        self.selectedWorkspaceKind = selectedWorkspaceKind
        self.selectedProfileID = selectedProfileID
        self.overviewLiveGrid = overviewLiveGrid
        self.instances = instances
        self.savedAt = savedAt
    }
}
