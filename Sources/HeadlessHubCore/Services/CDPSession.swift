import Foundation

/// A single DevTools connection. All continuation ownership stays on this actor.
public actor CDPSession {
    private let webSocketTask: URLSessionWebSocketTask
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    private var timeoutTasks: [Int: Task<Void, Never>] = [:]
    private var sendTasks: [Int: Task<Void, Never>] = [:]
    private var receiveTask: Task<Void, Never>?
    private var isClosed = false

    public init(session: URLSession = .shared, url: URL) {
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = 32 * 1024 * 1024
        webSocketTask = task
        task.resume()
    }

    func send(method: String, params: [String: JSONValue] = [:], timeout: TimeInterval = 15) async throws -> Data {
        try Task.checkCancellation()
        guard !isClosed else { throw CDPClientError.connectionClosed }
        if receiveTask == nil {
            receiveTask = Task { [weak self] in
                guard let self else { return }
                await self.receiveLoop()
            }
        }
        let id = nextID
        nextID += 1
        let payload = try JSONEncoder().encode(RPCRequest(id: id, method: method, params: params))
        let seconds = timeout.isFinite ? min(max(timeout, 0), 86_400) : 15
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending[id] = continuation
                sendTasks[id] = Task { [weak self, webSocketTask] in
                    do {
                        try await webSocketTask.send(.string(String(decoding: payload, as: UTF8.self)))
                    } catch {
                        await self?.sendFailed(id: id)
                    }
                }
                timeoutTasks[id] = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(seconds)) }
                    catch { return }
                    await self?.finish(id: id, result: .failure(CDPClientError.timeout(command: method)))
                }
            }
        } onCancel: {
            Task { await self.finish(id: id, result: .failure(CancellationError())) }
        }
    }

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        let continuations = Array(pending.values)
        pending.removeAll()
        for task in timeoutTasks.values { task.cancel() }
        for task in sendTasks.values { task.cancel() }
        timeoutTasks.removeAll()
        sendTasks.removeAll()
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask.cancel(with: .goingAway, reason: nil)
        for continuation in continuations {
            continuation.resume(throwing: CDPClientError.connectionClosed)
        }
    }

    private func receiveLoop() async {
        do {
            while !Task.isCancelled && !isClosed {
                let message = try await webSocketTask.receive()
                let data: Data
                switch message {
                case .data(let value): data = value
                case .string(let value): data = Data(value.utf8)
                @unknown default: continue
                }
                let response = try JSONDecoder().decode(RPCResponse.self, from: data)
                guard let id = response.id else { continue }
                if let error = response.error {
                    finish(id: id, result: .failure(CDPClientError.rpcError(code: error.code, message: error.message)))
                } else if let result = response.result {
                    do {
                        finish(id: id, result: .success(try JSONEncoder().encode(result)))
                    } catch {
                        finish(id: id, result: .failure(CDPClientError.decodingFailed(error.localizedDescription)))
                    }
                } else {
                    finish(id: id, result: .failure(CDPClientError.invalidResponse("JSON-RPC 响应缺少 result。")))
                }
            }
        } catch {
            close()
        }
    }

    private func sendFailed(id: Int) {
        guard pending[id] != nil else { return }
        close()
    }

    private func finish(id: Int, result: Result<Data, Error>) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        timeoutTasks.removeValue(forKey: id)?.cancel()
        sendTasks.removeValue(forKey: id)?.cancel()
        continuation.resume(with: result)
    }
}

indirect enum JSONValue: Codable, Sendable {
    case null
    case bool(Bool)
    case integer(Int)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Int.self) { self = .integer(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

private struct RPCRequest: Encodable, Sendable {
    let id: Int
    let method: String
    let params: [String: JSONValue]
}

private struct RPCResponse: Decodable, Sendable {
    let id: Int?
    let result: [String: JSONValue]?
    let error: RPCError?
}

private struct RPCError: Decodable, Sendable {
    let code: Int
    let message: String
}
