import Foundation
import HeadlessHubCore

struct PortRangeInfo: Codable, Sendable {
    var start: Int
    var end: Int
}

struct DockerHealthInfo: Codable, Sendable {
    var ok: Bool
    var chromiumPath: String?
    var chromiumVersion: String?
    var runningCount: Int
    var totalCount: Int
    var portRange: PortRangeInfo?
}

struct DockerBrowserInstance: Identifiable, Codable, Sendable {
    var id: String
    var name: String
    var group: String
    var initialURL: String
    var viewport: ViewportSize
    var status: String
    var pid: Int32?
    var debugPort: Int?
    var cdpHttpUrl: String?
    var wsUrl: String?
    var targets: [CDPTarget]
    var lastError: String?
    var startedAt: String?
    var logCount: Int?

    var isRunning: Bool { status == "running" }
    var isActive: Bool { ["running", "starting", "stopping"].contains(status) }
    var statusLabel: String {
        switch status {
        case "running": "运行中"
        case "starting": "启动中"
        case "stopping": "停止中"
        case "error": "出错"
        case "stopped": "已停止"
        default: status
        }
    }
}

struct DockerEvalResponse: Codable, Sendable {
    var ok: Bool
    var type: String?
    var valueJSON: String?
    var description: String?
    var isError: Bool
    var exceptionText: String?
}

struct DockerLogEntry: Codable, Sendable {
    var id: String?
    var timestamp: String?
    var stream: String
    var message: String
}

struct DockerDownloadFile: Identifiable, Codable, Sendable, Equatable {
    var name: String
    var size: Int64
    var modifiedAt: String?

    var id: String { name }
}

enum DockerBridgeError: LocalizedError, Sendable {
    case invalidAddress
    case invalidResponse
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .invalidAddress: "请输入有效的 Docker 节点 HTTP 或 HTTPS 地址。"
        case .invalidResponse: "Docker 节点返回了无效响应。"
        case let .http(status, message): "Docker 节点请求失败（\(status)）：\(message)"
        }
    }
}

struct DockerBridgeClient: Sendable {
    static let defaultBaseURL = URL(string: "http://127.0.0.1:18787")!

    func health(baseURL: URL = Self.defaultBaseURL) async throws -> DockerHealthInfo {
        try await decode(DockerHealthInfo.self, baseURL: baseURL, path: ["api", "health"])
    }

    func listInstances(baseURL: URL = Self.defaultBaseURL) async throws -> [DockerBrowserInstance] {
        try await decode(InstancesResponse.self, baseURL: baseURL, path: ["api", "instances"]).instances
    }

    func createBatch(baseURL: URL = Self.defaultBaseURL, namePrefix: String, count: Int, startIndex: Int, initialURL: String, viewport: ViewportSize, startImmediately: Bool) async throws -> [DockerBrowserInstance] {
        let body = BatchRequest(namePrefix: namePrefix, count: count, startIndex: startIndex, initialURL: initialURL, viewport: viewport, startImmediately: startImmediately)
        return try await decode(InstancesResponse.self, baseURL: baseURL, path: ["api", "instances", "batch"], method: "POST", body: JSONEncoder().encode(body)).instances
    }

    func startInstance(baseURL: URL = Self.defaultBaseURL, id: String) async throws {
        try await command(baseURL: baseURL, path: instancePath(id, "start"))
    }

    func stopInstance(baseURL: URL = Self.defaultBaseURL, id: String) async throws {
        try await command(baseURL: baseURL, path: instancePath(id, "stop"))
    }

    func deleteInstance(baseURL: URL = Self.defaultBaseURL, id: String) async throws {
        try await command(baseURL: baseURL, path: ["api", "instances", id], method: "DELETE")
    }

    func startAll(baseURL: URL = Self.defaultBaseURL) async throws {
        try await command(baseURL: baseURL, path: ["api", "instances", "start-all"])
    }

    func stopAll(baseURL: URL = Self.defaultBaseURL) async throws {
        try await command(baseURL: baseURL, path: ["api", "instances", "stop-all"])
    }

