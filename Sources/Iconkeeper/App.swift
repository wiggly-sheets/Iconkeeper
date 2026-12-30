import AppKit
import Combine
import SwiftUI
import IconkeeperKit

/// Mirrors selection state for menu commands (commands do not observe @Observable models).
@MainActor
final class MenuState: ObservableObject {
    static let shared = MenuState()
    @Published private(set) var hasSelection = false
    @Published private(set) var hasCustomIcon = false
    @Published private(set) var helperEnabled = false
    @Published private(set) var helperRequiresApproval = false

    func update(hasSelection: Bool, hasCustomIcon: Bool) {
        self.hasSelection = hasSelection
        self.hasCustomIcon = hasCustomIcon
    }

    func updateHelper(enabled: Bool, requiresApproval: Bool) {
        helperEnabled = enabled
        helperRequiresApproval = requiresApproval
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
            SidebarCommands()
            ToolbarCommands()
            CommandGroup(after: .appInfo) {
                if menu.helperEnabled {
                    Button("Remove Login Helper…") { model.removeHelper() }
                } else {
                    Button("Install Login Helper…") { model.installHelper() }
                    if menu.helperRequiresApproval {
                        Button("Open Login Items Settings…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            }
            CommandMenu("Icon") {
                Button("Select Custom Icon…") { model.requestChoose() }
                    .keyboardShortcut("o", modifiers: .command)
                    .disabled(!menu.hasSelection)
                Button("Browse macOSIcons…") { model.requestBrowse() }
                    .keyboardShortcut("b", modifiers: .command)
                    .disabled(!menu.hasSelection)
                Button("Restore Original Icon") {
                    if let app = model.selectedApp { model.requestRestoreOriginalIcon(app: app) }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!menu.hasSelection || !menu.hasCustomIcon)
                Menu("Export Icon As") {
                    ForEach(IconExportFormat.allCases) { format in
                        Button("\(format.displayName) (.\(format.fileExtension))…") {
                            model.exportRequest = format
                        }
                    }
                }
                .disabled(!menu.hasSelection)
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
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}