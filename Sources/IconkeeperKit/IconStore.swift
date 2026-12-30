import AppKit
import Foundation

/// System appearance that selects an app's optional dark icon variant.
public enum IconAppearance: String, Sendable, CaseIterable {
    case light, dark

    @MainActor public static var current: IconAppearance {
        NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }
}

/// Stores one custom-icon file per app, named after the app's display name
/// (for example `Nicotine+.png`). A hidden index maps bundle ids to file names,
/// with an optional second file for dark mode.
/// Mirrors Pictogram storage layout under our own bundle id.
public struct IconStore: Sendable {
    public let bundleIdentifier: String
    public let root: URL

    private struct Manifest: Codable, Sendable {
        var icons: [String: Entry] = [:]
        struct Entry: Codable, Sendable {
            var file: String?
            var darkFile: String?
        }
    }

    private enum Slot { case light, dark }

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

    static func normalizedExtension(_ ext: String?) -> String? {
        guard let ext else { return nil }
        let value = ext.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        guard !value.isEmpty, IconSource.rasterExtensions.contains(value) else { return nil }
        return value
    }

    static func fileExtension(for data: Data) -> String? {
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
        var used = Set(manifest.icons.filter { $0.key != bundleId }.flatMap { entry -> [String] in
            [entry.value.file, entry.value.darkFile].compactMap { $0?.lowercased() }
        })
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

    private func resolvedURL(for bundleIdentifier: String, file: String?) -> URL {
        let fallback = directory.appending(path: Self.safeFileName(bundleIdentifier))
        guard Self.isValidBundleIdentifier(bundleIdentifier),
              let file, !file.isEmpty else { return fallback }
        let url = directory.appending(path: file)
        return FileManager.default.fileExists(atPath: url.path) ? url : fallback
    }

    public func storedURL(for bundleIdentifier: String) -> URL {
        resolvedURL(for: bundleIdentifier, file: loadManifest().icons[bundleIdentifier]?.file)
    }

    /// Stored icon for the requested appearance. Falls back to the light icon
    /// when the app has no dark variant.
    public func storedURL(for bundleIdentifier: String, appearance: IconAppearance) -> URL {
        guard appearance == .dark,
              let entry = loadManifest().icons[bundleIdentifier],
              let darkFile = entry.darkFile, !darkFile.isEmpty,
              FileManager.default.fileExists(atPath: directory.appending(path: darkFile).path) else {
            return storedURL(for: bundleIdentifier)
        }
        return directory.appending(path: darkFile)
    }

    public func hasCustomIcon(for bundleIdentifier: String) -> Bool {
        guard Self.isValidBundleIdentifier(bundleIdentifier) else { return false }
        return FileManager.default.fileExists(atPath: storedURL(for: bundleIdentifier).path)
    }

    /// True when the app has a stored icon for this appearance. Dark mode falls
    /// back to the light icon; light mode has no icon if only dark is stored.
    public func hasIcon(for bundleIdentifier: String, appearance: IconAppearance) -> Bool {
        if appearance == .dark && hasDarkIcon(for: bundleIdentifier) { return true }
        return hasCustomIcon(for: bundleIdentifier)
    }

    public func hasDarkIcon(for bundleIdentifier: String) -> Bool {
        guard Self.isValidBundleIdentifier(bundleIdentifier),
              let darkFile = loadManifest().icons[bundleIdentifier]?.darkFile, !darkFile.isEmpty else {
            return false
        }
        return FileManager.default.fileExists(atPath: directory.appending(path: darkFile).path)
    }

    public func storeIcon(at source: URL, for bundleIdentifier: String, displayName: String? = nil) throws {
        let data = try Data(contentsOf: source)
        let ext = Self.normalizedExtension(source.pathExtension) ?? Self.fileExtension(for: data) ?? "png"
        try storeIcon(data: data, for: bundleIdentifier, displayName: displayName, fileExtension: ext)
    }

    public func storeIcon(data: Data, for bundleIdentifier: String, displayName: String? = nil, fileExtension: String? = nil) throws {
        try storeIcon(data: data, for: bundleIdentifier, displayName: displayName, fileExtension: fileExtension, slot: .light)
    }

    public func storeDarkIcon(at source: URL, for bundleIdentifier: String, displayName: String? = nil) throws {
        let data = try Data(contentsOf: source)
        let ext = Self.normalizedExtension(source.pathExtension) ?? Self.fileExtension(for: data) ?? "png"
        try storeDarkIcon(data: data, for: bundleIdentifier, displayName: displayName, fileExtension: ext)
    }

    public func storeDarkIcon(data: Data, for bundleIdentifier: String, displayName: String? = nil, fileExtension: String? = nil) throws {
        try storeIcon(data: data, for: bundleIdentifier, displayName: displayName, fileExtension: fileExtension, slot: .dark)
    }

    private func storeIcon(data: Data, for bundleIdentifier: String, displayName: String?, fileExtension: String?, slot: Slot) throws {
        guard Self.isValidBundleIdentifier(bundleIdentifier) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var manifest = loadManifest()
        let legacyName = Self.safeFileName(bundleIdentifier)
        let existingEntry = manifest.icons[bundleIdentifier]
        let previousEntryName = slot == .light ? existingEntry?.file : existingEntry?.darkFile
        let lightURL = storedURL(for: bundleIdentifier)
        let oldURL: URL? = slot == .light
            ? lightURL
            : existingEntry?.darkFile.map { directory.appending(path: $0) }
        let oldName = oldURL.flatMap { fm.fileExists(atPath: $0.path) ? $0.lastPathComponent : nil }
        let existingExt = Self.normalizedExtension(previousEntryName.map { ($0 as NSString).pathExtension })
            ?? Self.normalizedExtension(oldName.map { ($0 as NSString).pathExtension })
        let ext = Self.normalizedExtension(fileExtension) ?? Self.fileExtension(for: data) ?? existingExt ?? "png"
        let lightName = (slot == .light ? previousEntryName : nil) ?? existingEntry?.file ?? legacyName
        var base = Self.fileBaseName(displayName: displayName, bundleIdentifier: bundleIdentifier)
        if slot == .dark { base += " Dark" }
        var ownFiles: Set<String> = []
        if slot == .light {
            ownFiles.insert(legacyName)
            if let file = existingEntry?.file { ownFiles.insert(file) }
            if let previousEntryName { ownFiles.insert(previousEntryName) }
            if let oldName { ownFiles.insert(oldName) }
        } else {
            if let darkFile = existingEntry?.darkFile { ownFiles.insert(darkFile) }
            if let previousEntryName { ownFiles.insert(previousEntryName) }
            if let oldName { ownFiles.insert(oldName) }
        }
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
        var entry = existingEntry ?? Manifest.Entry(
            file: fm.fileExists(atPath: lightURL.path) ? lightName : nil
        )
        if slot == .light {
            entry.file = name
        } else {
            entry.darkFile = name
        }
        manifest.icons[bundleIdentifier] = entry
        do {
            try saveManifest(manifest)
        } catch {
            if oldName != name { try? fm.removeItem(at: dest) }
            throw error
        }
        if let oldURL, let oldName, oldName != name, fm.fileExists(atPath: oldURL.path) {
            try? fm.removeItem(at: oldURL)
        }
    }

    public func data(for bundleIdentifier: String) -> Data? {
        try? Data(contentsOf: storedURL(for: bundleIdentifier))
    }

    public func darkData(for bundleIdentifier: String) -> Data? {
        guard hasDarkIcon(for: bundleIdentifier) else { return nil }
        return try? Data(contentsOf: storedURL(for: bundleIdentifier, appearance: .dark))
    }

    public func clearDarkIcon(for bundleIdentifier: String) throws {
        guard Self.isValidBundleIdentifier(bundleIdentifier) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let fm = FileManager.default
        var manifest = loadManifest()
        guard var entry = manifest.icons[bundleIdentifier], let darkFile = entry.darkFile else { return }
        let url = directory.appending(path: darkFile)
        if fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }
        entry.darkFile = nil
        if entry.file == nil || !fm.fileExists(atPath: directory.appending(path: entry.file!).path) {
            manifest.icons.removeValue(forKey: bundleIdentifier)
        } else {
            manifest.icons[bundleIdentifier] = entry
        }
        try saveManifest(manifest)
    }

