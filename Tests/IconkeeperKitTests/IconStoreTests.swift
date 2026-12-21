import Foundation
import Testing
@testable import IconkeeperKit

@Suite struct IconStoreTests {
    @Test func storeHasClearRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "IconkeeperTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = IconStore(root: root)
        let source = root.appending(path: "source.png")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: source)

        #expect(!store.hasCustomIcon(for: "com.example.app"))
        try store.storeIcon(at: source, for: "com.example.app", displayName: "Nicotine+.app")
        #expect(store.hasCustomIcon(for: "com.example.app"))
        #expect(store.storedURL(for: "com.example.app").lastPathComponent == "Nicotine+.png")
        #expect(store.storedBundleIdentifiers() == ["com.example.app"])

        try store.clearIcon(for: "com.example.app")
        #expect(!store.hasCustomIcon(for: "com.example.app"))
        #expect(store.storedBundleIdentifiers().isEmpty)
    }

    @Test func renamesLegacyIconsToDisplayName() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "IconkeeperTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = IconStore(root: root)
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        let legacy = store.directory.appending(path: "com.example.app")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: legacy)
        #expect(store.storedIconModificationDates()["com.example.app"] != nil)

        let record = AppRecord(name: "Nicotine+.app", bundleIdentifier: "com.example.app", path: "/Applications/Nicotine+.app")
        #expect(store.renameStoredIcons(for: [record]))
        #expect(store.storedURL(for: "com.example.app").lastPathComponent == "Nicotine+.png")
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        #expect(store.hasCustomIcon(for: "com.example.app"))
        #expect(store.storedIconModificationDates()["com.example.app"] != nil)
        #expect(!store.renameStoredIcons(for: [record]))
    }

    @Test func dataRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "IconkeeperTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = IconStore(root: root)
        let bytes = Data([9, 8, 7, 6])

        try store.storeIcon(data: bytes, for: "com.example.data")
        #expect(store.data(for: "com.example.data") == bytes)
        try store.storeIcon(data: Data([1]), for: "com.example.data")
        #expect(store.data(for: "com.example.data") == Data([1]))
        #expect(store.data(for: "com.example.missing") == nil)
    }
}