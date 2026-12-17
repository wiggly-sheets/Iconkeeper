import CoreServices
import Foundation

/// Recursive filesystem watcher for app folders. FSEvents reports bundle
/// replacements and in-place updates without periodic rescans.
public final class AppDirectoryWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.zeb.iconkeeper.app-watcher")
    private let onChange: @Sendable () -> Void
    private let paths: [String]
    private var stream: FSEventStreamRef?
    private let queueKey = DispatchSpecificKey<Void>()

    public init(paths: [String], onChange: @escaping @Sendable () -> Void) {
        self.paths = paths.filter { FileManager.default.fileExists(atPath: $0) }
        self.onChange = onChange
        queue.setSpecific(key: queueKey, value: ())
    }

    @discardableResult
    public func start() -> Bool {
        guard stream == nil, !paths.isEmpty else { return stream != nil }
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passRetained(self).toOpaque(),
            retain: nil,
            release: { info in
                guard let info else { return }
                Unmanaged<AppDirectoryWatcher>.fromOpaque(info).release()
            },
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
        ) else {
            if let info = context.info { Unmanaged<AppDirectoryWatcher>.fromOpaque(info).release() }
            return false
        }
        stream = created
        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            stream = nil
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return false
        }
        return true
    }

    public func stop() {
        let stopStream = {
            guard let stream = self.stream else { return }
            self.stream = nil
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            stopStream()
        } else {
            queue.sync(execute: stopStream)
        }
    }

    deinit { stop() }
}
