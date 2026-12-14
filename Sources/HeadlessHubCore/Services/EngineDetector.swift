import Foundation
import Darwin

public final class EngineDetector: EngineDetecting, Sendable {
    private var fileManager: FileManager { .default }

    public init() {}

    public func detectEngines(customPaths: [String]) async -> [BrowserEngine] {
        let home = fileManager.homeDirectoryForCurrentUser
        let cache = home.appendingPathComponent("Library/Caches/ms-playwright", isDirectory: true)
        var candidates: [(String, BrowserEngineKind)] = [
            ("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", .googleChrome)
        ]

        let entries = (try? fileManager.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)) ?? []
        for entry in entries.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) where entry.lastPathComponent.hasPrefix("chromium-") {
            for architecture in ["chrome-mac-arm64", "chrome-mac", "chrome-mac-x64"] {
                let binary = entry.appendingPathComponent("\(architecture)/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing")
                candidates.append((binary.path, .chromeForTesting))
            }
        }

        candidates += [
            ("/Applications/Google Chrome Canary.app/Contents/MacOS/Google Chrome Canary", .googleChrome),
            ("/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge", .microsoftEdge),
            ("/Applications/Brave Browser.app/Contents/MacOS/Brave Browser", .brave),
            ("/Applications/Chromium.app/Contents/MacOS/Chromium", .chromium)
        ]

        for entry in entries.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) where entry.lastPathComponent.hasPrefix("chromium_headless_shell-") {
            for architecture in ["chrome-headless-shell-mac-arm64", "chrome-headless-shell-mac-x64"] {
                candidates.append((entry.appendingPathComponent("\(architecture)/chrome-headless-shell").path, .chromeHeadlessShell))
            }
        }
        candidates += customPaths.map { (expandTilde($0), .custom) }

        var seen = Set<String>()
        var engines: [BrowserEngine] = [BrowserEngine.embeddedWebKit]
        for (candidate, hintedKind) in candidates {
            guard let executable = resolveExecutable(candidate) else { continue }
            let key = URL(fileURLWithPath: executable).standardizedFileURL.resolvingSymlinksInPath().path
            guard seen.insert(key).inserted, isExecutableFile(atPath: key) else { continue }
            if let engine = await inspectResolvedEngine(at: key, hintedKind: hintedKind) { engines.append(engine) }
        }
        return engines
    }

    public func inspectEngine(at path: String) async -> BrowserEngine? {
        if path == BrowserEngine.embeddedWebKitPath { return BrowserEngine.embeddedWebKit }
        let expanded = expandTilde(path)
        guard let executable = resolveExecutable(expanded) else { return nil }
        return await inspectResolvedEngine(at: executable, hintedKind: kind(for: executable, fallback: .custom))
    }

    private func inspectResolvedEngine(at path: String, hintedKind: BrowserEngineKind) async -> BrowserEngine? {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        guard isExecutableFile(atPath: normalized) else { return nil }
        let engineKind = kind(for: normalized, fallback: hintedKind)
        let bundleURL = appBundleURL(containing: normalized)
        let bundleInfo = bundleURL.map { readBundleInfo(at: $0) }
        let bundleVersion = (bundleInfo?["CFBundleShortVersionString"]).flatMap { $0.isEmpty ? nil : $0 }
        let version: String?
        if let bundleVersion { version = bundleVersion }
        else { version = await probeVersion(normalized) }
        let displayName = (bundleInfo?["CFBundleDisplayName"]) ?? (bundleInfo?["CFBundleName"]) ?? engineKind.displayName
        return BrowserEngine(id: normalized, name: displayName, kind: engineKind, executablePath: normalized, version: version, isHeadlessOnly: engineKind == .chromeHeadlessShell)
    }

    private func resolveExecutable(_ input: String) -> String? {
        var url = URL(fileURLWithPath: expandTilde(input)).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return nil }
        if isDirectory.boolValue {
            if url.pathExtension == "app" {
                let info = readBundleInfo(at: url)
                if let executableName = info["CFBundleExecutable"] {
                    let executable = url.appendingPathComponent("Contents/MacOS").appendingPathComponent(executableName)
                    if isExecutableFile(atPath: executable.path) { return executable.path }
                }
                let macOSDirectory = url.appendingPathComponent("Contents/MacOS", isDirectory: true)
                if let items = try? fileManager.contentsOfDirectory(at: macOSDirectory, includingPropertiesForKeys: nil),
                   let executable = items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).first(where: { isExecutableFile(atPath: $0.path) }) {
                    return executable.path
                }
                return nil
            }
            url = url.appendingPathComponent("Contents/MacOS")
            guard let items = try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil),
                  let executable = items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).first(where: { isExecutableFile(atPath: $0.path) }) else { return nil }
            return executable.path
        }
        return isExecutableFile(atPath: url.path) ? url.path : nil
    }

    private func isExecutableFile(atPath path: String) -> Bool {
        var directory: ObjCBool = false
        return fileManager.fileExists(atPath: path, isDirectory: &directory)
            && !directory.boolValue && fileManager.isExecutableFile(atPath: path)
    }

    private func appBundleURL(containing path: String) -> URL? {
        var url = URL(fileURLWithPath: path).deletingLastPathComponent()
        while url.path != "/" {
            if url.pathExtension == "app" { return url }
            url.deleteLastPathComponent()
        }
        return nil
    }

    private func kind(for path: String, fallback: BrowserEngineKind) -> BrowserEngineKind {
        let lower = path.lowercased()
        if lower.contains("chrome-headless-shell") { return .chromeHeadlessShell }
        if lower.contains("google chrome for testing") { return .chromeForTesting }
        if lower.contains("microsoft edge") { return .microsoftEdge }
        if lower.contains("brave browser") { return .brave }
        if lower.contains("chromium") { return .chromium }
        if lower.contains("google chrome") { return .googleChrome }
        return fallback
    }

    private func readBundleInfo(at bundle: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")),
              let values = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] else { return [:] }
        return values.compactMapValues { $0 as? String }
    }

    private func expandTilde(_ path: String) -> String { (path as NSString).expandingTildeInPath }
    private func probeVersion(_ path: String) async -> String? { await VersionProbe.run(executablePath: path) }
}

