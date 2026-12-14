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
