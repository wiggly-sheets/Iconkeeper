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
    private var retryTask: Task<Void, Never>?
    private var appearanceTask: Task<Void, Never>?
    private var lastAppearanceSignature = ""
    private var lastIndexModDate: Date?
    private var isReapplyingSealed = false
    private var pendingSealedReapply = false
    private var pendingSealedForce = false
    private var reapplyState = IconApplier.ReapplyState()

    private func startWatcher() {
        watcher?.stop()
        watcher = nil
        let homeApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        let paths = ["/Applications", homeApps, "/Volumes"] + scanner.extraDirectories
        let watcher = AppDirectoryWatcher(paths: paths) { [weak self] in
            Task { @MainActor [weak self] in
                self?.scanner.requestRefresh()
            }
        }
        if watcher.start() {
            self.watcher = watcher
            retryTask?.cancel()
            retryTask = nil
        } else {
            watcher.stop()
            scheduleWatcherRetry()
        }
    }

    private func scheduleWatcherRetry() {
        guard retryTask == nil else { return }
        retryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { return }
                scanner.requestRefresh()
                startWatcher()
            }
        }
    }

    private func reloadExtraFolders(_ folders: [String]? = nil) {
        let sharedDefaults = UserDefaults(suiteName: "com.zeb.iconkeeper")
        let folders = folders ?? sharedDefaults?.stringArray(forKey: ApplicationsScanner.extraFoldersDefaultsKey) ?? []
        guard folders != scanner.extraDirectories else { return }
        scanner.extraDirectories = folders
        startWatcher()
        scanner.requestRefresh()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Sealed system apps (Safari, Finder) are excluded here: reapplying them
        // needs the IconServices cache override in the main app. Root-owned apps
        // on the Data volume work via the installed sudo helper when present.
        extraFoldersObserver = DistributedNotificationCenter.default().addObserver(
            forName: ApplicationsScanner.extraFoldersChangedNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let folders = notification.userInfo?[ApplicationsScanner.extraFoldersUserInfoKey] as? [String]
            Task { @MainActor in self?.reloadExtraFolders(folders) }
        }
        let sharedDefaults = UserDefaults(suiteName: "com.zeb.iconkeeper")
        scanner.extraDirectories = sharedDefaults?.stringArray(forKey: ApplicationsScanner.extraFoldersDefaultsKey) ?? []
        scanner.onUpdate = { [weak self, store] apps in
            guard let self else { return }
            _ = store.renameStoredIcons(for: apps)
            var state = self.reapplyState
            _ = IconApplier.reapplyStoredIcons(store: store, apps: apps, state: &state)
            self.reapplyState = state
            if self.sealedOverrideNeedsReapply() { self.reapplySealedOverrides() }
        }
        lastIndexModDate = IconServicesOverride.indexModificationDate()
        // Start watching before the initial scan so updates during startup are caught.
        startWatcher()
        scanner.start()
        startAppearanceMonitor()
    }

    private func startAppearanceMonitor() {
        lastAppearanceSignature = IconServicesOverride.appearanceSignature()
        appearanceTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                let signature = IconServicesOverride.appearanceSignature()
                if signature != self.lastAppearanceSignature {
                    self.lastAppearanceSignature = signature
                    var state = IconApplier.ReapplyState()
                    _ = IconApplier.reapplyStoredIcons(store: self.store, apps: self.scanner.apps, state: &state)
                    self.reapplyState = state
                    self.reapplySealedOverrides(force: true)
                } else {
                    let mod = IconServicesOverride.indexModificationDate()
                    if mod != self.lastIndexModDate {
                        self.lastIndexModDate = mod
                        if self.sealedOverrideNeedsReapply() { self.reapplySealedOverrides() }
                    }
                }
            }
        }
    }

    private func sealedOverrideNeedsReapply() -> Bool {
        guard PrivilegedHelperInstaller.isInstalled else { return false }
        let appearance = IconAppearance.current
        let sealed = scanner.apps.filter {
            IconApplier.isSealedSystemApp($0.path)
                && (store.hasCustomIcon(for: $0.bundleIdentifier) || store.hasDarkIcon(for: $0.bundleIdentifier))
        }
        let broken = sealed.filter { app in
            if store.hasIcon(for: app.bundleIdentifier, appearance: appearance) {
                return !IconServicesOverride.isOverrideIntact(appPath: app.path, bundleIdentifier: app.bundleIdentifier)
            }
            return IconServicesOverride.hasOverride(bundleIdentifier: app.bundleIdentifier)
        }
        return !broken.isEmpty
    }

    private func reapplySealedOverrides(force: Bool = false) {
        if isReapplyingSealed {
            pendingSealedReapply = true
            pendingSealedForce = pendingSealedForce || force
            return
        }
        guard PrivilegedHelperInstaller.isInstalled else {
            lastIndexModDate = IconServicesOverride.indexModificationDate()
            return
        }
        isReapplyingSealed = true
        defer {
            lastIndexModDate = IconServicesOverride.indexModificationDate()
            isReapplyingSealed = false
            if pendingSealedReapply {
                pendingSealedReapply = false
                let force = pendingSealedForce
                pendingSealedForce = false
                reapplySealedOverrides(force: force)
            }
        }
        let appearance = IconAppearance.current
        let targets = scanner.apps.filter { app in
            guard IconApplier.isSealedSystemApp(app.path),
                  store.hasCustomIcon(for: app.bundleIdentifier) || store.hasDarkIcon(for: app.bundleIdentifier) else {
                return false
            }
            let hasDesired = store.hasIcon(for: app.bundleIdentifier, appearance: appearance)
            if force { return hasDesired || IconServicesOverride.hasOverride(bundleIdentifier: app.bundleIdentifier) }
            if hasDesired {
                return !IconServicesOverride.isOverrideIntact(appPath: app.path, bundleIdentifier: app.bundleIdentifier)
            }
            return IconServicesOverride.hasOverride(bundleIdentifier: app.bundleIdentifier)
        }
        guard !targets.isEmpty else { return }
        let adaptive = UserDefaults(suiteName: "com.zeb.iconkeeper")?
            .bool(forKey: IconServicesOverride.adaptiveAppearanceDefaultsKey) ?? false
        IconServicesOverride.suspendIconServicesAgent()
        defer { IconServicesOverride.resumeIconServicesAgent() }
        for app in targets {
            if store.hasIcon(for: app.bundleIdentifier, appearance: appearance) {
                _ = IconServicesOverride.apply(
                    imageURL: store.storedURL(for: app.bundleIdentifier, appearance: appearance), toAppPath: app.path,
                    bundleIdentifier: app.bundleIdentifier, privilegedToolPath: nil,
                    adaptive: adaptive && !store.hasDarkIcon(for: app.bundleIdentifier), manageAgent: false
                )
            } else {
                _ = IconServicesOverride.restore(bundleIdentifier: app.bundleIdentifier, privilegedToolPath: nil)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        appearanceTask?.cancel()
        retryTask?.cancel()
        if let extraFoldersObserver {
            DistributedNotificationCenter.default().removeObserver(extraFoldersObserver)
        }
        watcher?.stop()
        scanner.stop()
    }
}
