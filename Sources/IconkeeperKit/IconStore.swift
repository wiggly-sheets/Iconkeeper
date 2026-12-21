import Foundation

/// Stores one custom-icon file per app, named after the app's display name
/// (for example `Nicotine+.png`). A hidden index maps bundle ids to file names.
/// Mirrors Pictogram storage layout under our own bundle id.
public struct IconStore: Sendable {
    public let bundleIdentifier: String
    public let root: URL

    private struct Manifest: Codable, Sendable {
        var icons: [String: Entry] = [:]
        struct Entry: Codable, Sendable {
            var file: String
        }
    }

    public init(bundleIdentifier: String = "com.zeb.iconkeeper", root: URL? = nil) {
        self.bundleIdentifier = bundleIdentifier
        self.root = root ?? URL.applicationSupportDirectory
    }

    public var directory: URL {
        root.appending(path: bundleIdentifier, directoryHint: .isDirectory)
            .appending(path: "Custom Icons", directoryHint: .isDirectory)
    }

    private var manifestURL: URL {
        directory.appending(path: ".index.json")
    }

    private func loadManifest() -> Manifest {
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else {
            return Manifest()
        }
        return manifest
    }

    private func saveManifest(_ manifest: Manifest) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(manifest)
        try data.write(to: manifestURL, options: .atomic)
    }

    public static func isValidBundleIdentifier(_ id: String) -> Bool {
        !id.isEmpty && id != "." && id != ".." && !id.contains("/") && !id.contains("\\")
            && !id.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f }
    }

    private static func safeFileName(_ id: String) -> String {
        isValidBundleIdentifier(id) ? id : "_invalid"
    }

    static func fileBaseName(displayName: String?, bundleIdentifier: String) -> String {
        var name = (displayName ?? bundleIdentifier).trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix(".app") { name.removeLast(4) }
        var safe = ""
        for character in name {
            if character == "/" || character == ":" || character == "\\" {
                safe.append("-")
            } else if character.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) {
                continue
            } else {
                safe.append(character)
            }
        }
        while safe.hasPrefix(".") { safe.removeFirst() }
        safe = safe.trimmingCharacters(in: .whitespacesAndNewlines)
        if safe.isEmpty { return safeFileName(bundleIdentifier) }
        while safe.utf8.count > 200 { safe.removeLast() }
        return safe
    }

    private static func normalizedExtension(_ ext: String?) -> String? {
        guard let ext else { return nil }
        let value = ext.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        guard !value.isEmpty, IconSource.rasterExtensions.contains(value) else { return nil }
        return value
    }

    private static func fileExtension(for data: Data) -> String? {
        let bytes = Array(data.prefix(16))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if bytes.starts(with: Array("icns".utf8)) { return "icns" }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if bytes.starts(with: Array("GIF8".utf8)) { return "gif" }
        if bytes.starts(with: [0x49, 0x49, 0x2A, 0x00]) || bytes.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) { return "tiff" }
        if bytes.count >= 12, Array(bytes[0..<4]) == Array("RIFF".utf8), Array(bytes[8..<12]) == Array("WEBP".utf8) {
            return "webp"
        }
        if bytes.count >= 12, Array(bytes[4..<8]) == Array("ftyp".utf8) {
            let brand = String(bytes: bytes[8..<12], encoding: .ascii) ?? ""
            if brand.hasPrefix("heic") || brand.hasPrefix("heix") || brand.hasPrefix("mif1") { return "heic" }
        }
        return nil
    }

    private func uniqueFileName(base: String, ext: String, bundleId: String, manifest: Manifest,
                                ownFiles: Set<String>, fm: FileManager) -> String {
        var used = Set(manifest.icons.filter { $0.key != bundleId }.map { $0.value.file.lowercased() })
        let existing = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in existing where !name.hasPrefix(".") && !ownFiles.contains(name) {
            used.insert(name.lowercased())
        }
        var candidate = "\(base).\(ext)"
        var index = 2
        while used.contains(candidate.lowercased()) {
            candidate = "\(base) (\(index)).\(ext)"
            index += 1
        }
        return candidate
    }

    public func storedURL(for bundleIdentifier: String) -> URL {
        let fallback = directory.appending(path: Self.safeFileName(bundleIdentifier))
        guard Self.isValidBundleIdentifier(bundleIdentifier),
              let entry = loadManifest().icons[bundleIdentifier], !entry.file.isEmpty else {
            return fallback
        }
        let url = directory.appending(path: entry.file)
        return FileManager.default.fileExists(atPath: url.path) ? url : fallback
    }

    public func hasCustomIcon(for bundleIdentifier: String) -> Bool {
        guard Self.isValidBundleIdentifier(bundleIdentifier) else { return false }
        return FileManager.default.fileExists(atPath: storedURL(for: bundleIdentifier).path)
    }

    public func storeIcon(at source: URL, for bundleIdentifier: String, displayName: String? = nil) throws {
        let data = try Data(contentsOf: source)
        let ext = Self.normalizedExtension(source.pathExtension) ?? Self.fileExtension(for: data) ?? "png"
        try storeIcon(data: data, for: bundleIdentifier, displayName: displayName, fileExtension: ext)
    }

    public func storeIcon(data: Data, for bundleIdentifier: String, displayName: String? = nil, fileExtension: String? = nil) throws {
        guard Self.isValidBundleIdentifier(bundleIdentifier) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var manifest = loadManifest()
        let legacyName = Self.safeFileName(bundleIdentifier)
        let previousEntryName = manifest.icons[bundleIdentifier]?.file
        let oldURL = storedURL(for: bundleIdentifier)
        let oldName = fm.fileExists(atPath: oldURL.path) ? oldURL.lastPathComponent : nil
        let existingExt = Self.normalizedExtension(previousEntryName.map { ($0 as NSString).pathExtension })
            ?? Self.normalizedExtension(oldName.map { ($0 as NSString).pathExtension })
        let ext = Self.normalizedExtension(fileExtension) ?? Self.fileExtension(for: data) ?? existingExt ?? "png"
        let base = Self.fileBaseName(displayName: displayName, bundleIdentifier: bundleIdentifier)
        var ownFiles: Set<String> = [legacyName]
        if let previousEntryName { ownFiles.insert(previousEntryName) }
        if let oldName { ownFiles.insert(oldName) }
        let name = uniqueFileName(base: base, ext: ext, bundleId: bundleIdentifier, manifest: manifest, ownFiles: ownFiles, fm: fm)
        let dest = directory.appending(path: name)
        let temp = directory.appending(path: ".tmp-\(UUID().uuidString)")
        try data.write(to: temp, options: .atomic)
        do {
            if fm.fileExists(atPath: dest.path) {
                _ = try fm.replaceItem(at: dest, withItemAt: temp, backupItemName: nil, options: [], resultingItemURL: nil)
            } else {
                try fm.moveItem(at: temp, to: dest)
            }
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
        manifest.icons[bundleIdentifier] = .init(file: name)
        do {
            try saveManifest(manifest)
        } catch {
            if oldName != name { try? fm.removeItem(at: dest) }
            throw error
        }
        if let oldName, oldName != name, fm.fileExists(atPath: oldURL.path) {
            try? fm.removeItem(at: oldURL)
        }
    }

    public func data(for bundleIdentifier: String) -> Data? {
        try? Data(contentsOf: storedURL(for: bundleIdentifier))
    }

    public func clearIcon(for bundleIdentifier: String) throws {
        guard Self.isValidBundleIdentifier(bundleIdentifier) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let fm = FileManager.default
        let url = storedURL(for: bundleIdentifier)
        if fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }
        let legacy = directory.appending(path: Self.safeFileName(bundleIdentifier))
        if legacy.path != url.path, fm.fileExists(atPath: legacy.path) {
            try fm.removeItem(at: legacy)
        }
        var manifest = loadManifest()
        if manifest.icons.removeValue(forKey: bundleIdentifier) != nil {
            try saveManifest(manifest)
        }
    }

    public func storedBundleIdentifiers() -> [String] {
        let fm = FileManager.default
        let manifest = loadManifest()
        var ids = Set<String>()
        for (id, entry) in manifest.icons where fm.fileExists(atPath: directory.appending(path: entry.file).path) {
            ids.insert(id)
        }
        let referenced = Set(manifest.icons.values.map(\.file))
        let items = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        for item in items where !item.hasPrefix(".") && !referenced.contains(item) {
            ids.insert(item)
        }
        return ids.sorted()
    }

    /// Modification dates for stored icons keyed by bundle id, including legacy files.
    public func storedIconModificationDates() -> [String: Date] {
        let fm = FileManager.default
        let manifest = loadManifest()
        var dates: [String: Date] = [:]
        var referenced = Set<String>()
        for (id, entry) in manifest.icons {
            let url = directory.appending(path: entry.file)
            if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                dates[id] = date
                referenced.insert(entry.file)
            }
        }
        let items = (try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        for url in items where !url.lastPathComponent.hasPrefix(".") && !referenced.contains(url.lastPathComponent) {
            if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                dates[url.lastPathComponent] = date
            }
        }
        return dates
    }

    /// Renames stored icons to match each app's current display name, including
    /// legacy bundle-id files. Returns true when any name or index entry changed.
    @discardableResult
    public func renameStoredIcons(for apps: [AppRecord]) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return false }
        var manifest = loadManifest()
        var moves: [(from: URL, to: URL)] = []
        var changed = false
        for app in apps {
            guard Self.isValidBundleIdentifier(app.bundleIdentifier) else { continue }
            let legacyName = Self.safeFileName(app.bundleIdentifier)
            let entryName = manifest.icons[app.bundleIdentifier]?.file
            let sourceName: String
            if let entryName, fm.fileExists(atPath: directory.appending(path: entryName).path) {
                sourceName = entryName
            } else if fm.fileExists(atPath: directory.appending(path: legacyName).path) {
                sourceName = legacyName
            } else {
                continue
            }
            let sourceURL = directory.appending(path: sourceName)
            let ext = Self.normalizedExtension((sourceName as NSString).pathExtension)
                ?? (try? Data(contentsOf: sourceURL)).flatMap { Self.fileExtension(for: $0) }
                ?? "png"
            let base = Self.fileBaseName(displayName: app.name, bundleIdentifier: app.bundleIdentifier)
            var ownFiles: Set<String> = [sourceName, legacyName]
            if let entryName { ownFiles.insert(entryName) }
            let destName = uniqueFileName(base: base, ext: ext, bundleId: app.bundleIdentifier, manifest: manifest, ownFiles: ownFiles, fm: fm)
            if sourceName != destName {
                let destURL = directory.appending(path: destName)
                do {
                    try fm.moveItem(at: sourceURL, to: destURL)
                } catch {
                    for move in moves.reversed() { try? fm.moveItem(at: move.to, to: move.from) }
                    return false
                }
                moves.append((sourceURL, destURL))
                changed = true
            }
            if manifest.icons[app.bundleIdentifier]?.file != destName {
                manifest.icons[app.bundleIdentifier] = .init(file: destName)
                changed = true
            }
        }
        guard changed else { return false }
        do {
            try saveManifest(manifest)
        } catch {
            for move in moves.reversed() { try? fm.moveItem(at: move.to, to: move.from) }
            return false
        }
        return true
    }
}
