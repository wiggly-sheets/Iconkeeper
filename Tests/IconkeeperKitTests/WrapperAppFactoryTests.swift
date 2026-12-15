import Foundation
import Testing
@testable import IconkeeperKit

@Suite("WrapperAppFactory")
struct WrapperAppFactoryTests {
    @MainActor
    @Test func createsSafariWrapperBundle() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "wrapper-test-\(UUID().uuidString)")
        let app = AppRecord(name: "Safari.app", bundleIdentifier: "com.apple.Safari", path: "/Applications/Safari.app")
        let wrapper = try WrapperAppFactory.createWrapper(for: app, in: dir, iconSourceURL: nil)

        #expect(wrapper.lastPathComponent == "Safari Wrapper.app")
        let scriptURL = wrapper.appending(path: "Contents/MacOS/SafariWrapper")
        let script = try String(contentsOf: scriptURL, encoding: .utf8)
        #expect(script.contains("Cryptexes/App/System/Applications/Safari.app"))
        let attrs = try FileManager.default.attributesOfItem(atPath: scriptURL.path)
        let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect(mode & 0o111 != 0)

        let plistURL = wrapper.appending(path: "Contents/Info.plist")
        let plistData = try Data(contentsOf: plistURL)
        let plist = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
        #expect(plist?["CFBundleIdentifier"] as? String == "com.zeb.iconkeeper.wrapper.com.apple.safari")
        #expect(FileManager.default.fileExists(atPath: wrapper.appending(path: "Contents/Resources/AppIcon.png").path))
    }

    @MainActor
    @Test func icnsSourceCopiedVerbatim() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "wrapper-test-\(UUID().uuidString)")
        let icns = FileManager.default.temporaryDirectory.appending(path: "src-\(UUID().uuidString).icns")
        let bytes = Data([0x69, 0x63, 0x6e, 0x73, 0x01, 0x02])
        try bytes.write(to: icns)
        defer { try? FileManager.default.removeItem(at: icns) }
        let app = AppRecord(name: "Finder.app", bundleIdentifier: "com.apple.finder", path: "/System/Library/CoreServices/Finder.app")
        let wrapper = try WrapperAppFactory.createWrapper(for: app, in: dir, iconSourceURL: icns)
        let copied = try Data(contentsOf: wrapper.appending(path: "Contents/Resources/AppIcon.icns"))
        #expect(copied == bytes)
    }
}
