import Foundation

/// Lists apps in /Applications via Spotlight metadata query, like Pictogram.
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

    private func refresh() {
        var seen = Set<String>()
        var records: [AppRecord] = []
        for item in query.results.compactMap({ $0 as? NSMetadataItem }) {
            guard let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                  path.hasSuffix(".app"), !seen.contains(path),
                  let bundleId = item.value(forAttribute: NSMetadataItemCFBundleIdentifierKey) as? String,
                  !bundleId.isEmpty
            else { continue }
            seen.insert(path)
            let name = (item.value(forAttribute: NSMetadataItemDisplayNameKey) as? String)
                ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            records.append(AppRecord(name: name, bundleIdentifier: bundleId, path: path))
        }
        records.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        apps = records
        onUpdate?(records)
    }
}