    /// Removes only the light icon, keeping any dark variant entry.
    public func clearLightIcon(for bundleIdentifier: String) throws {
        guard Self.isValidBundleIdentifier(bundleIdentifier) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let fm = FileManager.default
        var manifest = loadManifest()
        let entry = manifest.icons[bundleIdentifier]
        let url = storedURL(for: bundleIdentifier)
        if fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }
        let legacy = directory.appending(path: Self.safeFileName(bundleIdentifier))
        if legacy.path != url.path, fm.fileExists(atPath: legacy.path) {
            try fm.removeItem(at: legacy)
        }
        if var entry {
            entry.file = nil
            if let darkFile = entry.darkFile,
               fm.fileExists(atPath: directory.appending(path: darkFile).path) {
                manifest.icons[bundleIdentifier] = entry
            } else {
                manifest.icons.removeValue(forKey: bundleIdentifier)
            }
            try saveManifest(manifest)
        }
    }

    public func clearIcon(for bundleIdentifier: String) throws {
        guard Self.isValidBundleIdentifier(bundleIdentifier) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let fm = FileManager.default
        let manifest = loadManifest()
        let entry = manifest.icons[bundleIdentifier]
        let url = storedURL(for: bundleIdentifier)
        if fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }
        if let darkFile = entry?.darkFile {
            let darkURL = directory.appending(path: darkFile)
            if fm.fileExists(atPath: darkURL.path) {
                try fm.removeItem(at: darkURL)
            }
        }
        let legacy = directory.appending(path: Self.safeFileName(bundleIdentifier))
        if legacy.path != url.path, fm.fileExists(atPath: legacy.path) {
            try fm.removeItem(at: legacy)
        }
        var updated = manifest
        if updated.icons.removeValue(forKey: bundleIdentifier) != nil {
            try saveManifest(updated)
        }
    }

    public func storedBundleIdentifiers() -> [String] {
        let fm = FileManager.default
        let manifest = loadManifest()
        var ids = Set<String>()
        for (id, entry) in manifest.icons {
            let files = [entry.file, entry.darkFile].compactMap { $0 }
            if files.contains(where: { fm.fileExists(atPath: directory.appending(path: $0).path) }) {
                ids.insert(id)
            }
        }
        let referenced = Set(manifest.icons.values.flatMap { [$0.file, $0.darkFile].compactMap { $0 } })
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
            var newest: Date?
            for file in [entry.file, entry.darkFile].compactMap({ $0 }) {
                let url = directory.appending(path: file)
                if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                    newest = max(newest ?? date, date)
                    referenced.insert(file)
                }
            }
            if let newest { dates[id] = newest }
        }
        let items = (try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        for url in items where !url.lastPathComponent.hasPrefix(".") && !referenced.contains(url.lastPathComponent) {
            if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                dates[url.lastPathComponent] = max(date, dates[url.lastPathComponent] ?? date)
            }
        }
        return dates
    }

    /// Renames stored icons to match each app's current display name, including
    /// legacy bundle-id files and dark variants. Returns true when any name or index entry changed.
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
            let entry = manifest.icons[app.bundleIdentifier]
            let entryName = entry?.file
            var sourceName: String?
            if let entryName, fm.fileExists(atPath: directory.appending(path: entryName).path) {
                sourceName = entryName
            } else if fm.fileExists(atPath: directory.appending(path: legacyName).path) {
                sourceName = legacyName
            }
            let darkName = entry?.darkFile
            let darkSourceName = darkName.flatMap {
                fm.fileExists(atPath: directory.appending(path: $0).path) ? $0 : nil
            }
            guard sourceName != nil || darkSourceName != nil else { continue }
            let base = Self.fileBaseName(displayName: app.name, bundleIdentifier: app.bundleIdentifier)
            var newEntry = entry ?? Manifest.Entry(file: nil)
            if let sourceName {
                let sourceURL = directory.appending(path: sourceName)
                let ext = Self.normalizedExtension((sourceName as NSString).pathExtension)
                    ?? (try? Data(contentsOf: sourceURL)).flatMap { Self.fileExtension(for: $0) }
                    ?? "png"
                var lightOwn: Set<String> = [legacyName, sourceName]
                if let entryName { lightOwn.insert(entryName) }
                let destName = uniqueFileName(base: base, ext: ext, bundleId: app.bundleIdentifier, manifest: manifest, ownFiles: lightOwn, fm: fm)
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
                if newEntry.file != destName {
                    newEntry.file = destName
                    changed = true
                }
            }
            if let darkSourceName, let darkName {
                let darkSource = directory.appending(path: darkSourceName)
                let darkExt = Self.normalizedExtension((darkName as NSString).pathExtension)
                    ?? (try? Data(contentsOf: darkSource)).flatMap { Self.fileExtension(for: $0) }
                    ?? "png"
                var darkOwn: Set<String> = [darkName, darkSourceName]
                if let currentDark = entry?.darkFile { darkOwn.insert(currentDark) }
                let darkDestName = uniqueFileName(base: base + " Dark", ext: darkExt, bundleId: app.bundleIdentifier, manifest: manifest, ownFiles: darkOwn, fm: fm)
                if darkSourceName != darkDestName {
                    let darkDest = directory.appending(path: darkDestName)
                    do {
                        try fm.moveItem(at: darkSource, to: darkDest)
                    } catch {
                        for move in moves.reversed() { try? fm.moveItem(at: move.to, to: move.from) }
                        return false
                    }
                    moves.append((darkSource, darkDest))
                    changed = true
                }
                if newEntry.darkFile != darkDestName {
                    newEntry.darkFile = darkDestName
                    changed = true
                }
            }
            if manifest.icons[app.bundleIdentifier]?.file != newEntry.file
                || manifest.icons[app.bundleIdentifier]?.darkFile != newEntry.darkFile {
                manifest.icons[app.bundleIdentifier] = newEntry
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