private enum VersionProbe {
    static func run(executablePath: String) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: runSynchronously(executablePath: executablePath))
            }
        }
    }

    // Process, Pipe and buffer state stays on this worker; nothing mutable crosses tasks.
    private static func runSynchronously(executablePath: String) -> String? {
        let child = Process()
        let pipe = Pipe()
        let reader = pipe.fileHandleForReading
        let writer = pipe.fileHandleForWriting
        defer {
            if child.isRunning {
                child.terminate()
                _ = Darwin.kill(child.processIdentifier, SIGKILL)
                child.waitUntilExit()
            }
            try? reader.close()
            try? writer.close()
        }
        let fd = reader.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else { return nil }
        child.executableURL = URL(fileURLWithPath: executablePath)
        child.arguments = ["--version"]
        child.standardOutput = pipe
        child.standardError = pipe
        child.standardInput = FileHandle.nullDevice
        do { try child.run() } catch { return nil }
        try? writer.close()

        let deadline = ProcessInfo.processInfo.systemUptime + 3
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while ProcessInfo.processInfo.systemUptime < deadline {
            let wasRunning = child.isRunning
            // Bound each drain so continuous output cannot defeat the timeout.
            for _ in 0..<16 {
                let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
                guard count > 0 else { break }
                if output.count < 16384 { output.append(contentsOf: buffer.prefix(min(count, 16384 - output.count))) }
            }
            if !wasRunning {
                let text = String(data: output, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                guard child.terminationStatus == 0 else { return nil }
                guard let text, !text.isEmpty else { return nil }
                if let range = text.range(of: #"[0-9]+(?:\.[0-9]+)+"#, options: .regularExpression) {
                    return String(text[range])
                }
                return text
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return nil
    }
}
