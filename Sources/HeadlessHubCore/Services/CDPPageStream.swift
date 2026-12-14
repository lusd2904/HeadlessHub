import Foundation
import CoreGraphics
import ImageIO

public struct CDPScreencastFrame: @unchecked Sendable {
    public let jpegData: Data
    public let cgImage: CGImage?
    public let deviceWidth: Int
    public let deviceHeight: Int
    public let timestamp: Date

    public init(jpegData: Data, cgImage: CGImage?, deviceWidth: Int, deviceHeight: Int, timestamp: Date = Date()) {
        self.jpegData = jpegData
        self.cgImage = cgImage
        self.deviceWidth = deviceWidth
        self.deviceHeight = deviceHeight
        self.timestamp = timestamp
    }
}

private final class FrameDecodeWorker: @unchecked Sendable {
    private struct PendingFrame {
        let base64: String
        let width: Int
        let height: Int
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "headlesshub.cdp.frame-decode", qos: .userInteractive)
    private let continuation: AsyncStream<CDPScreencastFrame>.Continuation
    private var latest: PendingFrame?
    private var isProcessing = false
    private var stopped = false

    init(continuation: AsyncStream<CDPScreencastFrame>.Continuation) {
        self.continuation = continuation
    }

    func enqueue(base64: String, width: Int, height: Int) {
        let shouldDispatch: Bool = lock.withLock {
            guard !stopped else { return false }
            latest = PendingFrame(base64: base64, width: width, height: height)
            if isProcessing { return false }
            isProcessing = true
            return true
        }
        guard shouldDispatch else { return }
        queue.async { [weak self] in self?.drain() }
    }

    func stop() {
        lock.withLock {
            stopped = true
            latest = nil
        }
        continuation.finish()
    }

    private func drain() {
        while true {
            let next: PendingFrame? = lock.withLock {
                guard !stopped, let item = latest else {
                    isProcessing = false
                    return nil
                }
                latest = nil
                return item
            }
            guard let item = next else { return }
            guard let data = Data(base64Encoded: item.base64, options: .ignoreUnknownCharacters), !data.isEmpty else {
                continue
            }
            let image = Self.decodeCGImage(from: data)
            let isStillRunning = lock.withLock { !stopped }
            guard isStillRunning else { return }
            continuation.yield(CDPScreencastFrame(
                jpegData: data,
                cgImage: image,
                deviceWidth: item.width,
                deviceHeight: item.height
            ))
        }
    }

    private static func decodeCGImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldCache: true
        ]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }
}