    func navigate(baseURL: URL = Self.defaultBaseURL, id: String, url: String) async throws {
        try await command(baseURL: baseURL, path: instancePath(id, "navigate"), body: JSONEncoder().encode(["url": url]))
    }

    func captureScreenshot(baseURL: URL = Self.defaultBaseURL, id: String) async throws -> Data {
        try await request(baseURL: baseURL, path: instancePath(id, "screenshot"))
    }

    func evalJS(baseURL: URL = Self.defaultBaseURL, id: String, expression: String) async throws -> DockerEvalResponse {
        try await decode(DockerEvalResponse.self, baseURL: baseURL, path: instancePath(id, "eval"), method: "POST", body: JSONEncoder().encode(["expression": expression]))
    }

    func click(baseURL: URL = Self.defaultBaseURL, id: String, x: Double, y: Double) async throws {
        try await command(baseURL: baseURL, path: instancePath(id, "click"), body: JSONEncoder().encode(["x": x, "y": y]))
    }

    func insertText(baseURL: URL = Self.defaultBaseURL, id: String, text: String, pressEnter: Bool) async throws {
        try await command(baseURL: baseURL, path: instancePath(id, "type"), body: JSONEncoder().encode(TextRequest(text: text, pressEnter: pressEnter)))
    }

    func logs(baseURL: URL = Self.defaultBaseURL, id: String) async throws -> [DockerLogEntry] {
        try await decode(LogsResponse.self, baseURL: baseURL, path: instancePath(id, "logs")).logs
    }

    func listDownloads(baseURL: URL = Self.defaultBaseURL, id: String) async throws -> [DockerDownloadFile] {
        try await decode(DownloadsResponse.self, baseURL: baseURL, path: instancePath(id, "downloads")).files
    }

    func downloadFile(baseURL: URL = Self.defaultBaseURL, id: String, filename: String) async throws -> Data {
        try await request(baseURL: baseURL, path: ["api", "instances", id, "downloads", filename])
    }

    private func instancePath(_ id: String, _ action: String) -> [String] { ["api", "instances", id, action] }

    private func command(baseURL: URL, path: [String], method: String = "POST", body: Data? = nil) async throws {
        let response = try await decode(CommandResponse.self, baseURL: baseURL, path: path, method: method, body: body)
        guard response.ok else { throw DockerBridgeError.http(200, response.error ?? "操作未完成") }
    }

    private func decode<Value: Decodable & Sendable>(_ type: Value.Type, baseURL: URL, path: [String], method: String = "GET", body: Data? = nil) async throws -> Value {
        let data = try await request(baseURL: baseURL, path: path, method: method, body: body)
        return try JSONDecoder().decode(type, from: data)
    }

    private func request(baseURL: URL, path: [String], method: String = "GET", body: Data? = nil) async throws -> Data {
        guard ["http", "https"].contains(baseURL.scheme?.lowercased() ?? ""), baseURL.host != nil,
              var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { throw DockerBridgeError.invalidAddress }
        components.query = nil
        components.fragment = nil
        guard let root = components.url else { throw DockerBridgeError.invalidAddress }
        let url = path.reduce(root) { $0.appendingPathComponent($1) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = path.last == "health" ? 4 : 60
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json, image/png, */*", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DockerBridgeError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let error = try? JSONDecoder().decode(CommandResponse.self, from: data)
            throw DockerBridgeError.http(http.statusCode, error?.error ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
        return data
    }

    private struct InstancesResponse: Decodable, Sendable { var instances: [DockerBrowserInstance] }
    private struct LogsResponse: Decodable, Sendable { var logs: [DockerLogEntry] }
    private struct DownloadsResponse: Decodable, Sendable { var files: [DockerDownloadFile] }
    private struct CommandResponse: Decodable, Sendable { var ok: Bool; var error: String? }
    private struct TextRequest: Encodable { var text: String; var pressEnter: Bool }
    private struct BatchRequest: Encodable {
        var namePrefix: String
        var count: Int
        var startIndex: Int
        var initialURL: String
        var viewport: ViewportSize
        var startImmediately: Bool
    }
}
