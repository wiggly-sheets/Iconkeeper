import Foundation
import Testing
@testable import IconkeeperKit

@Suite("AppDirectoryWatcher")
struct AppDirectoryWatcherTests {
    @Test func detectsFileCreation() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("iconkeeper-watcher-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let (events, continuation) = AsyncStream<Void>.makeStream()
        let watcher = AppDirectoryWatcher(paths: [dir.path]) { continuation.yield() }
        #expect(watcher.start())
        defer {
            watcher.stop()
            continuation.finish()
        }
        try Data("probe".utf8).write(to: dir.appendingPathComponent("probe"))

        let detected = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in events { return true }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(3))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        #expect(detected)
    }
}
