import Foundation
import Darwin

public struct ProcessMetricsReader: Sendable {
    public init() {}

    public func readMetrics(for pids: [Int32]) async -> [Int32: ProcessMetrics] {
        guard !pids.isEmpty else { return [:] }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                let pipe = Pipe()
                let watchdog = DispatchWorkItem {
                    if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
                }
                defer {
                    watchdog.cancel()
                    try? pipe.fileHandleForReading.close()
                    try? pipe.fileHandleForWriting.close()
                }
                process.executableURL = URL(fileURLWithPath: "/bin/ps")
                process.arguments = ["-axo", "pid=,ppid=,rss=,%cpu="]
                process.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin"]
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    try? pipe.fileHandleForWriting.close()
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3, execute: watchdog)
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    guard process.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else {
                        continuation.resume(returning: [:]); return
                    }
                    struct Row { let rss: Double; let cpu: Double }
                    var rows: [Int32: Row] = [:]
                    var children: [Int32: [Int32]] = [:]
                    for line in text.split(separator: "\n") {
                        let parts = line.split(whereSeparator: { $0.isWhitespace })
                        guard parts.count >= 4, let pid = Int32(parts[0]), let ppid = Int32(parts[1]),
                              let rss = Double(parts[2]), let cpu = Double(parts[3]), rss.isFinite, cpu.isFinite else { continue }
                        rows[pid] = Row(rss: rss, cpu: cpu)
                        children[ppid, default: []].append(pid)
                    }
                    var output: [Int32: ProcessMetrics] = [:]
                    for root in Set(pids) where rows[root] != nil {
                        var pending = [root]
                        var visited = Set<Int32>()
                        var memory = 0.0
                        var cpu = 0.0
                        while let pid = pending.popLast() {
                            guard visited.insert(pid).inserted else { continue }
                            if let row = rows[pid] { memory += row.rss / 1024.0; cpu += row.cpu }
                            pending.append(contentsOf: children[pid] ?? [])
                        }
                        output[root] = ProcessMetrics(memoryMB: memory, cpuPercent: cpu)
                    }
                    continuation.resume(returning: output)
                } catch { continuation.resume(returning: [:]) }
            }
        }
    }
}
