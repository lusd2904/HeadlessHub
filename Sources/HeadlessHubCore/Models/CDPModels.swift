import Foundation

public struct CDPVersionInfo: Codable, Equatable, Hashable, Sendable {
    public var browser: String?
    public var protocolVersion: String?
    public var userAgent: String?
    public var v8Version: String?
    public var webKitVersion: String?
    public var webSocketDebuggerUrl: String?

    public init(
        browser: String? = nil,
        protocolVersion: String? = nil,
        userAgent: String? = nil,
        v8Version: String? = nil,
        webKitVersion: String? = nil,
        webSocketDebuggerUrl: String? = nil
    ) {
        self.browser = browser
        self.protocolVersion = protocolVersion
        self.userAgent = userAgent
        self.v8Version = v8Version
        self.webKitVersion = webKitVersion
        self.webSocketDebuggerUrl = webSocketDebuggerUrl
    }

    private enum CodingKeys: String, CodingKey {
        case browser = "Browser"
        case protocolVersion = "Protocol-Version"
        case userAgent = "User-Agent"
        case v8Version = "V8-Version"
        case webKitVersion = "WebKit-Version"
        case webSocketDebuggerUrl
    }
}

public struct CDPTarget: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var type: String
    public var title: String
    public var url: String
    public var webSocketDebuggerUrl: String?
    public var devtoolsFrontendUrl: String?

    public init(
        id: String,
        type: String = "page",
        title: String = "",
        url: String = "about:blank",
        webSocketDebuggerUrl: String? = nil,
        devtoolsFrontendUrl: String? = nil
    ) {
        self.id = id
        self.type = type
        self.title = title
        self.url = url
        self.webSocketDebuggerUrl = webSocketDebuggerUrl
        self.devtoolsFrontendUrl = devtoolsFrontendUrl
    }
}

public struct CDPEvalResult: Codable, Equatable, Sendable {
    public var type: String
    public var subtype: String?
    public var description: String?
    public var valueJSON: String?
    public var isError: Bool
    public var exceptionText: String?

    public init(
        type: String,
        subtype: String? = nil,
        description: String? = nil,
        valueJSON: String? = nil,
        isError: Bool = false,
        exceptionText: String? = nil
    ) {
        self.type = type
        self.subtype = subtype
        self.description = description
        self.valueJSON = valueJSON
        self.isError = isError
        self.exceptionText = exceptionText
    }
}

public struct CDPNavigationEntry: Codable, Equatable, Hashable, Sendable {
    public var id: Int
    public var url: String
    public var title: String

    public init(id: Int, url: String, title: String) {
        self.id = id
        self.url = url
        self.title = title
    }
}

public struct CDPNavigationHistory: Codable, Equatable, Sendable {
    public var currentIndex: Int
    public var entries: [CDPNavigationEntry]

    public init(currentIndex: Int, entries: [CDPNavigationEntry]) {
        self.currentIndex = currentIndex
        self.entries = entries
    }
}

public enum CDPClientError: LocalizedError, Sendable, Equatable {
    case invalidURL(String)
    case httpError(statusCode: Int)
    case decodingFailed(String)
    case webSocketError(String)
    case rpcError(code: Int, message: String)
    case timeout(command: String)
    case targetUnavailable(String)
    case invalidResponse(String)
    case connectionClosed

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url): "无效的调试地址：\(url)"
        case .httpError(let statusCode): "调试服务请求失败，HTTP 状态码：\(statusCode)。"
        case .decodingFailed(let message): "无法解析调试服务响应：\(message)"
        case .webSocketError(let message): "WebSocket 连接错误：\(message)"
        case .rpcError(let code, let message): "调试命令执行失败（\(code)）：\(message)"
        case .timeout(let command): "调试命令执行超时：\(command)"
        case .targetUnavailable(let id): "调试目标不可用：\(id)"
        case .invalidResponse(let message): "调试服务返回无效响应：\(message)"
        case .connectionClosed: "调试连接已关闭。"
        }
    }
}
