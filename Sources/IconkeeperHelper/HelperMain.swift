import AppKit
import IconkeeperKit

@main
struct HelperMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = HelperDelegate()
        app.delegate = delegate
        app.run()
    }
}

final class HelperDelegate: NSObject, NSApplicationDelegate {
    private let scanner = ApplicationsScanner()
    private let store = IconStore()
    private var watcher: AppDirectoryWatcher?
    private var extraFoldersObserver: NSObjectProtocol?

    private func startWatcher() {
        watcher?.stop()
        let homeApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        let paths = ["/Applications", homeApps, "/Volumes"] + scanner.extraDirectories
        let watcher = AppDirectoryWatcher(paths: paths) { [weak self] in
            Task { @MainActor [weak self] in
                self?.scanner.requestRefresh()
            }
        }
        watcher.start()
        self.watcher = watcher
    }

    private func reloadExtraFolders() {
        let sharedDefaults = UserDefaults(suiteName: "com.zeb.iconkeeper")
        let folders = sharedDefaults?.stringArray(forKey: ApplicationsScanner.extraFoldersDefaultsKey) ?? []
        scanner.extraDirectories = folders
        startWatcher()
        scanner.requestRefresh()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Sealed system apps (Safari, Finder) are excluded here: reapplying them
        // needs the IconServices cache override in the main app. Root-owned apps
        // on the Data volume work via the installed sudo helper when present.
        let sharedDefaults = UserDefaults(suiteName: "com.zeb.iconkeeper")
        scanner.extraDirectories = sharedDefaults?.stringArray(forKey: ApplicationsScanner.extraFoldersDefaultsKey) ?? []
        scanner.onUpdate = { [store] apps in
            _ = IconApplier.reapplyStoredIcons(store: store, apps: apps)
        }
        scanner.start()
        // Spotlight can miss an in-place bundle replacement; watch the folders too.
        startWatcher()
        extraFoldersObserver = DistributedNotificationCenter.default().addObserver(
            forName: ApplicationsScanner.extraFoldersChangedNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reloadExtraFolders() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let extraFoldersObserver {
            DistributedNotificationCenter.default().removeObserver(extraFoldersObserver)
        }
        watcher?.stop()
        scanner.stop()
    }
}