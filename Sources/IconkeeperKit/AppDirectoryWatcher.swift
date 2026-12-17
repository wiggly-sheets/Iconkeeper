import CoreServices
import Foundation

/// Recursive filesystem watcher for app folders. FSEvents reports bundle
/// replacements and in-place updates without periodic rescans.
public final class AppDirectoryWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.zeb.iconkeeper.app-watcher")
    private let onChange: @Sendable () -> Void
    private let paths: [String]
    private var stream: FSEventStreamRef?

    public init(paths: [String], onChange: @escaping @Sendable () -> Void) {
        self.paths = paths.filter { FileManager.default.fileExists(atPath: $0) }
        self.onChange = onChange
    }

    @discardableResult
    public func start() -> Bool {
        guard stream == nil, !paths.isEmpty else { return stream != nil }
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<AppDirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
            watcher.onChange()
        }
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot
        )
        guard let created = FSEventStreamCreate(
            kCFAllocatorDefault, callback, &context, paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, flags
        ) else { return false }
        stream = created
        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            stream = nil
            return false
        }
        return true
    }

    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit { stop() }
}
