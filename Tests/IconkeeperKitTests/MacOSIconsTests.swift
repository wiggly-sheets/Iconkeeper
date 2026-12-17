import Foundation
import Testing
@testable import IconkeeperKit

struct MacOSIconsClientTests {
    @Test
    func decodesHitsFixture() throws {
        let json = """
        [{"appName":"Safari","lowResPngUrl":"https://example.com/s.png",\
        "icnsUrl":"https://example.com/s.icns","category":"Browsers",\
        "credit":"Jane Doe","creditUrl":"https://example.com/jane","downloads":42,"timeStamp":123}]
        """
        let hits = try JSONDecoder().decode([MacOSIconsHit].self, from: Data(json.utf8))
        #expect(hits.count == 1)
        #expect(hits[0].appName == "Safari")
        #expect(hits[0].icnsUrl.hasSuffix(".icns"))
        #expect(hits[0].credit == "Jane Doe")
        #expect(hits[0].id.hasSuffix(".icns"))
    }

    @Test
    func requestBodyHasQueryAndOptions() throws {
        let data = MacOSIconsClient.makeRequestBody(query: "safari")
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(object?["query"] as? String == "safari")
        let options = object?["searchOptions"] as? [String: Any]
        #expect(options?["hitsPerPage"] as? Int == 20)
        #expect((options?["sort"] as? [String]) == ["downloads:desc"])
    }
}

struct APIKeyStoreTests {
    @Test
    func saveLoadDeleteRoundTrip() throws {
        let store = APIKeyStore(service: "com.zeb.iconkeeper.tests.\(UUID().uuidString)", account: "test-key")
        #expect(store.load() == nil)
        try store.save("  secret123  ")
        #expect(store.load() == "secret123")
        try store.save("other")
        #expect(store.load() == "other")
        try store.delete()
        #expect(store.load() == nil)
    }
}

struct ApplicationsScannerScanTests {
    private func makeApp(in directory: URL, name: String, bundleId: String, agent: Bool) throws {
        let contents = directory.appendingPathComponent(name).appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var plist: [String: Any] = [
            "CFBundleIdentifier": bundleId,
            "CFBundleName": (name as NSString).deletingPathExtension,
        ]
        if agent { plist["LSUIElement"] = true }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
    }

    @Test
    @MainActor
    func scanFindsBundlesAndSkipsAgents() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("iconkeeper-scan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeApp(in: directory, name: "Finder.app", bundleId: "com.apple.finder", agent: false)
        try makeApp(in: directory, name: "Agent.app", bundleId: "com.example.agent", agent: true)

        let appsOnly = ApplicationsScanner.scan(directory: directory.path, includeAgents: false)
        #expect(appsOnly.map(\.bundleIdentifier) == ["com.apple.finder"])
        #expect(appsOnly.first?.name == "Finder.app")

        let withAgents = ApplicationsScanner.scan(directory: directory.path, includeAgents: true)
        #expect(withAgents.count == 2)
    }

    @Test
    @MainActor
    func refreshCallbackFiresWhenListUnchanged() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("iconkeeper-scan-refresh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let scanner = ApplicationsScanner()
        scanner.extraDirectories = [directory.path]
        var callbacks = 0
        scanner.onUpdate = { _ in callbacks += 1 }
        scanner.start()
        defer { scanner.stop() }
        let initial = callbacks
        #expect(initial >= 1)
        scanner.requestRefresh()
        try await Task.sleep(for: .milliseconds(800))
        #expect(callbacks > initial)
    }

    @Test
    @MainActor
    func extraFoldersNotificationCarriesFolders() async {
        let (stream, continuation) = AsyncStream<[String]>.makeStream()
        let token = DistributedNotificationCenter.default().addObserver(
            forName: ApplicationsScanner.extraFoldersChangedNotification, object: nil, queue: .main
        ) { notification in
            let folders = notification.userInfo?[ApplicationsScanner.extraFoldersUserInfoKey] as? [String] ?? []
            continuation.yield(folders)
        }
        defer {
            DistributedNotificationCenter.default().removeObserver(token)
            continuation.finish()
        }
        let folders = ["/tmp/IconkeeperFolderA", "/tmp/IconkeeperFolderB"]
        DistributedNotificationCenter.default().postNotificationName(
            ApplicationsScanner.extraFoldersChangedNotification, object: nil,
            userInfo: [ApplicationsScanner.extraFoldersUserInfoKey: folders], deliverImmediately: true
        )
        let received = await withTaskGroup(of: [String]?.self) { group in
            group.addTask {
                for await folders in stream { return folders }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        #expect(received == folders)
    }
}