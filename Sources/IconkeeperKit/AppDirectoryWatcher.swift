import CoreServices
import Foundation

/// Recursive filesystem watcher for app folders. FSEvents reports bundle
/// replacements and in-place updates without periodic rescans.
public final class AppDirectoryWatcher: @unchecked Sendable {
    private final class CallbackBox {
        weak var watcher: AppDirectoryWatcher?
        init(watcher: AppDirectoryWatcher) { self.watcher = watcher }
    }

    private let queue = DispatchQueue(label: "com.zeb.iconkeeper.app-watcher")
    private let onChange: @Sendable () -> Void
    private let requestedPaths: [String]
    private let debounce: DispatchTimeInterval
    private let queueKey = DispatchSpecificKey<Void>()
    private var stream: FSEventStreamRef?
    private var streamPaths: Set<String> = []
    private var missingWatches: [String: DispatchSourceFileSystemObject] = [:]
    private var pendingChange: DispatchWorkItem?

    public init(paths: [String], debounce: DispatchTimeInterval = .milliseconds(250), onChange: @escaping @Sendable () -> Void) {
        self.requestedPaths = paths
        self.debounce = debounce
        self.onChange = onChange
        queue.setSpecific(key: queueKey, value: ())
    }

    @discardableResult
    public func start() -> Bool {
        syncOnQueue {
            tearDownStream()
            tearDownMissingWatches()
            return startOnQueue()
        }
    }

    public func stop() {
        syncOnQueue {
            pendingChange?.cancel()
            pendingChange = nil
            tearDownStream()
            tearDownMissingWatches()
        }
    }

    private func syncOnQueue<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil { return body() }
        return queue.sync(execute: body)
    }

    private func startOnQueue() -> Bool {
        let existing = requestedPaths.filter { FileManager.default.fileExists(atPath: $0) }
        if !existing.isEmpty {
            guard createStream(paths: existing) else { return false }
            streamPaths = Set(existing)
        }
        var armedMissingWatch = false
        for path in requestedPaths where !existing.contains(path) {
            if armMissingWatch(path: path) { armedMissingWatch = true }
        }
        return stream != nil || armedMissingWatch
    }

    private func createStream(paths: [String]) -> Bool {
        let box = CallbackBox(watcher: self)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passRetained(box).toOpaque(),
            retain: nil,
            release: { info in
                guard let info else { return }
                Unmanaged<CallbackBox>.fromOpaque(info).release()
            },
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, numEvents, _, eventFlags, _ in
            guard let info else { return }
            let box = Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue()
            guard let watcher = box.watcher else { return }
            var needsRestart = false
            for i in 0..<numEvents {
                let flags = eventFlags[i]
                if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0
                    || flags & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0 {
                    needsRestart = true
                    break
                }
            }
            watcher.handleEvents(needsRestart: needsRestart)
        }
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot
        )
        guard let created = FSEventStreamCreate(
            kCFAllocatorDefault, callback, &context, paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, flags
        ) else {
            if let info = context.info { Unmanaged<CallbackBox>.fromOpaque(info).release() }
            return false
        }
        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return false
        }
        stream = created
        return true
    }

    private func armMissingWatch(path: String) -> Bool {
        guard let ancestor = nearestExistingAncestor(of: path) else { return false }
        let fd = open(ancestor, O_EVTONLY)
        guard fd >= 0 else { return false }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete, .attrib, .extend], queue: queue
        )
        source.setEventHandler { [weak self] in self?.missingPathStateChanged() }
        source.setCancelHandler { close(fd) }
        missingWatches[path] = source
        source.resume()
        return true
    }

    private func nearestExistingAncestor(of path: String) -> String? {
        var url = URL(fileURLWithPath: path).deletingLastPathComponent()
        while url.path != "/" && !FileManager.default.fileExists(atPath: url.path) {
            url = url.deletingLastPathComponent()
        }
        return FileManager.default.fileExists(atPath: url.path) ? url.path : nil
    }

    private func handleEvents(needsRestart: Bool) {
        if needsRestart {
            queue.async { [weak self] in
                guard let self else { return }
                self.restartOnQueue()
                self.scheduleChangeNotification()
            }
        } else {
            scheduleChangeNotification()
        }
    }

    private func missingPathStateChanged() {
        let existing = Set(requestedPaths.filter { FileManager.default.fileExists(atPath: $0) })
        if existing != streamPaths {
            restartOnQueue()
            scheduleChangeNotification()
        } else {
            tearDownMissingWatches()
            for path in requestedPaths where !existing.contains(path) {
                _ = armMissingWatch(path: path)
            }
        }
    }

    private func restartOnQueue() {
        tearDownStream()
        tearDownMissingWatches()
        _ = startOnQueue()
    }

    private func scheduleChangeNotification() {
        pendingChange?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingChange = nil
            self.onChange()
        }
        pendingChange = work
        queue.asyncAfter(deadline: .now() + debounce, execute: work)
    }

    private func tearDownStream() {
        guard let stream else { return }
        self.stream = nil
        streamPaths = []
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    private func tearDownMissingWatches() {
        for source in missingWatches.values { source.cancel() }
        missingWatches.removeAll()
    }

    deinit { stop() }
}
