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

    func applyIcon(at url: URL, to app: AppRecord) {
        do {
            try store.storeIcon(at: url, for: app.bundleIdentifier)
            guard IconApplier.apply(imageURL: url, toAppPath: app.path, privilegedToolPath: privilegedToolPath) else {
                throw CocoaError(.fileWriteUnknown)
            }
            scanner.restart()
        } catch {
            if app.path.hasPrefix("/System/") || app.path.contains("/System/Applications/") {
                errorMessage = "System apps need an administrator password and SIP disabled to change their icon. (\(error.localizedDescription))"
            } else {
                errorMessage = "Make sure that you're the 'owner' of, and have 'write' permission for, \(app.name). (\(error.localizedDescription))"
            }
        }
    }

    func restoreOriginalIcon(app: AppRecord) {
        do {
            try store.clearIcon(for: app.bundleIdentifier)
            _ = IconApplier.clear(appPath: app.path, privilegedToolPath: privilegedToolPath)
            scanner.restart()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}