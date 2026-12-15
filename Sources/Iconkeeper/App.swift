import AppKit
import Combine
import ServiceManagement
import SwiftUI
import IconkeeperKit

/// Mirrors selection state for menu commands (commands do not observe @Observable models).
@MainActor
final class MenuState: ObservableObject {
    static let shared = MenuState()
    @Published private(set) var hasSelection = false
    @Published private(set) var hasCustomIcon = false

    func update(hasSelection: Bool, hasCustomIcon: Bool) {
        self.hasSelection = hasSelection
        self.hasCustomIcon = hasCustomIcon
    }
}

@main
struct IconkeeperApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()
    @ObservedObject private var menu = MenuState.shared

    var body: some Scene {
        Window("Iconkeeper", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 920, minHeight: 500)
        }
        .defaultSize(width: 1140, height: 640)
        .windowStyle(.titleBar)
        .commands {
            CommandMenu("Icon") {
                Button("Select Custom Icon…") { model.requestChoose() }
                    .keyboardShortcut("o", modifiers: .command)
                    .disabled(!menu.hasSelection)
                Button("Browse macOSIcons…") { model.requestBrowse() }
                    .keyboardShortcut("b", modifiers: .command)
                    .disabled(!menu.hasSelection)
                Button("Restore Original Icon") {
                    if let app = model.selectedApp { model.restoreOriginalIcon(app: app) }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!menu.hasSelection || !menu.hasCustomIcon)
            }
        }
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