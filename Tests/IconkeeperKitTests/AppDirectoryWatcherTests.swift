import Foundation
import Testing
@testable import IconkeeperKit

@Suite("AppDirectoryWatcher")
struct AppDirectoryWatcherTests {
    private func makeDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("iconkeeper-watcher-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func waitForEvent(_ events: AsyncStream<Void>, timeout: Duration = .seconds(3)) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in events { return true }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    @Test func detectsFileCreation() async throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (events, continuation) = AsyncStream<Void>.makeStream()
        let watcher = AppDirectoryWatcher(paths: [dir.path]) { continuation.yield() }
        #expect(watcher.start())
        defer {
            watcher.stop()
            continuation.finish()
        }
        try Data("probe".utf8).write(to: dir.appendingPathComponent("probe"))
        #expect(await waitForEvent(events))
    }

    @Test func stopThenRestartWorks() async throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (events, continuation) = AsyncStream<Void>.makeStream()
        let watcher = AppDirectoryWatcher(paths: [dir.path]) { continuation.yield() }
        #expect(watcher.start())
        watcher.stop()
        #expect(watcher.start())
        defer {
            watcher.stop()
            continuation.finish()
        }
        try Data("probe".utf8).write(to: dir.appendingPathComponent("probe"))
        #expect(await waitForEvent(events))
    }

    @Test func stopReceivesNoEvents() async throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (events, continuation) = AsyncStream<Void>.makeStream()
        let watcher = AppDirectoryWatcher(paths: [dir.path]) { continuation.yield() }
        #expect(watcher.start())
        watcher.stop()
        try Data("probe".utf8).write(to: dir.appendingPathComponent("probe"))
        let detected = await waitForEvent(events, timeout: .milliseconds(1200))
        continuation.finish()
        #expect(!detected)
    }

    @Test func startFailsWithoutPaths() {
        let watcher = AppDirectoryWatcher(paths: []) {}
        #expect(!watcher.start())
        watcher.stop()
    }

    @Test func detectsCreationOfMissingRoot() async throws {
        let parent = try makeDir()
        defer { try? FileManager.default.removeItem(at: parent) }
        let missing = parent.appendingPathComponent("NewApps", isDirectory: true)
        let (events, continuation) = AsyncStream<Void>.makeStream()
        let watcher = AppDirectoryWatcher(paths: [missing.path]) { continuation.yield() }
        #expect(watcher.start())
        defer {
            watcher.stop()
            continuation.finish()
        }
        try FileManager.default.createDirectory(at: missing, withIntermediateDirectories: true)
        #expect(await waitForEvent(events))
    }

    @Test func rapidChangesAreDebounced() async throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let counter = LockedCounter()
        let watcher = AppDirectoryWatcher(paths: [dir.path], debounce: .milliseconds(300)) {
            counter.increment()
        }
        #expect(watcher.start())
        defer { watcher.stop() }
        for i in 0..<20 {
            try Data("probe".utf8).write(to: dir.appendingPathComponent("probe\(i)"))
        }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(counter.value >= 1)
        #expect(counter.value <= 2)
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
