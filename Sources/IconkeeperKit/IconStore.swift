import Foundation

/// Stores one custom-icon file per app, named by target bundle id (no extension).
/// Mirrors Pictogram storage layout under our own bundle id.
public struct IconStore: Sendable {
    public let bundleIdentifier: String
    public let root: URL

    public init(bundleIdentifier: String = "com.zeb.iconkeeper", root: URL? = nil) {
        self.bundleIdentifier = bundleIdentifier
        self.root = root ?? URL.applicationSupportDirectory
    }

    public var directory: URL {
        root.appending(path: bundleIdentifier, directoryHint: .isDirectory)
            .appending(path: "Custom Icons", directoryHint: .isDirectory)
    }

    public func storedURL(for bundleIdentifier: String) -> URL {
        directory.appending(path: bundleIdentifier)
    }

    public func hasCustomIcon(for bundleIdentifier: String) -> Bool {
        FileManager.default.fileExists(atPath: storedURL(for: bundleIdentifier).path)
    }

    public func storeIcon(at source: URL, for bundleIdentifier: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let dest = storedURL(for: bundleIdentifier)
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.copyItem(at: source, to: dest)
    }

    public func storeIcon(data: Data, for bundleIdentifier: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: storedURL(for: bundleIdentifier), options: .atomic)
    }

    public func data(for bundleIdentifier: String) -> Data? {
        try? Data(contentsOf: storedURL(for: bundleIdentifier))
    }

    public func clearIcon(for bundleIdentifier: String) throws {
        let dest = storedURL(for: bundleIdentifier)
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
    }

    public func storedBundleIdentifiers() -> [String] {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return items.sorted()
    }
}