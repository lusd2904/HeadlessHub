import Foundation

public final class ProfileStore: ProfileStoring, Sendable {
    private let baseDirectoryURL: URL
    private let lock = NSLock()

    public init(baseDirectoryURL: URL? = nil) {
        self.baseDirectoryURL = baseDirectoryURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/HeadlessHub", isDirectory: true)
    }

    public func loadProfiles() throws -> [BrowserProfile] {
        try lock.withLock { try load([BrowserProfile].self, name: "profiles.json", fallback: []) }
    }

    public func saveProfiles(_ profiles: [BrowserProfile]) throws {
        try lock.withLock { try save(profiles, name: "profiles.json") }
    }

    public func loadSettings() throws -> AppSettings {
        try lock.withLock { try load(AppSettings.self, name: "settings.json", fallback: AppSettings()) }
    }

    public func saveSettings(_ settings: AppSettings) throws {
        try lock.withLock { try save(settings, name: "settings.json") }
    }

    public func loadWorkspaceSession() throws -> WorkspaceSessionSnapshot? {
        try lock.withLock {
            let url = baseDirectoryURL.appendingPathComponent("session-state.json")
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let data: Data
            do { data = try Data(contentsOf: url) }
            catch { throw ProfileStoreError.readFailed(path: url.path, message: error.localizedDescription) }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            do { return try decoder.decode(WorkspaceSessionSnapshot.self, from: data) }
            catch { throw ProfileStoreError.decodingFailed(path: url.path, message: error.localizedDescription) }
        }
    }

    public func saveWorkspaceSession(_ snapshot: WorkspaceSessionSnapshot) throws {
        try lock.withLock {
            try save(snapshot, name: "session-state.json")
        }
    }

    public func saveSuspendedArtifact(_ data: Data, profileID: UUID, filename: String) throws {
        let safeName = try validatedArtifactFilename(filename)
        try lock.withLock {
            let dir = suspendedDirectory(for: profileID)
            let url = dir.appendingPathComponent(safeName, isDirectory: false)
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                if safeName.hasSuffix(".state") || safeName.hasSuffix(".json") {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                }
            } catch {
                throw ProfileStoreError.writeFailed(path: url.path, message: error.localizedDescription)
            }
        }
    }

    public func loadSuspendedArtifact(profileID: UUID, filename: String) -> Data? {
        guard let safeName = try? validatedArtifactFilename(filename) else { return nil }
        return lock.withLock {
            let url = suspendedDirectory(for: profileID).appendingPathComponent(safeName, isDirectory: false)
            return try? Data(contentsOf: url)
        }
    }

    public func saveSessionCookies(_ cookies: [SavedCookieSnapshot], for profileID: UUID) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data: Data
        do { data = try encoder.encode(cookies) }
        catch { throw ProfileStoreError.encodingFailed(error.localizedDescription) }
        try saveSuspendedArtifact(data, profileID: profileID, filename: "session-cookies.json")
    }

    public func loadSessionCookies(for profileID: UUID) -> [SavedCookieSnapshot] {
        guard let data = loadSuspendedArtifact(profileID: profileID, filename: "session-cookies.json") else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([SavedCookieSnapshot].self, from: data)) ?? []
    }

    public func removeSuspendedArtifacts(for profileID: UUID) {
        lock.withLock {
            let dir = suspendedDirectory(for: profileID)
            try? FileManager.default.removeItem(at: dir)
        }
    }

    public func pruneSuspendedArtifacts(keeping validProfileIDs: Set<UUID>) {
        lock.withLock {
            let root = baseDirectoryURL.appendingPathComponent("suspended-sessions", isDirectory: true)
            guard let items = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
                return
            }
            let validStrings = Set(validProfileIDs.map(\.uuidString))
            for item in items where !validStrings.contains(item.lastPathComponent) {
                try? FileManager.default.removeItem(at: item)
            }
        }
    }

    private func suspendedDirectory(for profileID: UUID) -> URL {
        baseDirectoryURL
            .appendingPathComponent("suspended-sessions", isDirectory: true)
            .appendingPathComponent(profileID.uuidString, isDirectory: true)
    }

    private func validatedArtifactFilename(_ filename: String) throws -> String {
        guard !filename.isEmpty,
              !filename.contains("/"),
              !filename.contains("\\"),
              !filename.contains(".."),
              filename != "." else {
            throw ProfileStoreError.invalidDataDirectory(filename)
        }
        return filename
    }

    public func persistentDataDirectory(for profileID: UUID, root: String) -> URL {
        let path = root.isEmpty ? AppSettings.defaultDataRootDirectory() : root
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
            .appendingPathComponent("profiles", isDirectory: true)
            .appendingPathComponent(profileID.uuidString, isDirectory: true)
    }

    public func ephemeralDataDirectory(for profileID: UUID) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("HeadlessHub-ephemeral-\(profileID.uuidString)", isDirectory: true)
    }

    public func removeDataDirectory(at url: URL) throws {
        try lock.withLock {
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) else { return }
            guard directory.boolValue else { return }
            do { try FileManager.default.removeItem(at: url) }
            catch { throw ProfileStoreError.removeDataDirectoryFailed(path: url.path, message: error.localizedDescription) }
        }
    }

    private func load<T: Decodable>(_ type: T.Type, name: String, fallback: T) throws -> T {
        let url = baseDirectoryURL.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return fallback }
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch { throw ProfileStoreError.readFailed(path: url.path, message: error.localizedDescription) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { return try decoder.decode(type, from: data) }
        catch { throw ProfileStoreError.decodingFailed(path: url.path, message: error.localizedDescription) }
    }

    private func save<T: Encodable>(_ value: T, name: String) throws {
        let url = baseDirectoryURL.appendingPathComponent(name)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data: Data
        do { data = try encoder.encode(value) }
        catch { throw ProfileStoreError.encodingFailed(error.localizedDescription) }
        do {
            try FileManager.default.createDirectory(at: baseDirectoryURL, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch { throw ProfileStoreError.writeFailed(path: url.path, message: error.localizedDescription) }
    }
}
