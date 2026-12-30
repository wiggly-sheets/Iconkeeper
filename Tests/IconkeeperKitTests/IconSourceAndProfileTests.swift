import AppKit
import Foundation
import Testing
@testable import IconkeeperKit

@Suite("IconSource")
struct IconSourceTests {
    @Test func rasterExtensions() {
        for ext in ["icns", "png", "jpg", "jpeg", "tiff", "tif", "gif", "heic", "webp"] {
            #expect(IconSource.rasterExtensions.contains(ext))
        }
        #expect(!IconSource.rasterExtensions.contains("icon"))
        #expect(!IconSource.rasterExtensions.contains("txt"))
    }

    @Test func prepareRejectsUnsupported() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "iconkeeper-test-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: IconSourceError.self) { try IconSource.prepare(at: url) }
    }

    @Test @MainActor func preparePNGReturnsSource() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "iconkeeper-test-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let data = rep.representation(using: .png, properties: [:]) else {
            Issue.record("could not make png")
            return
        }
        try data.write(to: url)
        #expect(try IconSource.prepare(at: url) == url)
    }

    @Test @MainActor func renderIconPackage() throws {
        // Repo template icon at <repo>/Icon/AppIcon.icon (this file: Tests/IconkeeperKitTests/)
        let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let package = repoRoot.appending(path: "Icon/AppIcon.icon")
        guard FileManager.default.fileExists(atPath: package.path) else { return }
        let rendered = try IconSource.renderIconPackage(package)
        defer { try? FileManager.default.removeItem(at: rendered) }
        #expect(rendered.pathExtension == "png")
        #expect(NSImage(contentsOf: rendered) != nil)
    }
}

@Suite("IconProfileStore")
struct IconProfileStoreTests {
    private func tempStore() -> (root: URL, store: IconStore, profiles: IconProfileStore) {
        let root = FileManager.default.temporaryDirectory.appending(path: "iconkeeper-profile-\(UUID().uuidString)")
        return (root, IconStore(root: root), IconProfileStore(root: root))
    }

    @Test func saveListApplyDataDeleteRoundTrip() throws {
        let (root, store, profiles) = tempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try store.storeIcon(data: Data([0x69, 0x63, 0x6e, 0x73]), for: "com.example.one")
        try store.storeIcon(data: Data([1, 2, 3]), for: "com.example.two")
        try profiles.saveProfile(name: "Ocean", from: store)
        #expect(try profiles.listProfiles() == ["Ocean"])
        let entries = profiles.profileIcons(name: "Ocean")
        #expect(entries.map(\.bundleIdentifier) == ["com.example.one", "com.example.two"])
        #expect(entries.first.flatMap { try? Data(contentsOf: $0.url) } == Data([0x69, 0x63, 0x6e, 0x73]))
        try profiles.deleteProfile(name: "Ocean")
        #expect(try profiles.listProfiles().isEmpty)
    }

