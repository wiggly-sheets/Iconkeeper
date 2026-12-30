import Foundation

public struct IconHistoryEntry: Sendable, Identifiable, Hashable {
    public let url: URL
    public let date: Date
    public var id: String { url.path }
}

/// Recent applied icons per app. Files live under
/// `Icon History/<bundle id>/<timestamp>-<uuid>.<ext>`, newest first.
public struct IconHistoryStore: Sendable {
    public let bundleIdentifier: String
    public let root: URL
    public let maxEntries: Int

    public init(bundleIdentifier: String = "com.zeb.iconkeeper", root: URL? = nil, maxEntries: Int = 5) {
        self.bundleIdentifier = bundleIdentifier
        self.root = root ?? URL.applicationSupportDirectory
        self.maxEntries = max(1, maxEntries)
    }

    public var baseDirectory: URL {
        root.appending(path: bundleIdentifier).appending(path: "Icon History", directoryHint: .isDirectory)
    }

    private func directory(for bundleID: String, appearance: IconAppearance = .light) -> URL? {
        guard IconStore.isValidBundleIdentifier(bundleID) else { return nil }
        let appDirectory = baseDirectory.appending(path: bundleID, directoryHint: .isDirectory)
        return appearance == .dark
            ? appDirectory.appending(path: "dark", directoryHint: .isDirectory)
            : appDirectory
    }

    public func entries(for bundleID: String, appearance: IconAppearance = .light) -> [IconHistoryEntry] {
        guard let dir = directory(for: bundleID, appearance: appearance),
              let urls = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
              ) else { return [] }
        return urls.compactMap { url -> IconHistoryEntry? in
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
            return IconHistoryEntry(url: url, date: Self.date(fromFileName: url.lastPathComponent))
        }
        .sorted { $0.url.lastPathComponent > $1.url.lastPathComponent }
    }

    public func hasEntries() -> Bool {
        guard let apps = try? FileManager.default.contentsOfDirectory(atPath: baseDirectory.path) else { return false }
        return apps.contains { app in
            !entries(for: app).isEmpty || !entries(for: app, appearance: .dark).isEmpty
        }
    }

    public func record(data: Data, for bundleID: String, fileExtension: String? = nil,
                       appearance: IconAppearance = .light, date: Date = Date()) throws {
        guard let dir = directory(for: bundleID, appearance: appearance) else { throw CocoaError(.fileWriteUnknown) }
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let ext = IconStore.normalizedExtension(fileExtension) ?? IconStore.fileExtension(for: data) ?? "png"
        let micros = Int64(date.timeIntervalSince1970 * 1_000_000)
        let name = String(format: "%016lld", micros) + "-\(UUID().uuidString).\(ext)"
        let dest = dir.appending(path: name)
        try data.write(to: dest, options: .atomic)
        for entry in entries(for: bundleID, appearance: appearance) where entry.url.lastPathComponent != dest.lastPathComponent {
            if (try? Data(contentsOf: entry.url)) == data {
                try? fm.removeItem(at: entry.url)
            }
        }
        for entry in entries(for: bundleID, appearance: appearance).dropFirst(maxEntries) {
            try? fm.removeItem(at: entry.url)
        }
    }

    public func clear(for bundleID: String) throws {
        guard let dir = directory(for: bundleID), FileManager.default.fileExists(atPath: dir.path) else { return }
        try FileManager.default.removeItem(at: dir)
    }

    public func clearAll() throws {
        if FileManager.default.fileExists(atPath: baseDirectory.path) {
            try FileManager.default.removeItem(at: baseDirectory)
        }
    }

    private static func date(fromFileName name: String) -> Date {
        let stamp = name.prefix { $0 != "-" }
        let micros = Int64(stamp) ?? 0
        return Date(timeIntervalSince1970: Double(micros) / 1_000_000)
    }
}
