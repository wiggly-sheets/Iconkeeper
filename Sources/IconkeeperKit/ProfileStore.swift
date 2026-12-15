import Foundation

public enum ProfileError: Error {
    case invalidName(String)
}

/// Named sets of stored custom icons (profiles/themes).
/// Files live in Profiles/<name>/<target bundle id>, mirroring IconStore layout.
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

    public func listProfiles() -> [String] {
        guard let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return []
        }
        return items.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .map(\.lastPathComponent)
            .sorted()
    }

    public func saveProfile(name: String, from store: IconStore) throws {
        guard let name = Self.sanitizedName(name) else { throw ProfileError.invalidName(name) }
        let destination = directory.appending(path: name)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: store.directory, includingPropertiesForKeys: nil) else { return }
        for file in files {
            try FileManager.default.copyItem(at: file, to: destination.appending(path: file.lastPathComponent))
        }
    }

    public func profileIcons(name: String) -> [(bundleIdentifier: String, url: URL)] {
        guard let name = Self.sanitizedName(name) else { return [] }
        let dir = directory.appending(path: name)
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return files.map { (bundleIdentifier: $0.lastPathComponent, url: $0) }
            .sorted { $0.bundleIdentifier < $1.bundleIdentifier }
    }

    public func deleteProfile(name: String) throws {
        guard let name = Self.sanitizedName(name) else { throw ProfileError.invalidName(name) }
        try FileManager.default.removeItem(at: directory.appending(path: name))
    }
}