    @Test func exportImportProfileRoundTrip() throws {
        let (root, store, profiles) = tempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let pngBytes = Data(repeating: 0x41, count: 4096) + Data([0, 1, 2, 255])
        let icnsBytes = Data("icns".utf8) + Data(repeating: 7, count: 1024)
        try store.storeIcon(data: pngBytes, for: "com.example.one", displayName: "One", fileExtension: "png")
        try store.storeIcon(data: icnsBytes, for: "com.example.two", displayName: "Two", fileExtension: "icns")
        let darkBytes = Data([0x89, 0x50, 0x4E, 0x47]) + Data(repeating: 9, count: 256)
        try store.storeDarkIcon(data: darkBytes, for: "com.example.one", displayName: "One", fileExtension: "png")
        let darkOnlyBytes = Data([0x89, 0x50, 0x4E, 0x47]) + Data(repeating: 3, count: 64)
        try store.storeDarkIcon(data: darkOnlyBytes, for: "com.example.three", displayName: "Three", fileExtension: "png")
        #expect(!store.hasCustomIcon(for: "com.example.three"))
        try profiles.saveProfile(name: "Ocean", from: store)
        #expect(profiles.profileDarkIcons(name: "Ocean").map(\.bundleIdentifier) == ["com.example.one", "com.example.three"])
        #expect(profiles.profileIcons(name: "Ocean").map(\.bundleIdentifier) == ["com.example.one", "com.example.two"])

        let archive = root.appending(path: "Ocean.zip")
        try ProfileArchive.exportProfile(name: "Ocean", from: profiles, to: archive)
        #expect(FileManager.default.fileExists(atPath: archive.path))
        #expect(try ProfileArchive.profileName(in: archive) == "Ocean")

        let otherRoot = FileManager.default.temporaryDirectory.appending(path: "iconkeeper-profile-import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: otherRoot) }
        let otherProfiles = IconProfileStore(root: otherRoot)
        #expect(try ProfileArchive.importProfile(from: archive, into: otherProfiles) == "Ocean")
        #expect(try otherProfiles.listProfiles() == ["Ocean"])
        let entries = otherProfiles.profileIcons(name: "Ocean")
        #expect(entries.map(\.bundleIdentifier) == ["com.example.one", "com.example.two"])
        #expect(try Data(contentsOf: entries[0].url) == pngBytes)
        #expect(try Data(contentsOf: entries[1].url) == icnsBytes)
        let darkEntries = otherProfiles.profileDarkIcons(name: "Ocean")
        #expect(darkEntries.map(\.bundleIdentifier) == ["com.example.one", "com.example.three"])
        #expect(try Data(contentsOf: darkEntries[0].url) == darkBytes)
        #expect(try Data(contentsOf: darkEntries[1].url) == darkOnlyBytes)

        #expect(throws: ProfileArchiveError.self) {
            try ProfileArchive.importProfile(from: archive, into: otherProfiles)
        }
        #expect(try ProfileArchive.importProfile(from: archive, into: otherProfiles, replacingExisting: true) == "Ocean")
    }

    private func makeArchive(root: URL, manifest: String, files: [String: Data], symlinkDark: URL? = nil) throws -> URL {
        let fm = FileManager.default
        let staging = root.appending(path: "staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        try Data(manifest.utf8).write(to: staging.appending(path: ".iconkeeper-profile.json"))
        for (name, data) in files {
            let url = staging.appending(path: name)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        if let symlinkDark {
            try fm.createSymbolicLink(at: staging.appending(path: ".dark"), withDestinationURL: symlinkDark)
        }
        let zip = root.appending(path: "archive-\(UUID().uuidString).zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--norsrc", staging.path, zip.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ProfileArchiveError.archiveToolFailed("ditto") }
        return zip
    }

    @Test func importsVersionOneAndRejectsUnsupportedOrSymlinkedDark() throws {
        let (root, _, profiles) = tempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let v1 = try makeArchive(
            root: root,
            manifest: #"{"format":"iconkeeper-profile","version":1,"name":"Legacy","icons":["com.example.a"]}"#,
            files: ["com.example.a": Data([1, 2, 3])]
        )
        #expect(try ProfileArchive.importProfile(from: v1, into: profiles) == "Legacy")
        let imported = profiles.profileIcons(name: "Legacy")
        #expect(imported.map(\.bundleIdentifier) == ["com.example.a"])
        #expect(try Data(contentsOf: imported[0].url) == Data([1, 2, 3]))

        let unsupported = try makeArchive(
            root: root,
            manifest: #"{"format":"iconkeeper-profile","version":99,"name":"Bad","icons":["com.example.a"]}"#,
            files: ["com.example.a": Data([1])]
        )
        #expect(throws: ProfileArchiveError.self) {
            try ProfileArchive.importProfile(from: unsupported, into: profiles)
        }

        let outside = root.appending(path: "outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data([9]).write(to: outside.appending(path: "com.example.a"))
        let symlinked = try makeArchive(
            root: root,
            manifest: #"{"format":"iconkeeper-profile","version":3,"name":"Symlink","icons":[],"darkIcons":["com.example.a"]}"#,
            files: [:],
            symlinkDark: outside
        )
        #expect(throws: ProfileArchiveError.self) {
            try ProfileArchive.importProfile(from: symlinked, into: profiles)
        }
    }

    @Test func sanitizedNames() {
        #expect(IconProfileStore.sanitizedName("Ocean Dark") == "Ocean Dark")
        #expect(IconProfileStore.sanitizedName("  Ocean  ") == "Ocean")
        #expect(IconProfileStore.sanitizedName("") == nil)
        #expect(IconProfileStore.sanitizedName("   ") == nil)
        #expect(IconProfileStore.sanitizedName("a/b") == nil)
        #expect(IconProfileStore.sanitizedName("..") == nil)
        #expect(IconProfileStore.sanitizedName("a\\b") == nil)
    }
}
