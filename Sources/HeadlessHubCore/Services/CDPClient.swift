import Foundation

public final class CDPClient: CDPClientProtocol, Sendable {
    private let session: URLSession
    private let requestTimeout: TimeInterval

    public init(session: URLSession = .shared, requestTimeout: TimeInterval = 15) {
        self.session = session
        self.requestTimeout = requestTimeout.isFinite && requestTimeout > 0 ? requestTimeout : 15
    }

    public func fetchVersion(port: Int) async throws -> CDPVersionInfo {
        let data = try await request(port: port, path: "/json/version")
        return try decode(CDPVersionInfo.self, from: data)
    }

    public func listTargets(port: Int) async throws -> [CDPTarget] {
        let data = try await request(port: port, path: "/json/list")
        return try decode([CDPTarget].self, from: data)
    }

    public func createTarget(port: Int, url: String?) async throws -> CDPTarget {
        var query: String?
        if let url, !url.isEmpty {
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "&=+?#%")
            guard let encoded = url.addingPercentEncoding(withAllowedCharacters: allowed) else {
                throw CDPClientError.invalidURL(url)
            }
            query = encoded
        }
        do {
            let data = try await request(port: port, path: "/json/new", query: query, method: "PUT")
            return try decode(CDPTarget.self, from: data)
        } catch CDPClientError.httpError(statusCode: 405) {
            let data = try await request(port: port, path: "/json/new", query: query)
            return try decode(CDPTarget.self, from: data)
        }
    }

    public func closeTarget(port: Int, targetId: String) async throws {
        _ = try await request(port: port, path: "/json/close/" + escapedTargetID(targetId))
        for _ in 0..<20 {
            if let targets = try? await listTargets(port: port),
               !targets.contains(where: { $0.id == targetId }) {
                return
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    public func activateTarget(port: Int, targetId: String) async throws {
        _ = try await request(port: port, path: "/json/activate/" + escapedTargetID(targetId))
    }

    public func navigate(wsURL: URL, to url: String) async throws {
        try await withSession(wsURL) { cdp in
            _ = try? await cdp.send(method: "Page.enable", timeout: self.requestTimeout)
            let data = try await cdp.send(method: "Page.navigate", params: ["url": .string(url)], timeout: self.requestTimeout)
            let result = try self.decode([String: JSONValue].self, from: data)
            if let errorText = result["errorText"]?.string, !errorText.isEmpty {
                throw CDPClientError.rpcError(code: -32000, message: errorText)
            }
        }
    }

    public func reload(wsURL: URL, ignoreCache: Bool) async throws {
        try await withSession(wsURL) { cdp in
            _ = try await cdp.send(method: "Page.reload", params: ["ignoreCache": .bool(ignoreCache)], timeout: self.requestTimeout)
        }
    }

    public func goBack(wsURL: URL) async throws {
        try await navigateHistory(wsURL: wsURL, offset: -1)
    }

    public func goForward(wsURL: URL) async throws {
        try await navigateHistory(wsURL: wsURL, offset: 1)
    }

    public func captureScreenshot(wsURL: URL, format: String, quality: Int?) async throws -> Data {
        try await withSession(wsURL) { cdp in
            let jpeg = format.lowercased() == "jpeg"
            var params: [String: JSONValue] = [
                "format": .string(jpeg ? "jpeg" : "png"),
                "fromSurface": .bool(true),
                "optimizeForSpeed": .bool(true)
            ]
            if jpeg, let quality { params["quality"] = .integer(min(max(quality, 0), 100)) }
            let data = try await cdp.send(method: "Page.captureScreenshot", params: params, timeout: self.requestTimeout)
            let result = try self.decode([String: JSONValue].self, from: data)
            guard let base64 = result["data"]?.string,
                  let screenshot = Data(base64Encoded: base64), !screenshot.isEmpty else {
                throw CDPClientError.decodingFailed("截图响应没有有效的 base64 图像。")
            }
            return screenshot
        }
    }

    public func setViewport(wsURL: URL, width: Int, height: Int, deviceScaleFactor: Double, mobile: Bool) async throws {
        try await withSession(wsURL) { cdp in
            _ = try await cdp.send(method: "Emulation.setDeviceMetricsOverride", params: [
                "width": .integer(width), "height": .integer(height),
                "deviceScaleFactor": .number(deviceScaleFactor), "mobile": .bool(mobile)
            ], timeout: self.requestTimeout)
        }
    }

    public func evaluateJS(wsURL: URL, expression: String) async throws -> CDPEvalResult {
        try await withSession(wsURL) { cdp in
            let data = try await cdp.send(method: "Runtime.evaluate", params: [
                "expression": .string(expression), "returnByValue": .bool(true), "awaitPromise": .bool(true)
            ], timeout: self.requestTimeout)
            let response = try self.decode([String: JSONValue].self, from: data)
            guard let result = response["result"]?.object, let type = result["type"]?.string else {
                throw CDPClientError.invalidResponse("Runtime.evaluate 响应缺少结果类型。")
            }
            let exception = response["exceptionDetails"]?.object
            let exceptionDescription = exception?["exception"]?.object?["description"]?.string
            let exceptionText = exceptionDescription ?? exception?["text"]?.string
            var valueJSON: String?
            if let value = result["value"] {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                valueJSON = String(decoding: try encoder.encode(value), as: UTF8.self)
            } else if let value = result["unserializableValue"]?.string {
                valueJSON = value
            }
            return CDPEvalResult(
                type: type, subtype: result["subtype"]?.string,
                description: result["description"]?.string, valueJSON: valueJSON,
                isError: exception != nil, exceptionText: exceptionText
            )
        }
    }

    public func dispatchClick(wsURL: URL, x: Double, y: Double) async throws {
        try await withSession(wsURL) { cdp in
            for event in ["mouseMoved", "mousePressed", "mouseReleased"] {
                var params: [String: JSONValue] = ["type": .string(event), "x": .number(x), "y": .number(y)]
                if event != "mouseMoved" {
                    params["button"] = .string("left")
                    params["clickCount"] = .integer(1)
                }
                _ = try await cdp.send(method: "Input.dispatchMouseEvent", params: params, timeout: self.requestTimeout)
            }
        }
    }

    public func dispatchWheel(wsURL: URL, x: Double, y: Double, deltaX: Double, deltaY: Double) async throws {
        try await withSession(wsURL) { cdp in
            _ = try await cdp.send(method: "Input.dispatchMouseEvent", params: [
                "type": .string("mouseWheel"),
                "x": .number(x),
                "y": .number(y),
                "deltaX": .number(deltaX),
                "deltaY": .number(deltaY)
            ], timeout: self.requestTimeout)
        }
    }

    public func insertText(wsURL: URL, text: String) async throws {
        try await withSession(wsURL) { cdp in
            _ = try await cdp.send(method: "Input.insertText", params: ["text": .string(text)], timeout: self.requestTimeout)
        }
    }

    public func dispatchKeyPress(wsURL: URL, key: String, code: String, windowsVirtualKeyCode: Int) async throws {
        try await withSession(wsURL) { cdp in
            for event in ["keyDown", "keyUp"] {
                _ = try await cdp.send(method: "Input.dispatchKeyEvent", params: [
                    "type": .string(event), "key": .string(key), "code": .string(code),
                    "windowsVirtualKeyCode": .integer(windowsVirtualKeyCode),
                    "nativeVirtualKeyCode": .integer(windowsVirtualKeyCode)
                ], timeout: self.requestTimeout)
            }
        }
    }

    public func setDownloadBehavior(browserWSURL: URL, behavior: String, downloadPath: String, eventsEnabled: Bool) async throws {
        try await withSession(browserWSURL) { cdp in
            var params: [String: JSONValue] = [
                "behavior": .string(behavior),
                "eventsEnabled": .bool(eventsEnabled)
            ]
            if !downloadPath.isEmpty {
                params["downloadPath"] = .string(downloadPath)
            }
            _ = try await cdp.send(method: "Browser.setDownloadBehavior", params: params, timeout: self.requestTimeout)
        }
    }

    private func navigateHistory(wsURL: URL, offset: Int) async throws {
        try await withSession(wsURL) { cdp in
            let data = try await cdp.send(method: "Page.getNavigationHistory", timeout: self.requestTimeout)
            let history = try self.decode(CDPNavigationHistory.self, from: data)
            guard history.entries.indices.contains(history.currentIndex) else { return }
            let index = history.currentIndex + offset
            guard history.entries.indices.contains(index) else { return }
            _ = try await cdp.send(method: "Page.navigateToHistoryEntry", params: [
                "entryId": .integer(history.entries[index].id)
            ], timeout: self.requestTimeout)
        }
    }

    private func withSession<T: Sendable>(_ url: URL, operation: @Sendable (CDPSession) async throws -> T) async throws -> T {
        guard ["ws", "wss"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
            throw CDPClientError.invalidURL(url.absoluteString)
        }
        let cdp = CDPSession(session: session, url: url)
        do {
            let result = try await operation(cdp)
            await cdp.close()
            return result
        } catch {
            await cdp.close()
            throw error
        }
    }

    private func request(port: Int, path: String, query: String? = nil, method: String = "GET") async throws -> Data {
        guard (1...65535).contains(port) else { throw CDPClientError.invalidURL("127.0.0.1:\(port)") }
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = port
        components.percentEncodedPath = path
        components.percentEncodedQuery = query
        guard let url = components.url else { throw CDPClientError.invalidURL(path) }
        var request = URLRequest(url: url, timeoutInterval: min(requestTimeout, 10))
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await session.data(for: request, delegate: LocalCDPHTTPDelegate())
        guard let http = response as? HTTPURLResponse else {
            throw CDPClientError.invalidResponse("调试服务没有返回 HTTP 响应。")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw CDPClientError.httpError(statusCode: http.statusCode)
        }
        return data
    }

    private func escapedTargetID(_ targetID: String) throws -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard !targetID.isEmpty, let escaped = targetID.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw CDPClientError.targetUnavailable(targetID)
        }
        return escaped
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw CDPClientError.decodingFailed(error.localizedDescription) }
    }
}

private extension JSONValue {
    var string: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    var object: [String: JSONValue]? {
        guard case .object(let value) = self else { return nil }
        return value
    }
}

/// A debugging endpoint must never redirect HTTP requests to another host.
private final class LocalCDPHTTPDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
