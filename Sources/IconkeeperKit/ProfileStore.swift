import Foundation

public enum ProfileError: LocalizedError {
    case invalidName(String)

    public var errorDescription: String? {
        switch self {
        case .invalidName(let name): "Invalid profile name \"\(name)\": names cannot be empty, \".\", \"..\", or contain \"/\", \"\\\\\", or control characters."
        }
    }
}

/// Named sets of stored custom icons (profiles/themes).
/// Files live in Profiles/<name>/<target bundle id>, mirroring IconStore layout.
/// Optional dark variants live in Profiles/<name>/.dark/<bundle id>.
public struct IconProfileStore: Sendable {
    public let root: URL
    public let bundleIdentifier: String

    public init(bundleIdentifier: String = "com.zeb.iconkeeper", root: URL? = nil) {
        self.bundleIdentifier = bundleIdentifier
        self.root = root ?? URL.applicationSupportDirectory
    }

    public var directory: URL {
        root.appending(path: bundleIdentifier).appending(path: "Profiles")
    }

    public static func sanitizedName(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != "..",
              !trimmed.contains("/"), !trimmed.contains("\\"),
              !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else {
            return nil
        }
        return trimmed
    }

    public func listProfiles() throws -> [String] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let items = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey])
        return items.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .map(\.lastPathComponent)
            .sorted()
    }

    public func saveProfile(name: String, from store: IconStore) throws {
        guard let name = Self.sanitizedName(name) else { throw ProfileError.invalidName(name) }
        let destination = directory.appending(path: name)
        let staging = directory.appending(path: name + ".staging-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            for bundleId in store.storedBundleIdentifiers() {
                if store.hasCustomIcon(for: bundleId) {
                    let source = store.storedURL(for: bundleId)
                    try FileManager.default.copyItem(at: source, to: staging.appending(path: bundleId))
                }
                if store.hasDarkIcon(for: bundleId) {
                    let darkDir = staging.appending(path: ".dark", directoryHint: .isDirectory)
                    try FileManager.default.createDirectory(at: darkDir, withIntermediateDirectories: true)
                    let darkSource = store.storedURL(for: bundleId, appearance: .dark)
                    try FileManager.default.copyItem(at: darkSource, to: darkDir.appending(path: bundleId))
                }
            }
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: staging, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    public func profileIcons(name: String) -> [(bundleIdentifier: String, url: URL)] {
        guard let name = Self.sanitizedName(name) else { return [] }
        let dir = directory.appending(path: name)
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        return files.filter {
            !$0.lastPathComponent.hasPrefix(".")
                && (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        }
            .map { (bundleIdentifier: $0.lastPathComponent, url: $0) }
            .sorted { $0.bundleIdentifier < $1.bundleIdentifier }
    }

    public func profileDarkIcons(name: String) -> [(bundleIdentifier: String, url: URL)] {
        guard let name = Self.sanitizedName(name) else { return [] }
        let dir = directory.appending(path: name).appending(path: ".dark", directoryHint: .isDirectory)
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        return files.filter {
            !$0.lastPathComponent.hasPrefix(".")
                && (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        }
            .map { (bundleIdentifier: $0.lastPathComponent, url: $0) }
            .sorted { $0.bundleIdentifier < $1.bundleIdentifier }
    }

    public func deleteProfile(name: String) throws {
        guard let name = Self.sanitizedName(name) else { throw ProfileError.invalidName(name) }
        try FileManager.default.removeItem(at: directory.appending(path: name))
    }
}
