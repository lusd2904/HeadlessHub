import Foundation

public actor CDPDownloadMonitor {
    private struct ActiveDownload {
        var guid: String
        var suggestedFilename: String
        var sourceURL: String?
        var startedAt: Date
        var receivedBytes: Int64
        var totalBytes: Int64
    }

    private let profileID: UUID
    private let profileName: String
    private let browserWSURL: URL
    private let session: URLSession
    private var downloadDirectory: URL
    private let onUpdate: @Sendable (DownloadItem) -> Void

    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<Void, Error>] = [:]
    private var activeDownloads: [String: ActiveDownload] = [:]
    private var isClosed = false

    public init(
        profileID: UUID,
        profileName: String,
        browserWSURL: URL,
        downloadDirectory: URL,
        session: URLSession = .shared,
        onUpdate: @escaping @Sendable (DownloadItem) -> Void
    ) {
        self.profileID = profileID
        self.profileName = profileName
        self.browserWSURL = browserWSURL
        self.downloadDirectory = downloadDirectory
        self.session = session
        self.onUpdate = onUpdate
    }

    public func start() async throws {
        guard !isClosed else { return }
        try? FileManager.default.createDirectory(at: downloadDirectory, withIntermediateDirectories: true)
        if webSocketTask == nil {
            let task = session.webSocketTask(with: browserWSURL)
            task.maximumMessageSize = 16 * 1024 * 1024
            webSocketTask = task
            task.resume()
            receiveTask = Task { [weak self] in
                await self?.receiveLoop()
            }
        }
        try await sendCommand(
            method: "Browser.setDownloadBehavior",
            params: [
                "behavior": .string("allowAndName"),
                "downloadPath": .string(downloadDirectory.path),
                "eventsEnabled": .bool(true)
            ]
        )
    }

    public func updateDownloadDirectory(_ directory: URL) async throws {
        self.downloadDirectory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard !isClosed, webSocketTask != nil else { return }
        try await sendCommand(
            method: "Browser.setDownloadBehavior",
            params: [
                "behavior": .string("allowAndName"),
                "downloadPath": .string(directory.path),
                "eventsEnabled": .bool(true)
            ]
        )
    }

    public func cancelDownload(guid: String) async {
        guard !isClosed, webSocketTask != nil else { return }
        try? await sendCommand(
            method: "Browser.cancelDownload",
            params: ["guid": .string(guid)]
        )
    }

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        let continuations = Array(pending.values)
        pending.removeAll()
        for continuation in continuations {
            continuation.resume(throwing: CDPClientError.connectionClosed)
        }
    }

    private func sendCommand(method: String, params: [String: JSONValue]) async throws {
        guard !isClosed, let task = webSocketTask else {
            throw CDPClientError.connectionClosed
        }
        let id = nextID
        nextID += 1
        let payload = try JSONEncoder().encode(MonitorRPCRequest(id: id, method: method, params: params))
        let text = String(decoding: payload, as: UTF8.self)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            pending[id] = continuation
            Task { [weak self] in
                do {
                    try await task.send(.string(text))
                } catch {
                    await self?.failPending(id: id, error: error)
                }
            }
        }
    }

    private func failPending(id: Int, error: Error) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        continuation.resume(throwing: error)
    }

    private func receiveLoop() async {
        guard let task = webSocketTask else { return }
        do {
            while !Task.isCancelled && !isClosed {
                let message = try await task.receive()
                let data: Data
                switch message {
                case .data(let raw): data = raw
                case .string(let text): data = Data(text.utf8)
                @unknown default: continue
                }
                guard let envelope = try? JSONDecoder().decode(MonitorEnvelope.self, from: data) else {
                    continue
                }
                if let id = envelope.id, let continuation = pending.removeValue(forKey: id) {
                    if let error = envelope.error {
                        continuation.resume(throwing: CDPClientError.rpcError(code: error.code, message: error.message))
                    } else {
                        continuation.resume(returning: ())
                    }
                    continue
                }
                guard let method = envelope.method, let params = envelope.params else { continue }
                await handleEvent(method: method, params: params)
            }
        } catch {
            close()
        }
    }

    private func handleEvent(method: String, params: [String: JSONValue]) async {
        switch method {
        case "Browser.downloadWillBegin":
            guard let guid = params["guid"]?.stringValue, !guid.isEmpty else { return }
            let suggested = DownloadPathHelper.sanitizedFilename(params["suggestedFilename"]?.stringValue ?? "download")
            let url = params["url"]?.stringValue
            let entry = ActiveDownload(
                guid: guid,
                suggestedFilename: suggested,
                sourceURL: url,
                startedAt: Date(),
                receivedBytes: 0,
                totalBytes: 0
            )
            activeDownloads[guid] = entry
            onUpdate(DownloadItem(
                id: guid,
                profileID: profileID,
                profileName: profileName,
                sourceKind: .localChromium,
                filename: suggested,
                sourceURL: url,
                destinationPath: nil,
                receivedBytes: 0,
                totalBytes: 0,
                status: .inProgress,
                startedAt: entry.startedAt
            ))

        case "Browser.downloadProgress":
            guard let guid = params["guid"]?.stringValue, !guid.isEmpty else { return }
            var entry = activeDownloads[guid] ?? ActiveDownload(
                guid: guid,
                suggestedFilename: "download",
                sourceURL: nil,
                startedAt: Date(),
                receivedBytes: 0,
                totalBytes: 0
            )
            if let received = params["receivedBytes"]?.int64Value {
                entry.receivedBytes = received
            }
            if let total = params["totalBytes"]?.int64Value {
                entry.totalBytes = total
            }
            activeDownloads[guid] = entry
            let state = params["state"]?.stringValue ?? "inProgress"

            if state == "completed" {
                activeDownloads.removeValue(forKey: guid)
                let finalURL = await finalizeDownloadedFile(guid: guid, suggestedFilename: entry.suggestedFilename)
                let item = DownloadItem(
                    id: guid,
                    profileID: profileID,
                    profileName: profileName,
                    sourceKind: .localChromium,
                    filename: finalURL?.lastPathComponent ?? entry.suggestedFilename,
                    sourceURL: entry.sourceURL,
                    destinationPath: finalURL?.path,
                    receivedBytes: max(entry.receivedBytes, entry.totalBytes),
                    totalBytes: max(entry.totalBytes, entry.receivedBytes),
                    status: finalURL != nil ? .completed : .failed,
                    errorMessage: finalURL == nil ? "未在本地下载目录找到已完成的文件" : nil,
                    startedAt: entry.startedAt,
                    completedAt: Date()
                )
                onUpdate(item)
            } else if state == "canceled" {
                activeDownloads.removeValue(forKey: guid)
                let rawFile = downloadDirectory.appendingPathComponent(guid, isDirectory: false)
                try? FileManager.default.removeItem(at: rawFile)
                onUpdate(DownloadItem(
                    id: guid,
                    profileID: profileID,
                    profileName: profileName,
                    sourceKind: .localChromium,
                    filename: entry.suggestedFilename,
                    sourceURL: entry.sourceURL,
                    destinationPath: nil,
                    receivedBytes: entry.receivedBytes,
                    totalBytes: entry.totalBytes,
                    status: .canceled,
                    startedAt: entry.startedAt,
                    completedAt: Date()
                ))
            } else {
                onUpdate(DownloadItem(
                    id: guid,
                    profileID: profileID,
                    profileName: profileName,
                    sourceKind: .localChromium,
                    filename: entry.suggestedFilename,
                    sourceURL: entry.sourceURL,
                    destinationPath: nil,
                    receivedBytes: entry.receivedBytes,
                    totalBytes: entry.totalBytes,
                    status: .inProgress,
                    startedAt: entry.startedAt
                ))
            }

        default:
            break
        }
    }

    private func finalizeDownloadedFile(guid: String, suggestedFilename: String) async -> URL? {
        let fm = FileManager.default
        let sourceURL = downloadDirectory.appendingPathComponent(guid, isDirectory: false)
        // Chromium may emit downloadProgress=completed milliseconds before renaming/flushing file on APFS
        for _ in 0..<20 {
            if fm.fileExists(atPath: sourceURL.path) {
                break
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        guard fm.fileExists(atPath: sourceURL.path) else {
            return nil
        }
        let destURL = DownloadPathHelper.uniqueDestinationURL(in: downloadDirectory, suggestedFilename: suggestedFilename)
        do {
            try fm.moveItem(at: sourceURL, to: destURL)
            return destURL
        } catch {
            return sourceURL
        }
    }
}

private struct MonitorRPCRequest: Encodable, Sendable {
    let id: Int
    let method: String
    let params: [String: JSONValue]
}

private struct MonitorRPCError: Decodable, Sendable {
    let code: Int
    let message: String
}

private struct MonitorEnvelope: Decodable, Sendable {
    let id: Int?
    let method: String?
    let params: [String: JSONValue]?
    let error: MonitorRPCError?
}

private extension JSONValue {
    var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    var int64Value: Int64? {
        switch self {
        case .integer(let value): Int64(value)
        case .number(let value): Int64(value)
        default: nil
        }
    }
}
