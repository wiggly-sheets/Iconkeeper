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

    public static func isValidBundleIdentifier(_ id: String) -> Bool {
        !id.isEmpty && id != "." && id != ".." && !id.contains("/") && !id.contains("\\")
            && !id.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f }
    }

    private static func safeFileName(_ id: String) -> String {
        isValidBundleIdentifier(id) ? id : "_invalid"
    }

    public func storedURL(for bundleIdentifier: String) -> URL {
        directory.appending(path: Self.safeFileName(bundleIdentifier))
    }

    public func hasCustomIcon(for bundleIdentifier: String) -> Bool {
        guard Self.isValidBundleIdentifier(bundleIdentifier) else { return false }
        return FileManager.default.fileExists(atPath: storedURL(for: bundleIdentifier).path)
    }

    public func storeIcon(at source: URL, for bundleIdentifier: String) throws {
        guard Self.isValidBundleIdentifier(bundleIdentifier) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let dest = storedURL(for: bundleIdentifier)
        let temp = directory.appending(path: ".tmp-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: source, to: temp)
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                _ = try FileManager.default.replaceItem(at: dest, withItemAt: temp, backupItemName: nil, options: [], resultingItemURL: nil)
            } else {
                try FileManager.default.moveItem(at: temp, to: dest)
            }
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    public func storeIcon(data: Data, for bundleIdentifier: String) throws {
        guard Self.isValidBundleIdentifier(bundleIdentifier) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: storedURL(for: bundleIdentifier), options: .atomic)
    }

    public func data(for bundleIdentifier: String) -> Data? {
        try? Data(contentsOf: storedURL(for: bundleIdentifier))
    }

    public func clearIcon(for bundleIdentifier: String) throws {
        guard Self.isValidBundleIdentifier(bundleIdentifier) else {
            throw CocoaError(.fileWriteUnknown)
        }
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