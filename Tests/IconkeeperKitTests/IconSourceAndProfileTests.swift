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