public actor CDPPageStream {
    private let webSocketTask: URLSessionWebSocketTask
    private let frameStream: AsyncStream<CDPScreencastFrame>
    private let decodeWorker: FrameDecodeWorker
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    private var timeoutTasks: [Int: Task<Void, Never>] = [:]
    private var sendTasks: [Int: Task<Void, Never>] = [:]
    private var receiveTask: Task<Void, Never>?
    private var isClosed = false
    private var overrideViewportEnabled = true
    private var lastWidth = 1280
    private var lastHeight = 720
    private var lastScale = 1.0
    private var currentQuality = 78
    private var currentTargetFPS = 60

    public init(session: URLSession = .shared, wsURL: URL) {
        let task = session.webSocketTask(with: wsURL)
        task.maximumMessageSize = 32 * 1024 * 1024
        self.webSocketTask = task
        let (stream, continuation) = AsyncStream<CDPScreencastFrame>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.frameStream = stream
        self.decodeWorker = FrameDecodeWorker(continuation: continuation)
        task.resume()
    }

    public func frames() -> AsyncStream<CDPScreencastFrame> {
        frameStream
    }

    public func start(width: Int, height: Int, scale: Double, quality: Int = 78, targetFPS: Int = 60, overrideViewport: Bool = true) async throws {
        overrideViewportEnabled = overrideViewport
        currentQuality = quality
        currentTargetFPS = targetFPS
        lastWidth = max(100, width)
        lastHeight = max(100, height)
        lastScale = min(2.0, max(1.0, scale))
        ensureReceiveLoop()
        _ = try? await send(method: "Page.enable", timeout: 8)
        if overrideViewport {
            _ = try? await send(method: "Page.bringToFront", timeout: 8)
            _ = try? await send(method: "Emulation.setFocusEmulationEnabled", params: ["enabled": .bool(true)], timeout: 8)
            try await applyViewport(width: lastWidth, height: lastHeight, scale: lastScale)
        }
        try await startScreencast(width: lastWidth, height: lastHeight, scale: lastScale, quality: quality, targetFPS: targetFPS)
    }

    public func resize(width: Int, height: Int, scale: Double, quality: Int? = nil, targetFPS: Int? = nil) async {
        guard !isClosed else { return }
        if let quality { currentQuality = quality }
        if let targetFPS { currentTargetFPS = targetFPS }
        let safeW = max(100, width)
        let safeH = max(100, height)
        let safeScale = min(2.0, max(1.0, scale))
        guard safeW != lastWidth || safeH != lastHeight || abs(safeScale - lastScale) > 0.05 else { return }
        lastWidth = safeW
        lastHeight = safeH
        lastScale = safeScale
        if overrideViewportEnabled {
            _ = try? await applyViewport(width: safeW, height: safeH, scale: safeScale)
        }
        _ = try? await send(method: "Page.stopScreencast", timeout: 4)
        _ = try? await startScreencast(width: safeW, height: safeH, scale: safeScale, quality: currentQuality, targetFPS: currentTargetFPS)
    }

    public func setTargetFPS(_ fps: Int) async {
        guard !isClosed else { return }
        let changed = Self.everyNthFrame(for: fps) != Self.everyNthFrame(for: currentTargetFPS)
        currentTargetFPS = fps
        guard changed else { return }
        _ = try? await send(method: "Page.stopScreencast", timeout: 4)
        _ = try? await startScreencast(width: lastWidth, height: lastHeight, scale: lastScale, quality: currentQuality, targetFPS: currentTargetFPS)
    }

    public func sendMouseMove(x: Double, y: Double, buttons: Int = 0) async {
        guard !isClosed else { return }
        _ = try? await send(method: "Input.dispatchMouseEvent", params: [
            "type": .string("mouseMoved"),
            "x": .number(x),
            "y": .number(y),
            "buttons": .integer(buttons)
        ], timeout: 5)
    }

    public func sendMouseDown(x: Double, y: Double, button: String = "left", clickCount: Int = 1) async {
        guard !isClosed else { return }
        _ = try? await send(method: "Page.bringToFront", timeout: 3)
        if overrideViewportEnabled {
            _ = try? await send(method: "Emulation.setFocusEmulationEnabled", params: ["enabled": .bool(true)], timeout: 3)
        }
        _ = try? await send(method: "Input.dispatchMouseEvent", params: [
            "type": .string("mouseMoved"),
            "x": .number(x),
            "y": .number(y)
        ], timeout: 5)
        _ = try? await send(method: "Input.dispatchMouseEvent", params: [
            "type": .string("mousePressed"),
            "x": .number(x),
            "y": .number(y),
            "button": .string(button),
            "buttons": .integer(button == "right" ? 2 : 1),
            "clickCount": .integer(clickCount)
        ], timeout: 5)
    }

    public func sendMouseUp(x: Double, y: Double, button: String = "left", clickCount: Int = 1) async {
        guard !isClosed else { return }
        _ = try? await send(method: "Input.dispatchMouseEvent", params: [
            "type": .string("mouseReleased"),
            "x": .number(x),
            "y": .number(y),
            "button": .string(button),
            "buttons": .integer(0),
            "clickCount": .integer(clickCount)
        ], timeout: 5)
    }

    public func sendWheel(x: Double, y: Double, deltaX: Double, deltaY: Double) async {
        guard !isClosed else { return }
        _ = try? await send(method: "Input.dispatchMouseEvent", params: [
            "type": .string("mouseWheel"),
            "x": .number(x),
            "y": .number(y),
            "deltaX": .number(deltaX),
            "deltaY": .number(deltaY)
        ], timeout: 5)
    }

    public func sendInsertText(_ text: String) async {
        guard !isClosed, !text.isEmpty else { return }
        _ = try? await send(method: "Input.insertText", params: ["text": .string(text)], timeout: 5)
    }

    public func sendKeyPress(
        key: String,
        code: String,
        vkCode: Int,
        text: String? = nil,
        modifiers: Int = 0,
        commands: [String]? = nil
    ) async {
        guard !isClosed else { return }
        var downParams: [String: JSONValue] = [
            "type": .string("keyDown"),
            "key": .string(key),
            "code": .string(code),
            "windowsVirtualKeyCode": .integer(vkCode),
            "nativeVirtualKeyCode": .integer(vkCode),
            "modifiers": .integer(modifiers)
        ]
        if let text {
            downParams["text"] = .string(text)
            downParams["unmodifiedText"] = .string(text)
        }
        if let commands, !commands.isEmpty {
            downParams["commands"] = .array(commands.map(JSONValue.string))
        }
        _ = try? await send(method: "Input.dispatchKeyEvent", params: downParams, timeout: 5)
        _ = try? await send(method: "Input.dispatchKeyEvent", params: [
            "type": .string("keyUp"),
            "key": .string(key),
            "code": .string(code),
            "windowsVirtualKeyCode": .integer(vkCode),
            "nativeVirtualKeyCode": .integer(vkCode),
            "modifiers": .integer(modifiers)
        ], timeout: 5)
    }

    public func evaluateSelectionText() async -> String? {
        guard !isClosed else { return nil }
        guard let data = try? await send(method: "Runtime.evaluate", params: [
            "expression": .string("window.getSelection ? String(window.getSelection()) : ''"),
            "returnByValue": .bool(true)
        ], timeout: 3),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = dict["result"] as? [String: Any],
              let value = result["value"] as? String,
              !value.isEmpty else {
            return nil
        }
        return value
    }

    public func close() async {
        guard !isClosed else { return }
        _ = try? await send(method: "Page.stopScreencast", timeout: 1)
        forceClose()
    }

    private func forceClose() {
        guard !isClosed else { return }
        isClosed = true
        decodeWorker.stop()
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

    private static func everyNthFrame(for fps: Int) -> Int {
        if fps >= 60 { return 1 }
        if fps >= 30 { return 2 }
        return 4
    }

    private func applyViewport(width: Int, height: Int, scale: Double) async throws {
        let safeW = max(100, width)
        let safeH = max(100, height)
        let safeScale = min(2.0, max(1.0, scale))
        lastWidth = safeW
        lastHeight = safeH
        lastScale = safeScale
        _ = try await send(method: "Emulation.setDeviceMetricsOverride", params: [
            "width": .integer(safeW),
            "height": .integer(safeH),
            "deviceScaleFactor": .number(safeScale),
            "mobile": .bool(safeW < 600)
        ], timeout: 8)
    }

    private func startScreencast(width: Int, height: Int, scale: Double, quality: Int, targetFPS: Int) async throws {
        let safeScale = min(2.0, max(1.0, scale))
        let maxW = max(320, Int((Double(max(100, width)) * safeScale).rounded()))
        let maxH = max(240, Int((Double(max(100, height)) * safeScale).rounded()))
        _ = try await send(method: "Page.startScreencast", params: [
            "format": .string("jpeg"),
            "quality": .integer(min(100, max(30, quality))),
            "maxWidth": .integer(maxW),
            "maxHeight": .integer(maxH),
            "everyNthFrame": .integer(Self.everyNthFrame(for: targetFPS))
        ], timeout: 8)
    }

    private func ensureReceiveLoop() {
        guard receiveTask == nil, !isClosed else { return }
        receiveTask = Task { [weak self] in
            guard let self else { return }
            await self.receiveLoop()
        }
    }

    private func send(method: String, params: [String: JSONValue] = [:], timeout: TimeInterval = 15) async throws -> Data {
        try Task.checkCancellation()
        guard !isClosed else { throw CDPClientError.connectionClosed }
        ensureReceiveLoop()
        let id = nextID
        nextID += 1
        let payload = try JSONEncoder().encode(StreamRPCRequest(id: id, method: method, params: params))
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

    private func sendAck(sessionId: Int) {
        guard !isClosed else { return }
        let id = nextID
        nextID += 1
        let text = "{\"id\":\(id),\"method\":\"Page.screencastFrameAck\",\"params\":{\"sessionId\":\(sessionId)}}"
        Task { [webSocketTask] in
            try? await webSocketTask.send(.string(text))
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
                guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                if let method = root["method"] as? String,
                   method == "Page.screencastFrame",
                   let params = root["params"] as? [String: Any] {
                    if let sessionId = params["sessionId"] as? Int {
                        sendAck(sessionId: sessionId)
                    }
                    if let base64 = params["data"] as? String, !base64.isEmpty {
                        let meta = params["metadata"] as? [String: Any]
                        let devW = (meta?["deviceWidth"] as? NSNumber)?.intValue ?? lastWidth
                        let devH = (meta?["deviceHeight"] as? NSNumber)?.intValue ?? lastHeight
                        decodeWorker.enqueue(base64: base64, width: devW, height: devH)
                    }
                    continue
                }
                guard let id = root["id"] as? Int else { continue }
                if let errorObj = root["error"] as? [String: Any] {
                    let code = (errorObj["code"] as? NSNumber)?.intValue ?? -32000
                    let msg = errorObj["message"] as? String ?? "CDP 错误"
                    finish(id: id, result: .failure(CDPClientError.rpcError(code: code, message: msg)))
                } else if let resultObj = root["result"],
                          JSONSerialization.isValidJSONObject(resultObj),
                          let resultData = try? JSONSerialization.data(withJSONObject: resultObj) {
                    finish(id: id, result: .success(resultData))
                } else {
                    finish(id: id, result: .success(Data("{}".utf8)))
                }
            }
        } catch {
            forceClose()
        }
    }

    private func sendFailed(id: Int) {
        guard pending[id] != nil else { return }
        forceClose()
    }

    private func finish(id: Int, result: Result<Data, Error>) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        timeoutTasks.removeValue(forKey: id)?.cancel()
        sendTasks.removeValue(forKey: id)?.cancel()
        continuation.resume(with: result)
    }
}

private struct StreamRPCRequest: Encodable, Sendable {
    let id: Int
    let method: String
    let params: [String: JSONValue]
}
