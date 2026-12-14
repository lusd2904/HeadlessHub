import Foundation

public enum DownloadStatus: String, Codable, Equatable, Hashable, Sendable {
    case inProgress
    case completed
    case failed
    case canceled

    public var displayName: String {
        switch self {
        case .inProgress: "下载中"
        case .completed: "已完成"
        case .failed: "下载失败"
        case .canceled: "已取消"
        }
    }
}

public enum DownloadSourceKind: String, Codable, Equatable, Hashable, Sendable {
    case embeddedWebKit
    case localChromium
    case dockerNode

    public var displayName: String {
        switch self {
        case .embeddedWebKit: "内置浏览器"
        case .localChromium: "本地 Chromium"
        case .dockerNode: "Docker 节点"
        }
    }
}

public struct DownloadItem: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var profileID: UUID?
    public var profileName: String
    public var sourceKind: DownloadSourceKind
    public var filename: String
    public var sourceURL: String?
    public var destinationPath: String?
    public var receivedBytes: Int64
    public var totalBytes: Int64
    public var status: DownloadStatus
    public var errorMessage: String?
    public var startedAt: Date
    public var completedAt: Date?

    public init(
        id: String = UUID().uuidString,
        profileID: UUID? = nil,
        profileName: String = "浏览器",
        sourceKind: DownloadSourceKind,
        filename: String,
        sourceURL: String? = nil,
        destinationPath: String? = nil,
        receivedBytes: Int64 = 0,
        totalBytes: Int64 = 0,
        status: DownloadStatus = .inProgress,
        errorMessage: String? = nil,
        startedAt: Date = Date(),
        completedAt: Date? = nil
    ) {
        self.id = id
        self.profileID = profileID
        self.profileName = profileName
        self.sourceKind = sourceKind
        self.filename = filename
        self.sourceURL = sourceURL
        self.destinationPath = destinationPath
        self.receivedBytes = receivedBytes
        self.totalBytes = totalBytes
        self.status = status
        self.errorMessage = errorMessage
        self.startedAt = startedAt
        self.completedAt = completedAt
    }

    public var fractionCompleted: Double? {
        guard totalBytes > 0 else { return nil }
        return min(1.0, max(0.0, Double(receivedBytes) / Double(totalBytes)))
    }
}

public enum DownloadPathHelper {
    public static func sanitizedFilename(_ raw: String, fallback: String = "download") -> String {
        let leaf = (raw as NSString).lastPathComponent
        let cleanedScalars = leaf.unicodeScalars.map { scalar -> Character in
            if scalar.value < 32 || scalar.value == 127 || scalar == "/" || scalar == ":" || scalar == "\\" {
                return "_"
            }
            return Character(scalar)
        }
        let cleaned = String(cleanedScalars).trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return fallback
        }
        return cleaned
    }

    public static func sanitizedFolderComponent(_ raw: String, fallback: String = "Default") -> String {
        sanitizedFilename(raw, fallback: fallback)
    }

    public static func uniqueDestinationURL(in directory: URL, suggestedFilename: String) -> URL {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let safeName = sanitizedFilename(suggestedFilename)
        let baseURL = directory.appendingPathComponent(safeName, isDirectory: false)
        if !fm.fileExists(atPath: baseURL.path) {
            return baseURL
        }
        let stem = baseURL.deletingPathExtension().lastPathComponent
        let ext = baseURL.pathExtension
        for index in 1...9999 {
            let candidateName = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName, isDirectory: false)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return directory.appendingPathComponent("\(UUID().uuidString)-\(safeName)", isDirectory: false)
    }
}
