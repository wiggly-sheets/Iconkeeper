import Testing
import AppKit
@testable import IconkeeperKit

@Suite("IconApplier")
struct IconApplierTests {
    private func makePNG(in directory: URL, name: String = "icon.png", red: UInt8 = 220, green: UInt8 = 40, blue: UInt8 = 40) throws -> URL {
        let size = 512
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let bytesPerRow = rep.bytesPerRow
        let data = rep.bitmapData!
        for y in 0..<size {
            for x in 0..<size {
                let offset = y * bytesPerRow + x * 4
                data[offset] = red
                data[offset + 1] = green
                data[offset + 2] = blue
                data[offset + 3] = 255
            }
        }
        let png = rep.representation(using: .png, properties: [:])!
        let url = directory.appendingPathComponent(name)
        try png.write(to: url)
        return url
    }

    private func makeDummyApp(in directory: URL) throws -> URL {
        let app = directory.appendingPathComponent("Dummy.app")
        let macOS = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try Data().write(to: macOS.appendingPathComponent("dummy"))
        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.zeb.dummytest",
            "CFBundleExecutable": "dummy",
            "CFBundleName": "Dummy",
            "CFBundlePackageType": "APPL",
        ]
        (plist as NSDictionary).write(to: app.appendingPathComponent("Contents/Info.plist"), atomically: true)
        return app
    }

    @Test @MainActor func applyAndClear() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("iconkeeper-applier-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let png = try makePNG(in: root)
        let app = try makeDummyApp(in: root)

        #expect(IconApplier.apply(imageURL: png, toAppPath: app.path))
        #expect(IconApplier.currentIconMatches(storedURL: png, appPath: app.path))
        #expect(IconApplier.clear(appPath: app.path))
        #expect(!IconApplier.currentIconMatches(storedURL: png, appPath: app.path))
    }

    @Test @MainActor func reapplyStoredIcons() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("iconkeeper-reapply-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let png = try makePNG(in: root)
        let app = try makeDummyApp(in: root)
        let storeRoot = root.appendingPathComponent("store", isDirectory: true)
        let store = IconStore(root: storeRoot)
        try store.storeIcon(at: png, for: "com.zeb.dummytest")

        let record = AppRecord(name: "Dummy", bundleIdentifier: "com.zeb.dummytest", path: app.path)
        #expect(IconApplier.reapplyStoredIcons(store: store, apps: [record]) == 1)
        #expect(IconApplier.currentIconMatches(storedURL: png, appPath: app.path))
        #expect(IconApplier.reapplyStoredIcons(store: store, apps: [record]) == 0)

        // A replaced bundle loses its Icon file even if the icon cache still matches.
        try FileManager.default.removeItem(at: app.appendingPathComponent("Icon\r"))
        #expect(IconApplier.reapplyStoredIcons(store: store, apps: [record]) == 1)
        #expect(FileManager.default.fileExists(atPath: app.appendingPathComponent("Icon\r").path))
    }

    @Test @MainActor func reapplyStateSkipsUnchangedBundleLoop() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("iconkeeper-reapply-state-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let png = try makePNG(in: root)
        let app = try makeDummyApp(in: root)
        let store = IconStore(root: root.appendingPathComponent("store", isDirectory: true))
        try store.storeIcon(at: png, for: "com.zeb.dummytest")
        let record = AppRecord(name: "Dummy", bundleIdentifier: "com.zeb.dummytest", path: app.path)

        var state = IconApplier.ReapplyState()
        #expect(IconApplier.reapplyStoredIcons(store: store, apps: [record], state: &state) == 1)
        let alt = try makePNG(in: root, name: "alt.png", red: 40, green: 40, blue: 220)
        try store.storeIcon(at: alt, for: "com.zeb.dummytest")
        #expect(IconApplier.reapplyStoredIcons(store: store, apps: [record], state: &state) == 0)
    }

    @Test @MainActor func sealedSystemAppDetection() {
        #expect(IconApplier.isSealedSystemApp("/System/Library/CoreServices/Finder.app"))
        #expect(IconApplier.isSealedSystemApp("/Applications/Safari.app"))
        #expect(!IconApplier.isSealedSystemApp("/Applications/TextEdit.app"))
    }
}
