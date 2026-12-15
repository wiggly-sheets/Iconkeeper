import Foundation
import Testing
@testable import IconkeeperKit

@Suite struct IconStoreTests {
    @Test func storeHasClearRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "IconkeeperTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = IconStore(root: root)
        let source = root.appending(path: "source.icns")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: source)

        #expect(!store.hasCustomIcon(for: "com.example.app"))
        try store.storeIcon(at: source, for: "com.example.app")
        #expect(store.hasCustomIcon(for: "com.example.app"))
        #expect(store.storedURL(for: "com.example.app").lastPathComponent == "com.example.app")
        #expect(store.storedBundleIdentifiers() == ["com.example.app"])

        try store.clearIcon(for: "com.example.app")
        #expect(!store.hasCustomIcon(for: "com.example.app"))
        #expect(store.storedBundleIdentifiers().isEmpty)
    }
}