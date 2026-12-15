import Foundation

/// Lists apps in /Applications via Spotlight, plus system apps via filesystem scan
/// (Spotlight does not index /System). Like Pictogram, extended to system bundles.
@MainActor
@Observable
public final class ApplicationsScanner {
    public private(set) var apps: [AppRecord] = []
    @ObservationIgnored public var onUpdate: (([AppRecord]) -> Void)?

    @ObservationIgnored private let query = NSMetadataQuery()
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []
    @ObservationIgnored private var started = false

    public init() {}

    public func start() {
        guard !started else { return }
        started = true
        query.predicate = NSPredicate(format: "kMDItemContentType == 'com.apple.application-bundle'")
        query.searchScopes = [URL(fileURLWithPath: "/Applications")]
        query.valueListAttributes = [
            NSMetadataItemDisplayNameKey,
            NSMetadataItemCFBundleIdentifierKey,
            NSMetadataItemPathKey,
        ]
        // Initial gathering posts DidFinishGathering, later changes post DidUpdate.
        // Raw names: macOS 27 SDK renamed the imported constants.
        for name in ["NSMetadataQueryDidUpdateNotification", "NSMetadataQueryDidFinishGatheringNotification"] {
            tokens.append(NotificationCenter.default.addObserver(
                forName: NSNotification.Name(rawValue: name), object: query, queue: nil
            ) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            })
        }
        query.start()
        refresh()
    }

    public func stop() {
        if started { query.stop() }
        for token in tokens { NotificationCenter.default.removeObserver(token) }
        tokens = []
        started = false
    }

    public func restart() {
        stop()
        start()
    }

    /// System app locations Spotlight does not index.
    static let filesystemDirectories = [
        "/System/Applications",
        "/System/Applications/Utilities",
        "/System/Library/CoreServices",
    ]

    /// Bundles directly inside `directory`. Agents (LSUIElement) skipped unless `includeAgents`.
    public static func scan(directory: String, includeAgents: Bool, requireIcon: Bool = false) -> [AppRecord] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: directory) else { return [] }
        var records: [AppRecord] = []
        for entry in entries.sorted() where entry.hasSuffix(".app") {
            let path = (directory as NSString).appendingPathComponent(entry)
            let plistPath = path + "/Contents/Info.plist"
            guard let plist = NSDictionary(contentsOfFile: plistPath) as? [String: Any],
                  let bundleId = plist["CFBundleIdentifier"] as? String, !bundleId.isEmpty
            else { continue }
            if !includeAgents, isAgent(plist) { continue }
            if requireIcon {
                let iconFile = plist["CFBundleIconFile"] as? String
                let iconName = plist["CFBundleIconName"] as? String
                guard (iconFile != nil && iconFile!.isEmpty == false) || (iconName != nil && iconName!.isEmpty == false) else { continue }
            }
            // Some bundles have invisible display names (e.g. U+200E): require a real letter/digit.
            let candidates = [plist["CFBundleDisplayName"] as? String, plist["CFBundleName"] as? String,
                              (entry as NSString).deletingPathExtension]
            var name = candidates.compactMap { $0 }.first { candidate in
                candidate.contains { $0.isLetter || $0.isNumber }
            } ?? (entry as NSString).deletingPathExtension
            if !name.hasSuffix(".app") { name += ".app" }
            records.append(AppRecord(name: name, bundleIdentifier: bundleId, path: path))
        }
        return records
    }

    private static func isAgent(_ plist: [String: Any]) -> Bool {
        switch plist["LSUIElement"] {
        case let value as Bool: value
        case let value as NSNumber: value.boolValue
        case let value as String: value == "1" || value.lowercased() == "true"
        default: false
        }
    }

    private func refresh() {
        var byPath: [String: AppRecord] = [:]
        for item in query.results.compactMap({ $0 as? NSMetadataItem }) {
            guard let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                  path.hasSuffix(".app"), byPath[path] == nil,
                  let bundleId = item.value(forAttribute: NSMetadataItemCFBundleIdentifierKey) as? String,
                  !bundleId.isEmpty
            else { continue }
            let name = (item.value(forAttribute: NSMetadataItemDisplayNameKey) as? String)
                ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            byPath[path] = AppRecord(name: name, bundleIdentifier: bundleId, path: path)
        }
        for directory in Self.filesystemDirectories {
            let isCoreServices = directory.hasSuffix("CoreServices")
            for record in Self.scan(directory: directory, includeAgents: false, requireIcon: isCoreServices) {
                if byPath[record.path] == nil { byPath[record.path] = record }
            }
        }
        // Symlink aliases (e.g. /Applications/Safari.app) point at the same bundle: keep shorter path.
        var byResolved: [String: AppRecord] = [:]
        for record in byPath.values {
            let key = URL(fileURLWithPath: record.path).resolvingSymlinksInPath().path
            if let existing = byResolved[key] {
                if record.path.count < existing.path.count { byResolved[key] = record }
            } else {
                byResolved[key] = record
            }
        }
        let records = byResolved.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        apps = records
        onUpdate?(records)
    }
}