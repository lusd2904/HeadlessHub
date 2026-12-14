import Foundation

public struct LaunchArgumentsBuilder: Sendable {
    public static let metalGPUArguments: [String] = [
        "--use-gl=angle",
        "--use-angle=metal",
        "--enable-gpu-rasterization",
        "--enable-zero-copy",
        "--ignore-gpu-blocklist"
    ]

    public static func buildArguments(profile: BrowserProfile, engineKind: BrowserEngineKind, port: Int, dataDirectory: URL) -> [String] {
        var args = [
            "--remote-debugging-port=\(port)",
            "--remote-debugging-address=127.0.0.1",
            "--remote-allow-origins=*",
            "--user-data-dir=\(dataDirectory.path)",
            "--window-size=\(max(1, profile.viewport.width)),\(max(1, profile.viewport.height))",
            "--no-first-run", "--no-default-browser-check", "--disable-sync",
            "--disable-background-networking", "--disable-popup-blocking", "--disable-dev-shm-usage"
        ]
        if engineKind != .chromeHeadlessShell, profile.headless { args.append("--headless=new") }
        if let value = profile.proxyServer?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            args.append("--proxy-server=\(value)")
        }
        if let value = profile.userAgent?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            args.append("--user-agent=\(value)")
        }
        if profile.ignoreCertificateErrors { args.append("--ignore-certificate-errors") }
        if profile.disableGPU {
            args.append("--disable-gpu")
        } else {
            args.append(contentsOf: Self.metalGPUArguments)
        }
        args.append(contentsOf: splitExtraArguments(profile.extraArguments))
        if let url = normalizedURLString(profile.initialURL) { args.append(url) }
        return args
    }

    public static func splitExtraArguments(_ input: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character?
        var escaped = false
        var started = false
        for ch in input {
            if escaped { current.append(ch); escaped = false; started = true; continue }
            if ch == "\\", quote != "'" { escaped = true; started = true; continue }
            if let q = quote {
                if ch == q { quote = nil } else { current.append(ch) }
                started = true
                continue
            }
            if ch == "'" || ch == "\"" { quote = ch; started = true; continue }
            if ch.isWhitespace {
                if started { result.append(current); current = ""; started = false }
            } else { current.append(ch); started = true }
        }
        if escaped { current.append("\\") }
        if started { result.append(current) }
        return result
    }

    public static func normalizedURLString(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let lower = value.lowercased()
        let schemes = ["http://", "https://", "about:", "data:", "file:", "chrome://", "edge://", "devtools://", "chrome-extension://", "ftp://"]
        if schemes.contains(where: { lower.hasPrefix($0) }) { return value }
        if lower == "localhost" || lower.hasPrefix("localhost:") || lower.hasPrefix("localhost/")
            || lower == "127.0.0.1" || lower.hasPrefix("127.0.0.1:") || lower.hasPrefix("127.0.0.1/") {
            return "http://\(value)"
        }
        return "https://\(value)"
    }
}
