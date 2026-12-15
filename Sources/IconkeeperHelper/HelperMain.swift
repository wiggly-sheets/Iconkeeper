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
        scanner.onUpdate = { [store] apps in
            _ = IconApplier.reapplyStoredIcons(store: store, apps: apps)
        }
        scanner.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        scanner.stop()
    }
}