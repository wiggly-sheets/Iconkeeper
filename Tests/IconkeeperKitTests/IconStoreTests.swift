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

    @Test func darkVariantRoundTripAndFallback() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "IconkeeperTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = IconStore(root: root)
        let light = Data([1, 1, 1])
        let dark = Data([2, 2, 2])

        try store.storeDarkIcon(data: dark, for: "com.example.dark", displayName: "App", fileExtension: "png")
        #expect(!store.hasCustomIcon(for: "com.example.dark"))
        #expect(store.hasDarkIcon(for: "com.example.dark"))
        #expect(!store.hasIcon(for: "com.example.dark", appearance: .light))
        #expect(store.hasIcon(for: "com.example.dark", appearance: .dark))
        #expect(store.storedURL(for: "com.example.dark", appearance: .dark).lastPathComponent == "App Dark.png")
        #expect(store.storedBundleIdentifiers() == ["com.example.dark"])
        #expect(store.darkData(for: "com.example.dark") == dark)

        try store.clearIcon(for: "com.example.dark")
        #expect(!store.hasDarkIcon(for: "com.example.dark"))
        #expect(store.storedBundleIdentifiers().isEmpty)

        try store.storeDarkIcon(data: dark, for: "com.example.dark", displayName: "App", fileExtension: "png")
        try store.storeIcon(data: light, for: "com.example.dark", displayName: "App", fileExtension: "png")
        #expect(store.hasCustomIcon(for: "com.example.dark"))
        #expect(store.hasIcon(for: "com.example.dark", appearance: .light))
        #expect(store.storedURL(for: "com.example.dark", appearance: .light).lastPathComponent == "App.png")
        #expect(store.darkData(for: "com.example.dark") == dark)

        let updatedLight = Data([3, 3, 3])
        try store.storeIcon(data: updatedLight, for: "com.example.dark", displayName: "App", fileExtension: "png")
        #expect(store.data(for: "com.example.dark") == updatedLight)
        #expect(store.darkData(for: "com.example.dark") == dark)
        #expect(store.storedBundleIdentifiers() == ["com.example.dark"])

        try store.clearDarkIcon(for: "com.example.dark")
        #expect(!store.hasDarkIcon(for: "com.example.dark"))
        #expect(store.storedURL(for: "com.example.dark", appearance: .dark) == store.storedURL(for: "com.example.dark"))
        #expect(store.data(for: "com.example.dark") == updatedLight)
        #expect(store.hasIcon(for: "com.example.dark", appearance: .light))

        try store.storeDarkIcon(data: dark, for: "com.example.dark", displayName: "App", fileExtension: "png")
        try store.clearIcon(for: "com.example.dark")
        #expect(!store.hasCustomIcon(for: "com.example.dark"))
        #expect(!store.hasDarkIcon(for: "com.example.dark"))
        #expect(store.storedBundleIdentifiers().isEmpty)
    }

    @Test func renameMovesDarkVariant() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "IconkeeperTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = IconStore(root: root)
        try store.storeIcon(data: Data([1]), for: "com.example.rename", displayName: "Old", fileExtension: "png")
        try store.storeDarkIcon(data: Data([2]), for: "com.example.rename", displayName: "Old", fileExtension: "png")

        let record = AppRecord(name: "New.app", bundleIdentifier: "com.example.rename", path: "/Applications/New.app")
        #expect(store.renameStoredIcons(for: [record]))
        #expect(store.storedURL(for: "com.example.rename").lastPathComponent == "New.png")
        #expect(store.storedURL(for: "com.example.rename", appearance: .dark).lastPathComponent == "New Dark.png")
        #expect(store.data(for: "com.example.rename") == Data([1]))
        #expect(store.darkData(for: "com.example.rename") == Data([2]))
        #expect(!store.renameStoredIcons(for: [record]))
    }

    @Test func clearLightPreservesDarkVariant() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "IconkeeperTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = IconStore(root: root)
        try store.storeIcon(data: Data([1]), for: "com.example.preserve", displayName: "App", fileExtension: "png")
        try store.storeDarkIcon(data: Data([2]), for: "com.example.preserve", displayName: "App", fileExtension: "png")

        try store.clearLightIcon(for: "com.example.preserve")
        #expect(!store.hasCustomIcon(for: "com.example.preserve"))
        #expect(store.hasDarkIcon(for: "com.example.preserve"))
        #expect(store.darkData(for: "com.example.preserve") == Data([2]))
        #expect(store.storedBundleIdentifiers() == ["com.example.preserve"])
    }

    @Test func missingDarkFallsBackToLight() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "IconkeeperTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = IconStore(root: root)
        try store.storeIcon(data: Data([1]), for: "com.example.missingdark", displayName: "App", fileExtension: "png")
        try store.storeDarkIcon(data: Data([2]), for: "com.example.missingdark", displayName: "App", fileExtension: "png")
        let darkURL = store.storedURL(for: "com.example.missingdark", appearance: .dark)
        try FileManager.default.removeItem(at: darkURL)

        #expect(!store.hasDarkIcon(for: "com.example.missingdark"))
        #expect(store.hasIcon(for: "com.example.missingdark", appearance: .dark))
        #expect(store.storedURL(for: "com.example.missingdark", appearance: .dark) == store.storedURL(for: "com.example.missingdark"))
    }

    @Test func clearLightOnlyRemovesEntry() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "IconkeeperTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = IconStore(root: root)
        try store.storeIcon(data: Data([1]), for: "com.example.lightonly", displayName: "App", fileExtension: "png")
        try store.clearLightIcon(for: "com.example.lightonly")
        #expect(!store.hasCustomIcon(for: "com.example.lightonly"))
        #expect(store.storedBundleIdentifiers().isEmpty)
    }

    @Test func renameMovesDarkOnlyVariant() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "IconkeeperTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = IconStore(root: root)
        try store.storeDarkIcon(data: Data([2]), for: "com.example.darkonly", displayName: "Old", fileExtension: "png")

        let record = AppRecord(name: "New.app", bundleIdentifier: "com.example.darkonly", path: "/Applications/New.app")
        #expect(store.renameStoredIcons(for: [record]))
        #expect(!store.hasCustomIcon(for: "com.example.darkonly"))
        #expect(store.storedURL(for: "com.example.darkonly", appearance: .dark).lastPathComponent == "New Dark.png")
        #expect(store.darkData(for: "com.example.darkonly") == Data([2]))
        #expect(!store.renameStoredIcons(for: [record]))
    }
}