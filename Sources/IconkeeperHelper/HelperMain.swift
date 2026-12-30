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
    private var appearanceThemeObserver: NSObjectProtocol?
    private var lastAppearanceSignature = ""
    private var lastSystemAppearance: IconAppearance = .light
    private var lastIndexModDate: Date?
    private var isReapplyingSealed = false
    private var pendingSealedReapply = false
    private var pendingSealedForce = false
    private var lastSealedCheckSignature = ""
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
            let changed = IconApplier.reapplyStoredIcons(store: store, apps: apps, state: &state)
            self.reapplyState = state
            if changed > 0 { IconApplier.refreshDockIconCache() }
            if self.sealedOverrideNeedsReapply() { self.reapplySealedOverrides() }
        }
        lastIndexModDate = IconServicesOverride.indexModificationDate()
        // Start watching before the initial scan so updates during startup are caught.
        startWatcher()
        scanner.start()
        startAppearanceMonitor()
    }

    private func startAppearanceMonitor() {
        lastAppearanceSignature = IconServicesOverride.monitoredAppearanceSignature()
        lastSystemAppearance = IconAppearance.current
        appearanceThemeObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = self.handleAppearanceSignatureIfNeeded()
            }
        }
        appearanceTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                if self.handleAppearanceSignatureIfNeeded() {
                    // Handled by appearance change or IconServices theme change.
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

    private func handleAppearanceSignatureIfNeeded() -> Bool {
        let signature = IconServicesOverride.monitoredAppearanceSignature()
        let appearance = IconAppearance.current
        if appearance != lastSystemAppearance {
            lastSystemAppearance = appearance
            lastAppearanceSignature = signature
            applyAppearanceChange()
            return true
        }
        if signature != lastAppearanceSignature {
            lastAppearanceSignature = signature
            reapplySealedOverrides()
            return true
        }
        return false
    }

    private func applyAppearanceChange() {
        var failures: [String] = []
        let changed = IconApplier.reapplyVariantIcons(
            store: store, apps: scanner.apps, privilegedToolPath: nil, failures: &failures
        )
        if changed > 0 {
            IconApplier.refreshDockIconCache()
        }
        reapplyState = IconApplier.ReapplyState()
        reapplySealedOverrides()
    }

    private func sealedCheckSignature() -> String {
        let appearance = IconAppearance.current
        let dates = store.storedIconModificationDates()
        let indexDate = IconServicesOverride.indexModificationDate()?.timeIntervalSince1970 ?? -1
        var parts = ["\(appearance.rawValue)|\(indexDate)|\(PrivilegedHelperInstaller.isInstalled)"]
        let sealed = scanner.apps.filter {
            IconApplier.isSealedSystemApp($0.path)
                && (store.hasCustomIcon(for: $0.bundleIdentifier) || store.hasDarkIcon(for: $0.bundleIdentifier))
        }.sorted { $0.bundleIdentifier < $1.bundleIdentifier }
        for app in sealed {
            let appDate = (try? FileManager.default.attributesOfItem(atPath: app.path)[.modificationDate] as? Date)?
                .timeIntervalSince1970 ?? 0
            let backupDate = IconServicesOverride.backupModificationDate(bundleIdentifier: app.bundleIdentifier)?
                .timeIntervalSince1970 ?? 0
            let storeDate = dates[app.bundleIdentifier]?.timeIntervalSince1970 ?? 0
            parts.append("\(app.bundleIdentifier)|\(storeDate)|\(appDate)|\(backupDate)")
        }
        return parts.joined(separator: ";")
    }

    private func sealedOverrideNeedsReapply() -> Bool {
        let signature = sealedCheckSignature()
        if signature == lastSealedCheckSignature { return false }
        lastSealedCheckSignature = signature
        let appearance = IconAppearance.current
        let canApply = PrivilegedHelperInstaller.isInstalled
        let indexData = IconServicesOverride.mappedIndexData()
        let sealed = scanner.apps.filter {
            IconApplier.isSealedSystemApp($0.path)
                && (store.hasCustomIcon(for: $0.bundleIdentifier) || store.hasDarkIcon(for: $0.bundleIdentifier))
        }
        let broken = sealed.contains { app in
            autoreleasepool {
                if store.hasIcon(for: app.bundleIdentifier, appearance: appearance) {
                    guard canApply else { return false }
                    let hasVariant = store.hasDarkIcon(for: app.bundleIdentifier)
                    return !IconServicesOverride.isOverrideIntact(
                        appPath: app.path, bundleIdentifier: app.bundleIdentifier,
                        appearance: hasVariant ? appearance : nil, indexData: indexData
                    )
                }
                return IconServicesOverride.hasOverride(bundleIdentifier: app.bundleIdentifier)
            }
        }
        return broken
    }

    private func reapplySealedOverrides(force: Bool = false) {
        if isReapplyingSealed {
            pendingSealedReapply = true
            pendingSealedForce = pendingSealedForce || force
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
        let canApply = PrivilegedHelperInstaller.isInstalled
        let indexData = IconServicesOverride.mappedIndexData()
        let targets = scanner.apps.filter { app in
            guard IconApplier.isSealedSystemApp(app.path),
                  store.hasCustomIcon(for: app.bundleIdentifier) || store.hasDarkIcon(for: app.bundleIdentifier) else {
                return false
            }
            let hasDesired = store.hasIcon(for: app.bundleIdentifier, appearance: appearance)
            if hasDesired {
                guard canApply else { return false }
                if force { return true }
                let hasVariant = store.hasDarkIcon(for: app.bundleIdentifier)
                return !IconServicesOverride.isOverrideIntact(
                    appPath: app.path, bundleIdentifier: app.bundleIdentifier,
                    appearance: hasVariant ? appearance : nil, indexData: indexData
                )
            }
            return IconServicesOverride.hasOverride(bundleIdentifier: app.bundleIdentifier)
        }
        lastSealedCheckSignature = sealedCheckSignature()
        guard !targets.isEmpty else { return }
        let adaptive = UserDefaults(suiteName: "com.zeb.iconkeeper")?
            .bool(forKey: IconServicesOverride.adaptiveAppearanceDefaultsKey) ?? false
        IconServicesOverride.suspendIconServicesAgent()
        defer { IconServicesOverride.resumeIconServicesAgent() }
        for app in targets {
            autoreleasepool {
                if store.hasIcon(for: app.bundleIdentifier, appearance: appearance) {
                    _ = IconServicesOverride.apply(
                        imageURL: store.storedURL(for: app.bundleIdentifier, appearance: appearance), toAppPath: app.path,
                        bundleIdentifier: app.bundleIdentifier, privilegedToolPath: nil,
                        adaptive: adaptive && !store.hasDarkIcon(for: app.bundleIdentifier), manageAgent: false,
                        appearance: appearance
                    )
                } else {
                    _ = IconServicesOverride.restore(bundleIdentifier: app.bundleIdentifier, privilegedToolPath: nil)
                }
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
