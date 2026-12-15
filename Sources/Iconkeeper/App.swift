import AppKit
import ServiceManagement
import SwiftUI
import IconkeeperKit

@main
struct IconkeeperApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Iconkeeper", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 920, minHeight: 500)
        }
        .defaultSize(width: 1140, height: 640)
        .windowStyle(.titleBar)
        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        do {
            try SMAppService.loginItem(identifier: "com.zeb.iconkeeper.helper").register()
        } catch {
            print("helper registration failed: \(error.localizedDescription)")
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}