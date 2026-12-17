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
    }

    func applicationWillTerminate(_ notification: Notification) {
        scanner.stop()
    }
}