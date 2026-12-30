import AppKit
import Foundation
import Testing
@testable import IconkeeperKit

@Suite("IconHistoryStore")
struct IconHistoryStoreTests {
    private func tempRoot() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "iconkeeper-history-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    @Test func recordsNewestFirstDedupesAndPrunes() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = IconHistoryStore(root: root, maxEntries: 3)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 1...5 {
            try store.record(data: Data([UInt8(index)]), for: "com.example.app", fileExtension: "png",
                             date: start.addingTimeInterval(Double(index)))
        }
        let entries = store.entries(for: "com.example.app")
        #expect(entries.count == 3)
        #expect(entries.compactMap { try? Data(contentsOf: $0.url) } == [Data([5]), Data([4]), Data([3])])

        try store.record(data: Data([3]), for: "com.example.app", fileExtension: "png",
                         date: start.addingTimeInterval(10))
        let afterDedupe = store.entries(for: "com.example.app")
        #expect(afterDedupe.count == 3)
        #expect(afterDedupe.compactMap { try? Data(contentsOf: $0.url) } == [Data([3]), Data([5]), Data([4])])

        try store.clear(for: "com.example.app")
        #expect(store.entries(for: "com.example.app").isEmpty)
    }

    @Test func darkOnlyHasEntriesAndClearRemovesBoth() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = IconHistoryStore(root: root)
        try store.record(data: Data([8]), for: "com.example.dark", fileExtension: "png", appearance: .dark)
        #expect(store.hasEntries())
        #expect(store.entries(for: "com.example.dark").isEmpty)
        #expect(store.entries(for: "com.example.dark", appearance: .dark).count == 1)
        try store.record(data: Data([7]), for: "com.example.dark", fileExtension: "png")
        try store.clear(for: "com.example.dark")
        #expect(!store.hasEntries())
        #expect(store.entries(for: "com.example.dark").isEmpty)
        #expect(store.entries(for: "com.example.dark", appearance: .dark).isEmpty)
    }

    @Test func detectsExtensionAndClearsAll() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = IconHistoryStore(root: root)
        let icnsBytes = Data("icns".utf8) + Data([1, 2, 3])
        try store.record(data: icnsBytes, for: "com.example.one")
        #expect(store.entries(for: "com.example.one").first?.url.pathExtension == "icns")
        #expect(store.hasEntries())
        try store.record(data: Data([9]), for: "com.example.one", fileExtension: "png", appearance: .dark)
        #expect(store.entries(for: "com.example.one", appearance: .dark).count == 1)
        #expect(store.entries(for: "com.example.one").count == 1)
        try store.clearAll()
        #expect(!store.hasEntries())
        #expect(throws: (any Error).self) {
            try store.record(data: Data([1]), for: "../bad")
        }
    }
}

@Suite("IconExporter")
struct IconExporterTests {
    @Test @MainActor func exportsAllFormats() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "iconkeeper-export-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let png = rep.representation(using: .png, properties: [:]) else {
            Issue.record("could not create sample image")
            return
        }
        let source = root.appending(path: "source.png")
        try png.write(to: source)
        guard let image = NSImage(contentsOf: source) else {
            Issue.record("could not load sample image")
            return
        }

        for format in IconExportFormat.allCases {
            let out = root.appending(path: "export.\(format.fileExtension)")
            try IconExporter.export(image: image, as: format, to: out)
            let data = try Data(contentsOf: out)
            #expect(!data.isEmpty)
            #expect(NSImage(data: data) != nil)
            if format == .icns {
                #expect(data.prefix(4) == Data("icns".utf8))
                let header = [UInt8](data.prefix(8))
                let length = (UInt32(header[4]) << 24) | (UInt32(header[5]) << 16)
                    | (UInt32(header[6]) << 8) | UInt32(header[7])
                #expect(Int(length) == data.count)
            }
            if format == .png {
                #expect(NSImage(data: data)?.representations.first?.pixelsWide == 64)
            }
        }
    }
}
