import Foundation
import Darwin

private final class SynchronousProcessRegistry: @unchecked Sendable {
    struct Entry { let process: Process; let directory: URL? }
    private let lock = NSLock()
    private var entries: [UUID: Entry] = [:]

    func set(_ entry: Entry, for id: UUID) { lock.lock(); defer { lock.unlock() }; entries[id] = entry }
    func remove(_ id: UUID) { lock.lock(); defer { lock.unlock() }; entries.removeValue(forKey: id) }
    func snapshot() -> [Entry] { lock.lock(); defer { lock.unlock() }; return Array(entries.values) }
}

private final class LogLineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()

    func append(_ data: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        pending.append(data)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: 10) {
            let line = pending[..<newline]
            pending.removeSubrange(...newline)
            let value = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .newlines)
            if !value.isEmpty { lines.append(value) }
        }
        return lines
    }
}

public actor BrowserProcessManager: BrowserProcessManaging {
    private struct Handles {
        var stdout: Pipe
        var stderr: Pipe
        var directory: URL
        var ephemeral: Bool
    }

    private let cdpClient: any CDPClientProtocol
    private let portAllocator: any PortAllocating
    private let profileStore: any ProfileStoring
    private let metricsReader: ProcessMetricsReader
    private let syncRegistry = SynchronousProcessRegistry()
    private var runtimes: [UUID: BrowserInstanceRuntime] = [:]
    private var processes: [UUID: Process] = [:]
    private var detachedPIDs: [UUID: Int32] = [:]
    private var detachedEphemeralDirs: [UUID: URL] = [:]
    private var handles: [UUID: Handles] = [:]
    private var subscribers: [UUID: AsyncStream<BrowserInstanceRuntime>.Continuation] = [:]

    public init(cdpClient: any CDPClientProtocol, portAllocator: any PortAllocating, profileStore: any ProfileStoring, metricsReader: ProcessMetricsReader = ProcessMetricsReader()) {
        self.cdpClient = cdpClient
        self.portAllocator = portAllocator
        self.profileStore = profileStore
        self.metricsReader = metricsReader
    }

    public func runtime(for profileID: UUID) -> BrowserInstanceRuntime {
        runtimes[profileID] ?? BrowserInstanceRuntime(profileID: profileID)
    }

    public func allRuntimes() -> [UUID: BrowserInstanceRuntime] { runtimes }

    public func runtimeUpdates() -> AsyncStream<BrowserInstanceRuntime> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<BrowserInstanceRuntime>.makeStream()
        subscribers[id] = continuation
        continuation.onTermination = { @Sendable _ in Task { await self.removeSubscriber(id) } }
        for runtime in runtimes.values { continuation.yield(runtime) }
        return stream
    }

    private func removeSubscriber(_ id: UUID) { subscribers.removeValue(forKey: id) }

    private func publish(_ runtime: BrowserInstanceRuntime) {
        runtimes[runtime.profileID] = runtime
        for continuation in subscribers.values { continuation.yield(runtime) }
    }

    private func appendLog(_ message: String, stream: LogStream, profileID: UUID) {
        var runtime = self.runtime(for: profileID)
        runtime.logs.append(InstanceLogEntry(stream: stream, message: message))
        if runtime.logs.count > 500 { runtime.logs.removeFirst(runtime.logs.count - 500) }
        publish(runtime)
    }

    private func attachReader(_ pipe: Pipe, stream: LogStream, id: UUID) {
        let readHandle = pipe.fileHandleForReading
        let lineBuffer = LogLineBuffer()
        readHandle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            for message in lineBuffer.append(data) {
                Task { await self?.appendLog(message, stream: stream, profileID: id) }
            }
        }
    }

    private func closePipes(_ id: UUID) {
        guard let pipes = handles[id] else { return }
        for pipe in [pipes.stdout, pipes.stderr] {
            pipe.fileHandleForReading.readabilityHandler = nil
            try? pipe.fileHandleForReading.close()
            try? pipe.fileHandleForWriting.close()
        }
    }

    public func startInstance(profile: BrowserProfile, engine: BrowserEngine, settings: AppSettings) async throws -> BrowserInstanceRuntime {
        let id = profile.id
        let old = runtime(for: id)
        guard old.status != .starting && old.status != .running && old.status != .stopping else { throw BrowserProcessError.alreadyRunning(id) }
        guard FileManager.default.isExecutableFile(atPath: engine.executablePath) else { throw BrowserProcessError.invalidExecutable(engine.executablePath) }

        let trimmedCustomDataDir = profile.customDataDir?.trimmingCharacters(in: .whitespacesAndNewlines)
        let customDataDir = trimmedCustomDataDir?.isEmpty == false ? trimmedCustomDataDir : nil
        let directory: URL
        if let custom = customDataDir {
            directory = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        } else if profile.dataDirMode == .ephemeral {
            directory = profileStore.ephemeralDataDirectory(for: id)
        } else {
            directory = profileStore.persistentDataDirectory(for: id, root: settings.dataRootDirectory)
        }
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { throw BrowserProcessError.dataDirectoryCreationFailed(path: directory.path, message: error.localizedDescription) }

        let occupied = Set(runtimes.values.filter { $0.status == .starting || $0.status == .running || $0.status == .stopping }.compactMap(\.debugPort))
        let port: Int
        do { port = try portAllocator.allocatePort(preferred: profile.preferredPort, range: settings.portRangeStart...settings.portRangeEnd, excluding: occupied) }
        catch { throw BrowserProcessError.invalidConfiguration(error.localizedDescription) }

        var runtime = BrowserInstanceRuntime(profileID: id, status: .starting, debugPort: port, enginePath: engine.executablePath, effectiveDataDir: directory.path)
        runtime.launchCommand = [engine.executablePath] + LaunchArgumentsBuilder.buildArguments(profile: profile, engineKind: engine.kind, port: port, dataDirectory: directory)
        runtime.logs = old.logs
        publish(runtime)

        let process = Process()
        let stdout = Pipe(), stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: engine.executablePath)
        process.arguments = Array(runtime.launchCommand.dropFirst())
        process.standardOutput = stdout
        process.standardError = stderr
        let isEphemeral = profile.dataDirMode == .ephemeral && customDataDir == nil
        handles[id] = Handles(stdout: stdout, stderr: stderr, directory: directory, ephemeral: isEphemeral)
        do {
            try process.run()
        } catch {
            closePipes(id); handles.removeValue(forKey: id)
            portAllocator.releasePort(port)
            if isEphemeral { try? profileStore.removeDataDirectory(at: directory) }
            runtime.status = .error; runtime.lastError = error.localizedDescription
            publish(runtime)
            appendLog("启动失败：\(error.localizedDescription)", stream: .system, profileID: id)
            throw BrowserProcessError.launchFailed(error.localizedDescription)
        }
        processes[id] = process
        syncRegistry.set(.init(process: process, directory: isEphemeral ? directory : nil), for: id)
        runtime.pid = process.processIdentifier
        runtime.startedAt = Date()
        publish(runtime)
        attachReader(stdout, stream: .stdout, id: id)
        attachReader(stderr, stream: .stderr, id: id)
        process.terminationHandler = { [weak self] terminated in
            Task { await self?.processTerminated(id: id, code: terminated.terminationStatus) }
        }

        let deadline = Date().addingTimeInterval(10)
        var version: CDPVersionInfo?
        while Date() < deadline {
            if !process.isRunning {
                let code = process.terminationStatus
                var failed = self.runtime(for: id); failed.status = .error; failed.exitCode = code
                let stderrSummary = failed.logs.filter { $0.stream == .stderr }.suffix(5).map(\.message).joined(separator: " | ")
                failed.lastError = "浏览器在调试服务就绪前退出（退出码 \(code)）。" + (stderrSummary.isEmpty ? "" : " stderr: \(stderrSummary)")
                publish(failed)
                stopReadersAndForget(id)
                portAllocator.releasePort(port)
                if isEphemeral { try? profileStore.removeDataDirectory(at: directory) }
                throw BrowserProcessError.processExited(code: code)
            }
            if let info = try? await cdpClient.fetchVersion(port: port) { version = info; break }
            try? await Task.sleep(for: .milliseconds(150))
        }
        guard let version else {
            await stopInstance(profileID: id)
            var failed = self.runtime(for: id)
            failed.status = .error
            failed.lastError = "浏览器启动超时。"
            publish(failed)
            throw BrowserProcessError.startupTimeout
        }
        var targets = (try? await cdpClient.listTargets(port: port)) ?? []
        if !targets.contains(where: { $0.type == "page" }) {
            if let target = try? await cdpClient.createTarget(port: port, url: LaunchArgumentsBuilder.normalizedURLString(profile.initialURL)) { targets.append(target) }
        }
        guard process.isRunning else {
            let code = process.terminationStatus
            var failed = self.runtime(for: id)
            failed.status = .error
            failed.exitCode = code
            failed.lastError = "浏览器在启动完成前退出（退出码 \(code)）。"
            publish(failed)
            stopReadersAndForget(id)
            portAllocator.releasePort(port)
            if isEphemeral { try? profileStore.removeDataDirectory(at: directory) }
            throw BrowserProcessError.processExited(code: code)
        }
        runtime = self.runtime(for: id)
        runtime.status = .running; runtime.versionInfo = version; runtime.targets = targets
        runtime.activeTargetID = targets.first(where: { $0.type == "page" })?.id
        publish(runtime)
        return runtime
    }

    private func processTerminated(id: UUID, code: Int32) {
        closePipes(id)
        guard var runtime = runtimes[id], runtime.status != .stopping && runtime.status != .stopped else { return }
        if let port = runtime.debugPort { portAllocator.releasePort(port) }
        if code == 0 {
            runtime.status = .stopped
            runtime.exitCode = 0
            runtime.lastError = nil
            runtime.logs.append(InstanceLogEntry(stream: .system, message: "浏览器进程已正常退出。"))
        } else {
            runtime.status = .error
            runtime.exitCode = code
            runtime.lastError = "浏览器进程已退出（退出码 \(code)）。"
            runtime.logs.append(InstanceLogEntry(stream: .system, message: runtime.lastError ?? "进程退出"))
        }
        runtime.pid = nil; runtime.debugPort = nil; runtime.metrics = nil
        if runtime.logs.count > 500 { runtime.logs.removeFirst(runtime.logs.count - 500) }
        publish(runtime)
        let savedHandles = handles[id]
        stopReadersAndForget(id)
        if let savedHandles, savedHandles.ephemeral { try? profileStore.removeDataDirectory(at: savedHandles.directory) }
    }

    private func stopReadersAndForget(_ id: UUID) {
        closePipes(id)
        handles.removeValue(forKey: id)
        processes.removeValue(forKey: id)
        syncRegistry.remove(id)
    }

    public func reattachInstance(profile: BrowserProfile, pid: Int32, port: Int, enginePath: String, dataDir: String) async throws -> BrowserInstanceRuntime {
        let id = profile.id
        let old = runtime(for: id)
        guard old.status != .starting && old.status != .running && old.status != .stopping else {
            throw BrowserProcessError.alreadyRunning(id)
        }
        guard pid > 0, Darwin.kill(pid, 0) == 0 else {
            throw BrowserProcessError.notRunning(id)
        }
        let version = try await cdpClient.fetchVersion(port: port)
        let targets = (try? await cdpClient.listTargets(port: port)) ?? []
        _ = try? portAllocator.allocatePort(preferred: port, range: port...port, excluding: [])
        detachedPIDs[id] = pid
        if profile.dataDirMode == .ephemeral && (profile.customDataDir?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
            detachedEphemeralDirs[id] = URL(fileURLWithPath: dataDir, isDirectory: true)
        }
        var runtime = BrowserInstanceRuntime(
            profileID: id,
            status: .running,
            pid: pid,
            debugPort: port,
            enginePath: enginePath,
            effectiveDataDir: dataDir,
            startedAt: Date(),
            versionInfo: version,
            targets: targets,
            activeTargetID: targets.first(where: { $0.type == "page" })?.id,
            logs: old.logs
        )
        runtime.logs.append(InstanceLogEntry(stream: .system, message: "已重新接管后台运行中的浏览器进程（PID \(pid)，端口 \(port)）。"))
        if runtime.logs.count > 500 { runtime.logs.removeFirst(runtime.logs.count - 500) }
        publish(runtime)
        return runtime
    }

    public func stopInstance(profileID: UUID) async {
        if let process = processes[profileID] {
            var runtime = self.runtime(for: profileID)
            let releasedPort = runtime.debugPort
            runtime.status = .stopping; publish(runtime)
            if process.isRunning {
                let rootPID = process.processIdentifier
                let children = Self.descendantPIDs(of: [rootPID])
                process.terminate()
                let deadline = Date().addingTimeInterval(3)
                while process.isRunning && Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
                if process.isRunning {
                    for childPID in children { Darwin.kill(childPID, SIGKILL) }
                    Darwin.kill(rootPID, SIGKILL)
                }
                let killDeadline = Date().addingTimeInterval(1)
                while process.isRunning && Date() < killDeadline { try? await Task.sleep(for: .milliseconds(25)) }
            }
            closePipes(profileID)
            let savedHandles = handles[profileID]
            stopReadersAndForget(profileID)
            if let releasedPort { portAllocator.releasePort(releasedPort) }
            if let savedHandles, savedHandles.ephemeral { try? profileStore.removeDataDirectory(at: savedHandles.directory) }
            runtime = self.runtime(for: profileID); runtime.status = .stopped; runtime.exitCode = process.terminationStatus
            runtime.pid = nil; runtime.debugPort = nil; runtime.metrics = nil
            publish(runtime)
            return
        }

        if let detachedPID = detachedPIDs.removeValue(forKey: profileID) {
            var runtime = self.runtime(for: profileID)
            let releasedPort = runtime.debugPort
            runtime.status = .stopping
            publish(runtime)
            if Darwin.kill(detachedPID, 0) == 0 {
                let children = Self.descendantPIDs(of: [detachedPID])
                Darwin.kill(detachedPID, SIGTERM)
                let deadline = Date().addingTimeInterval(3)
                while Darwin.kill(detachedPID, 0) == 0 && Date() < deadline {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                if Darwin.kill(detachedPID, 0) == 0 {
                    for childPID in children { Darwin.kill(childPID, SIGKILL) }
                    Darwin.kill(detachedPID, SIGKILL)
                }
                let killDeadline = Date().addingTimeInterval(1)
                while Darwin.kill(detachedPID, 0) == 0 && Date() < killDeadline {
                    try? await Task.sleep(for: .milliseconds(25))
                }
            }
            if let releasedPort { portAllocator.releasePort(releasedPort) }
            if let ephemeralDir = detachedEphemeralDirs.removeValue(forKey: profileID) {
                try? profileStore.removeDataDirectory(at: ephemeralDir)
            }
            runtime = self.runtime(for: profileID)
            runtime.status = .stopped
            runtime.pid = nil
            runtime.debugPort = nil
            runtime.metrics = nil
            runtime.logs.append(InstanceLogEntry(stream: .system, message: "已停止接管的浏览器进程。"))
            if runtime.logs.count > 500 { runtime.logs.removeFirst(runtime.logs.count - 500) }
            publish(runtime)
        }
    }

    public func restartInstance(profile: BrowserProfile, engine: BrowserEngine, settings: AppSettings) async throws -> BrowserInstanceRuntime {
        await stopInstance(profileID: profile.id)
        return try await startInstance(profile: profile, engine: engine, settings: settings)
    }

    public func startAll(profiles: [BrowserProfile], engineResolver: @Sendable (BrowserProfile) -> BrowserEngine?, settings: AppSettings) async {
        await withTaskGroup(of: Void.self) { group in
            for profile in profiles {
                guard let engine = engineResolver(profile) else { continue }
                group.addTask { _ = try? await self.startInstance(profile: profile, engine: engine, settings: settings) }
            }
        }
    }

    public func stopAll() async {
        let ids = Array(Set(processes.keys).union(detachedPIDs.keys))
        await withTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { await self.stopInstance(profileID: id) } }
        }
    }

    public func detachAllWithoutTerminating() async {
        let ids = Array(processes.keys)
        for id in ids {
            closePipes(id)
            if let process = processes[id] {
                process.terminationHandler = nil
            }
            handles.removeValue(forKey: id)
            processes.removeValue(forKey: id)
            syncRegistry.remove(id)
        }
        detachedPIDs.removeAll()
        detachedEphemeralDirs.removeAll()
    }

    public func refreshTargets(for profileID: UUID) async throws -> [CDPTarget] {
        guard let port = runtime(for: profileID).debugPort else { throw BrowserProcessError.missingDebugPort(profileID) }
        let targets = try await cdpClient.listTargets(port: port)
        var value = runtime(for: profileID); value.targets = targets
        if !targets.contains(where: { $0.id == value.activeTargetID }) { value.activeTargetID = targets.first(where: { $0.type == "page" })?.id }
        publish(value)
        return targets
    }

    public func updateActiveTarget(profileID: UUID, targetID: String?) {
        var value = runtime(for: profileID); value.activeTargetID = targetID; publish(value)
    }

    public func refreshAllMetrics() async {
        // Detect detached Chromium processes that exited externally
        for (id, pid) in detachedPIDs where Darwin.kill(pid, 0) != 0 {
            detachedPIDs.removeValue(forKey: id)
            var value = runtime(for: id)
            if let port = value.debugPort { portAllocator.releasePort(port) }
            if let ephemeralDir = detachedEphemeralDirs.removeValue(forKey: id) {
                try? profileStore.removeDataDirectory(at: ephemeralDir)
            }
            value.status = .stopped
            value.pid = nil
            value.debugPort = nil
            value.metrics = nil
            value.logs.append(InstanceLogEntry(stream: .system, message: "接管的浏览器进程已退出。"))
            if value.logs.count > 500 { value.logs.removeFirst(value.logs.count - 500) }
            publish(value)
        }
        let pids = runtimes.values.compactMap { $0.status == .running ? $0.pid : nil }
        let metrics = await metricsReader.readMetrics(for: pids)
        for (_, var value) in runtimes where value.status == .running {
            if let pid = value.pid, let metric = metrics[pid] { value.metrics = metric; publish(value) }
        }
    }

    public func clearLogs(for profileID: UUID) {
        var value = runtime(for: profileID); value.logs.removeAll(); publish(value)
    }

    public nonisolated func terminateAllSynchronously() {
        let entries = syncRegistry.snapshot()
        let rootPIDs = entries.filter { $0.process.isRunning }.map { $0.process.processIdentifier }
        guard !rootPIDs.isEmpty else {
            for entry in entries { if let directory = entry.directory { try? FileManager.default.removeItem(at: directory) } }
            return
        }
        // Send SIGTERM only to root browser processes first so SQLite cookies/session data flush cleanly
        for pid in rootPIDs { Darwin.kill(pid, SIGTERM) }
        let deadline = Date().addingTimeInterval(2.5)
        while Date() < deadline && (entries.contains(where: { $0.process.isRunning }) || rootPIDs.contains(where: { Darwin.kill($0, 0) == 0 })) {
            Thread.sleep(forTimeInterval: 0.025)
        }
        let remainingRoots = rootPIDs.filter { Darwin.kill($0, 0) == 0 }
        if !remainingRoots.isEmpty {
            let treePIDs = Array(Set(remainingRoots + Self.descendantPIDs(of: remainingRoots)))
            for pid in treePIDs where Darwin.kill(pid, 0) == 0 { Darwin.kill(pid, SIGKILL) }
            let killDeadline = Date().addingTimeInterval(0.5)
            while Date() < killDeadline && treePIDs.contains(where: { Darwin.kill($0, 0) == 0 }) {
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        for entry in entries { if let directory = entry.directory { try? FileManager.default.removeItem(at: directory) } }
    }

    private nonisolated static func descendantPIDs(of rootPIDs: [Int32]) -> [Int32] {
        guard !rootPIDs.isEmpty else { return [] }
        let ps = Process()
        let pipe = Pipe()
        let watchdog = DispatchWorkItem { if ps.isRunning { Darwin.kill(ps.processIdentifier, SIGKILL) } }
        defer {
            watchdog.cancel()
            try? pipe.fileHandleForReading.close()
            try? pipe.fileHandleForWriting.close()
        }
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "pid=,ppid="]
        ps.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin"]
        ps.standardOutput = pipe
        ps.standardError = FileHandle.nullDevice
        do { try ps.run() } catch { return [] }
        try? pipe.fileHandleForWriting.close()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5, execute: watchdog)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        guard ps.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else { return [] }
        var children: [Int32: [Int32]] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard parts.count >= 2, let pid = Int32(parts[0]), let ppid = Int32(parts[1]) else { continue }
            children[ppid, default: []].append(pid)
        }
        let roots = Set(rootPIDs)
        var pending = Array(roots)
        var visited = roots
        var result: [Int32] = []
        while let current = pending.popLast() {
            for child in children[current] ?? [] where visited.insert(child).inserted {
                result.append(child)
                pending.append(child)
            }
        }
        return result
    }
}
