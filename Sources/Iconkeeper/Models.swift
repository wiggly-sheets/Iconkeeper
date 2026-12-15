import Foundation
import IconkeeperKit

@Observable
final class AppModel {
    let scanner = ApplicationsScanner()
    let store = IconStore()
    let apiKeyStore = APIKeyStore()
    /// Bundled privileged tool for root-owned bundles; nil when running unbundled (tests/dev).
    let privilegedToolPath = Bundle.main.path(forResource: "IconkeeperTool", ofType: nil)
    var selectionPath: String?
    var searchText = ""
    var errorMessage: String?
    /// Increment to ask ContentView to open picker / browse sheet (menu commands, context menus).
    var chooseRequest = 0
    var browseRequest = 0

    var filteredApps: [AppRecord] {
        let q = searchText.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return scanner.apps }
        return scanner.apps.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    var selectedApp: AppRecord? {
        guard let selectionPath else { return nil }
        return scanner.apps.first { $0.path == selectionPath }
    }

    func startIfNeeded() {
        scanner.start()
    }

    func requestChoose() { chooseRequest += 1 }
    func requestBrowse() { browseRequest += 1 }

    func applyIcon(at url: URL, to app: AppRecord) {
        if IconApplier.isSealedSystemApp(app.path) {
            errorMessage = "\(app.name) lives on the sealed, read-only system volume. macOS blocks icon changes there, even with SIP disabled and administrator rights."
            return
        }
        do {
            try store.storeIcon(at: url, for: app.bundleIdentifier)
            guard IconApplier.apply(imageURL: url, toAppPath: app.path, privilegedToolPath: privilegedToolPath) else {
                throw CocoaError(.fileWriteUnknown)
            }
            scanner.restart()
        } catch {
            errorMessage = "Make sure that you're the 'owner' of, and have 'write' permission for, \(app.name). (\(error.localizedDescription))"
        }
    }

    func restoreOriginalIcon(app: AppRecord) {
        if IconApplier.isSealedSystemApp(app.path) {
            errorMessage = "\(app.name) lives on the sealed, read-only system volume. macOS blocks icon changes there, even with SIP disabled and administrator rights."
            return
        }
        do {
            try store.clearIcon(for: app.bundleIdentifier)
            _ = IconApplier.clear(appPath: app.path, privilegedToolPath: privilegedToolPath)
            scanner.restart()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}