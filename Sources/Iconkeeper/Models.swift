import AppKit
import Foundation
import IconkeeperKit
import ServiceManagement

@Observable
final class AppModel {
    let scanner = ApplicationsScanner()
    let store = IconStore()
    let apiKeyStore = APIKeyStore()
    /// Bundled privileged tool for root-owned bundles; nil when running unbundled (tests/dev).
    let privilegedToolPath = Bundle.main.path(forResource: "IconkeeperTool", ofType: nil)
    var selectionPath: String? { didSet { refreshMenuState() } }
    var searchText = ""
    var errorMessage: String?
    /// Increment to ask ContentView to open picker / browse sheet (menu commands, context menus).
    var chooseRequest = 0
    var browseRequest = 0
    private(set) var helperStatus: SMAppService.Status = .notFound
    var showHelperPrompt = false
    private(set) var privilegedReady = false

    init() {
        refreshHelperStatus()
        refreshPrivileged()
        if helperStatus != .enabled, !UserDefaults.standard.bool(forKey: "helperPromptSeen") {
            showHelperPrompt = true
        }
    }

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

    func refreshPrivileged() {
        guard let tool = privilegedToolPath,
              let helper = Bundle.main.path(forResource: "iconkeeper-helper", ofType: "sh") else {
            privilegedReady = false
            return
        }
        privilegedReady = PrivilegedHelperInstaller.isVerified(bundledTool: URL(fileURLWithPath: tool), bundledHelper: URL(fileURLWithPath: helper))
    }

    func installPrivilegedHelper() {
        guard let tool = privilegedToolPath,
              let helper = Bundle.main.path(forResource: "iconkeeper-helper", ofType: "sh") else {
            errorMessage = "Bundled privileged helper files missing."
            return
        }
        if PrivilegedHelperInstaller.install(bundledTool: tool, bundledHelper: helper) {
            refreshPrivileged()
        } else {
            errorMessage = "Privileged helper install failed or verification mismatch."
        }
    }

    func refreshHelperStatus() {
        helperStatus = SMAppService.loginItem(identifier: "com.zeb.iconkeeper.helper").status
        MenuState.shared.updateHelper(enabled: helperStatus == .enabled, requiresApproval: helperStatus == .requiresApproval)
    }

    func dismissHelperPrompt(install: Bool) {
        UserDefaults.standard.set(true, forKey: "helperPromptSeen")
        showHelperPrompt = false
        if install { installHelper() }
    }

    func installHelper() {
        do {
            try SMAppService.loginItem(identifier: "com.zeb.iconkeeper.helper").register()
            refreshHelperStatus()
            if helperStatus == .requiresApproval {
                errorMessage = "Approve Iconkeeper Helper in System Settings > General > Login Items & Extensions, then it runs at login."
            }
        } catch {
            errorMessage = "Helper install failed: \(error.localizedDescription)"
        }
    }

    func removeHelper() {
        do {
            try SMAppService.loginItem(identifier: "com.zeb.iconkeeper.helper").unregister()
            refreshHelperStatus()
        } catch {
            errorMessage = "Helper removal failed: \(error.localizedDescription)"
        }
    }

    func applyIcon(at url: URL, to app: AppRecord) {
        if IconApplier.isSealedSystemApp(app.path) {
            errorMessage = "\(app.name) lives on the sealed, read-only system volume. macOS blocks icon changes there, even with SIP disabled and administrator rights."
            return
        }
        let previous = store.data(for: app.bundleIdentifier)
        guard let newData = try? Data(contentsOf: url) else {
            errorMessage = "Make sure that you're the 'owner' of, and have 'write' permission for, \(app.name)."
            return
        }
        if applyTransition(app: app, storedData: newData, sourceURL: url) {
            registerUndo(app: app, previous: previous, current: newData)
            scanner.restart()
        } else {
            _ = applyTransition(app: app, storedData: previous, sourceURL: nil)
            errorMessage = "Make sure that you're the 'owner' of, and have 'write' permission for, \(app.name)."
        }
        refreshMenuState()
    }

    func restoreOriginalIcon(app: AppRecord) {
        if IconApplier.isSealedSystemApp(app.path) {
            errorMessage = "\(app.name) lives on the sealed, read-only system volume. macOS blocks icon changes there, even with SIP disabled and administrator rights."
            return
        }
        let previous = store.data(for: app.bundleIdentifier)
        _ = applyTransition(app: app, storedData: nil, sourceURL: nil)
        registerUndo(app: app, previous: previous, current: nil)
        scanner.restart()
        refreshMenuState()
    }

    private func applyTransition(app: AppRecord, storedData: Data?, sourceURL: URL?) -> Bool {
        do {
            if let storedData {
                try store.storeIcon(data: storedData, for: app.bundleIdentifier)
            } else {
                try store.clearIcon(for: app.bundleIdentifier)
            }
        } catch {
            return false
        }
        if let sourceURL {
            return IconApplier.apply(imageURL: sourceURL, toAppPath: app.path, privilegedToolPath: privilegedToolPath)
        }
        if let storedData {
            let temp = FileManager.default.temporaryDirectory
                .appending(path: "iconkeeper-undo-\(UUID().uuidString)")
            guard (try? storedData.write(to: temp)) != nil else { return false }
            defer { try? FileManager.default.removeItem(at: temp) }
            return IconApplier.apply(imageURL: temp, toAppPath: app.path, privilegedToolPath: privilegedToolPath)
        }
        return IconApplier.clear(appPath: app.path, privilegedToolPath: privilegedToolPath)
    }

    private func registerUndo(app: AppRecord, previous: Data?, current: Data?) {
        guard let undoManager = NSApp.mainWindow?.undoManager else { return }
        undoManager.setActionName(current == nil ? "Restore Original Icon" : "Apply Custom Icon")
        undoManager.registerUndo(withTarget: self) { target in
            let model = target
            MainActor.assumeIsolated {
                _ = model.applyTransition(app: app, storedData: previous, sourceURL: nil)
                model.registerUndo(app: app, previous: current, current: previous)
                model.scanner.restart()
                model.refreshMenuState()
            }
        }
    }

    func refreshMenuState() {
        MenuState.shared.update(
            hasSelection: selectedApp != nil,
            hasCustomIcon: selectedApp.map { store.hasCustomIcon(for: $0.bundleIdentifier) } ?? false
        )
    }
}