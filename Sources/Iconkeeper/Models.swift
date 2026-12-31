import AppKit
import Foundation
import IconkeeperKit
import ServiceManagement

@Observable
final class AppModel {
    let scanner = ApplicationsScanner()
    let store = IconStore()
    let apiKeyStore = APIKeyStore()
    let profileStore = IconProfileStore()
    let historyStore = IconHistoryStore()
    private(set) var profiles: [String] = []
    /// Bundled privileged tool for root-owned bundles; nil when running unbundled (tests/dev).
    let privilegedToolPath = Bundle.main.path(forResource: "IconkeeperTool", ofType: nil)
    var selectionPath: String? { didSet { refreshMenuState() } }
    var searchText = ""
    var errorMessage: String?
    /// Increment to ask ContentView to open picker / browse sheet (menu commands, context menus).
    var chooseRequest = 0
    var browseRequest = 0
    var exportRequest: IconExportFormat?
    var restoreChoiceApp: AppRecord?
    private(set) var helperStatus: SMAppService.Status = .notFound
    private(set) var extraFolders: [String] = []
    var showHelperPrompt = false
    private(set) var privilegedReady = false
    private(set) var privilegedInstalled = false
    /// Bumped after icon store changes so SwiftUI re-reads stored icon files.
    private(set) var iconRevision = 0
    @ObservationIgnored private var appearanceMonitorTask: Task<Void, Never>?
    @ObservationIgnored private var appearanceThemeObserver: NSObjectProtocol?
    @ObservationIgnored private var lastAppearanceSignature = ""
    @ObservationIgnored private var lastSystemAppearance: IconAppearance = .light
    @ObservationIgnored private var isReapplyingSealedIcons = false
    @ObservationIgnored private var pendingSealedReapply = false
    @ObservationIgnored private var pendingSealedForce = false
    @ObservationIgnored private var didStartupReconcile = false
    @ObservationIgnored private var failedSealedAttempts: [String: String] = [:]
    @ObservationIgnored private var watchedIndexModDate: Date?
    @ObservationIgnored private var appearanceWatchDeadline = Date.distantPast
    private static let appearanceMigrationKey = "iconServicesAppearanceMigratedIDsV4"
    private static let helperRestartBuildKey = "helperRestartBuild"
    static let iconHistoryEnabledKey = "iconHistoryEnabled"
    var iconHistoryEnabled: Bool {
        didSet {
            UserDefaults.standard.set(iconHistoryEnabled, forKey: Self.iconHistoryEnabledKey)
        }
    }
    var adaptiveIconAppearance: Bool {
        didSet {
            UserDefaults.standard.set(adaptiveIconAppearance, forKey: IconServicesOverride.adaptiveAppearanceDefaultsKey)
            if oldValue != adaptiveIconAppearance {
                Task { _ = await self.reapplySealedIcons(force: true) }
            }
        }
    }

    init() {
        iconHistoryEnabled = (UserDefaults.standard.object(forKey: Self.iconHistoryEnabledKey) as? Bool) ?? true
        adaptiveIconAppearance = UserDefaults.standard.bool(forKey: IconServicesOverride.adaptiveAppearanceDefaultsKey)
        extraFolders = UserDefaults.standard.stringArray(forKey: ApplicationsScanner.extraFoldersDefaultsKey) ?? []
        scanner.extraDirectories = extraFolders
        refreshHelperStatus()
        restartHelperIfBundleChanged()
        refreshPrivileged()
        refreshProfiles()
        scanner.onUpdate = { [weak self] apps in
            guard let self else { return }
            if self.store.renameStoredIcons(for: apps) {
                self.iconRevision += 1
                self.refreshMenuState()
            }
            let migrated = Set(UserDefaults.standard.stringArray(forKey: Self.appearanceMigrationKey) ?? [])
            let pending = apps.filter {
                IconApplier.isSealedSystemApp($0.path)
                    && (self.store.hasCustomIcon(for: $0.bundleIdentifier) || self.store.hasDarkIcon(for: $0.bundleIdentifier))
                    && !migrated.contains($0.bundleIdentifier)
            }
            let runStartupVariants = !self.didStartupReconcile && !apps.isEmpty
            if runStartupVariants { self.didStartupReconcile = true }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if runStartupVariants && self.helperStatus != .enabled {
                    var failures: [String] = []
                    if IconApplier.reapplyVariantIcons(store: self.store, apps: apps,
                                                       privilegedToolPath: nil, failures: &failures) > 0 {
                        self.iconRevision += 1
                        IconApplier.refreshDockIconCache()
                    }
                    if !failures.isEmpty {
                        self.errorMessage = "Could not switch icon(s) for \(failures.joined(separator: ", "))."
                    }
                }
                _ = await self.reapplySealedIcons(apps: apps, refresh: pending.isEmpty, force: !pending.isEmpty)
            }
        }
        if helperStatus != .enabled, !UserDefaults.standard.bool(forKey: "helperPromptSeen") {
            showHelperPrompt = true
        }
        lastAppearanceSignature = IconServicesOverride.monitoredAppearanceSignature()
        lastSystemAppearance = IconAppearance.current
        watchedIndexModDate = IconServicesOverride.indexModificationDate()
        appearanceThemeObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.handleAppearanceSignatureIfNeeded()
            }
        }
        appearanceMonitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                let now = Date()
                if await self.handleAppearanceSignatureIfNeeded() {
                    // Handled by appearance change or IconServices theme change.
                } else if !self.isReapplyingSealedIcons,
                          now < self.appearanceWatchDeadline,
                          let mod = IconServicesOverride.indexModificationDate(),
                          mod != self.watchedIndexModDate {
                    let ok = await self.reapplySealedIcons()
                    self.watchedIndexModDate = IconServicesOverride.indexModificationDate() ?? mod
                    if !ok { self.appearanceWatchDeadline = .distantPast }
                }
            }
        }
    }

    @MainActor
    private func handleAppearanceSignatureIfNeeded() async -> Bool {
        let signature = IconServicesOverride.monitoredAppearanceSignature()
        let appearance = IconAppearance.current
        if appearance != lastSystemAppearance {
            lastSystemAppearance = appearance
            lastAppearanceSignature = signature
            await reapplyForAppearanceChange()
            return true
        }
        if signature != lastAppearanceSignature {
            lastAppearanceSignature = signature
            appearanceWatchDeadline = Date().addingTimeInterval(20)
            let ok = await reapplySealedIcons()
            watchedIndexModDate = IconServicesOverride.indexModificationDate()
            if !ok { appearanceWatchDeadline = .distantPast }
            return true
        }
        return false
    }

    @MainActor
    private func reapplyForAppearanceChange() async {
        appearanceWatchDeadline = Date().addingTimeInterval(20)
        if helperStatus != .enabled {
            var failures: [String] = []
            if IconApplier.reapplyVariantIcons(store: store, apps: scanner.apps,
                                               privilegedToolPath: nil, failures: &failures) > 0 {
                iconRevision += 1
                IconApplier.refreshDockIconCache()
            }
            if !failures.isEmpty {
                errorMessage = "Could not switch icon(s) for \(failures.joined(separator: ", "))."
            }
        }
        let ok = await reapplySealedIcons()
        watchedIndexModDate = IconServicesOverride.indexModificationDate()
        if !ok { appearanceWatchDeadline = .distantPast }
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

    func addExtraFolders(_ paths: [String]) {
        var updated = extraFolders
        for path in paths {
            let folder = URL(fileURLWithPath: path).standardizedFileURL.path
            if !updated.contains(folder) { updated.append(folder) }
        }
        guard updated != extraFolders else { return }
        extraFolders = updated
        saveExtraFolders()
    }

    func removeExtraFolder(_ folder: String) {
        let updated = extraFolders.filter { $0 != folder }
        guard updated != extraFolders else { return }
        extraFolders = updated
        saveExtraFolders()
    }

    private func saveExtraFolders() {
        UserDefaults.standard.set(extraFolders, forKey: ApplicationsScanner.extraFoldersDefaultsKey)
        DistributedNotificationCenter.default().postNotificationName(
            ApplicationsScanner.extraFoldersChangedNotification, object: nil,
            userInfo: [ApplicationsScanner.extraFoldersUserInfoKey: extraFolders], deliverImmediately: true
        )
        scanner.extraDirectories = extraFolders
        scanner.requestRefresh()
    }

    func requestChoose() { chooseRequest += 1 }
    func requestBrowse() { browseRequest += 1 }

    private struct SealedReapplyJob: Sendable {
        let bundleIdentifier: String
        let appPath: String
        let imageURL: URL?
    }

    @discardableResult
    func reapplySealedIcons(apps: [AppRecord]? = nil, refresh: Bool = true, force: Bool = false) async -> Bool {
        if isReapplyingSealedIcons {
            pendingSealedReapply = true
            pendingSealedForce = pendingSealedForce || force
            return true
        }
        let targets = (apps ?? scanner.apps).filter {
            IconApplier.isSealedSystemApp($0.path)
                && (store.hasCustomIcon(for: $0.bundleIdentifier) || store.hasDarkIcon(for: $0.bundleIdentifier))
        }
        guard !targets.isEmpty else { return true }
        isReapplyingSealedIcons = true
        defer {
            isReapplyingSealedIcons = false
            if pendingSealedReapply {
                pendingSealedReapply = false
                let force = pendingSealedForce
                pendingSealedForce = false
                Task { _ = await self.reapplySealedIcons(force: force) }
            }
        }
        let appearance = IconAppearance.current
        let attemptToken = "\(appearance.rawValue)|\(IconServicesOverride.indexModificationDate()?.timeIntervalSince1970 ?? -1)"
        var indexLoaded = false
        var mappedIndex: Data?
        let jobs = targets.compactMap { app -> SealedReapplyJob? in
            if store.hasIcon(for: app.bundleIdentifier, appearance: appearance) {
                if !force {
                    if failedSealedAttempts[app.bundleIdentifier] == attemptToken { return nil }
                    if !indexLoaded {
                        indexLoaded = true
                        mappedIndex = IconServicesOverride.mappedIndexData()
                    }
                    let hasVariant = store.hasDarkIcon(for: app.bundleIdentifier)
                    let intact = IconServicesOverride.isOverrideIntact(
                        appPath: app.path, bundleIdentifier: app.bundleIdentifier,
                        appearance: hasVariant ? appearance : nil, indexData: mappedIndex
                    )
                    if intact { return nil }
                }
                return SealedReapplyJob(bundleIdentifier: app.bundleIdentifier, appPath: app.path,
                                        imageURL: store.storedURL(for: app.bundleIdentifier, appearance: appearance))
            }
            guard IconServicesOverride.hasOverride(bundleIdentifier: app.bundleIdentifier) else { return nil }
            return SealedReapplyJob(bundleIdentifier: app.bundleIdentifier, appPath: app.path, imageURL: nil)
        }
        guard !jobs.isEmpty else { return true }
        let adaptive = adaptiveIconAppearance
        let darkBundleIDs = Set(jobs.map(\.bundleIdentifier).filter { store.hasDarkIcon(for: $0) })
        let toolPath = privilegedToolPath
        let (failures, failedIDs, attempted) = await Task.detached(priority: .userInitiated) {
            var failures = 0
            var failedIDs: [String] = []
            IconServicesOverride.suspendIconServicesAgent()
            defer { IconServicesOverride.resumeIconServicesAgent() }
            for job in jobs {
                let ok: Bool
                if let imageURL = job.imageURL {
                    ok = IconServicesOverride.apply(
                        imageURL: imageURL, toAppPath: job.appPath,
                        bundleIdentifier: job.bundleIdentifier,
                        privilegedToolPath: toolPath,
                        adaptive: adaptive && !darkBundleIDs.contains(job.bundleIdentifier),
                        manageAgent: false,
                        appearance: appearance
                    )
                } else {
                    ok = IconServicesOverride.restore(bundleIdentifier: job.bundleIdentifier, privilegedToolPath: toolPath)
                }
                if !ok {
                    failures += 1
                    failedIDs.append(job.bundleIdentifier)
                }
            }
            return (failures, failedIDs, jobs.map(\.bundleIdentifier))
        }.value
        for id in attempted where !failedIDs.contains(id) {
            failedSealedAttempts.removeValue(forKey: id)
        }
        for id in failedIDs {
            failedSealedAttempts[id] = attemptToken
        }
        var migrated = Set(UserDefaults.standard.stringArray(forKey: Self.appearanceMigrationKey) ?? [])
        migrated.formUnion(attempted)
        // Record the attempt even on failure so a cancelled prompt is not
        // retried on every Spotlight refresh; the Reapply button retries.
        UserDefaults.standard.set(Array(migrated).sorted(), forKey: Self.appearanceMigrationKey)
        if refresh { scanner.requestRefresh() }
        iconRevision += 1
        watchedIndexModDate = IconServicesOverride.indexModificationDate()
        if failures == 0 {
            appearanceWatchDeadline = Date().addingTimeInterval(20)
        } else {
            appearanceWatchDeadline = .distantPast
            errorMessage = "Could not reapply \(failures) icon(s)."
        }
        return failures == 0
    }

    func refreshPrivileged() {
        privilegedInstalled = PrivilegedHelperInstaller.isInstalled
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

    /// Restart the login helper after an app update so it runs the new binary.
    private func restartHelperIfBundleChanged() {
        guard helperStatus == .enabled,
              let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String,
              !build.isEmpty,
              UserDefaults.standard.string(forKey: Self.helperRestartBuildKey) != build else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["kickstart", "-k", "gui/\(getuid())/com.zeb.iconkeeper.helper"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return }
        process.waitUntilExit()
        if process.terminationStatus == 0 {
            UserDefaults.standard.set(build, forKey: Self.helperRestartBuildKey)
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

    private struct IconSnapshot: Sendable {
        let lightData: Data?
        let lightExtension: String?
        let darkData: Data?
        let darkExtension: String?
        var isEmpty: Bool { lightData == nil && darkData == nil }
    }

    private func snapshot(for app: AppRecord) -> IconSnapshot {
        let lightPresent = store.hasCustomIcon(for: app.bundleIdentifier)
        let darkPresent = store.hasDarkIcon(for: app.bundleIdentifier)
        return IconSnapshot(
            lightData: lightPresent ? store.data(for: app.bundleIdentifier) : nil,
            lightExtension: lightPresent ? store.storedURL(for: app.bundleIdentifier).pathExtension : nil,
            darkData: darkPresent ? store.darkData(for: app.bundleIdentifier) : nil,
            darkExtension: darkPresent ? store.storedURL(for: app.bundleIdentifier, appearance: .dark).pathExtension : nil
        )
    }

    private func refreshDockIfRunning(for bundleIdentifiers: Set<String>) {
        guard bundleIdentifiers.contains(where: { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }) else { return }
        IconApplier.refreshDockIconCache()
    }

    private func refreshDockIfRunning(for bundleIdentifier: String) {
        refreshDockIfRunning(for: [bundleIdentifier])
    }

    @discardableResult
    private func restoreSnapshot(_ snapshot: IconSnapshot, for app: AppRecord, refreshDock: Bool = true) -> Bool {
        defer {
            if refreshDock { refreshDockIfRunning(for: app.bundleIdentifier) }
        }
        let appearance = IconAppearance.current
        let desiredData = appearance == .dark ? (snapshot.darkData ?? snapshot.lightData) : snapshot.lightData
        if let desiredData {
            let ext = (appearance == .dark ? (snapshot.darkExtension ?? snapshot.lightExtension) : snapshot.lightExtension) ?? "png"
            let temp = FileManager.default.temporaryDirectory
                .appending(path: "iconkeeper-undo-\(UUID().uuidString).\(ext)")
            guard (try? desiredData.write(to: temp)) != nil else { return false }
            defer { try? FileManager.default.removeItem(at: temp) }
            guard applyLive(app: app, imageURL: temp, desiredHasDark: snapshot.darkData != nil) else { return false }
        } else {
            guard clearLive(app: app) else { return false }
        }
        do {
            if snapshot.lightData == nil && snapshot.darkData == nil {
                try store.clearIcon(for: app.bundleIdentifier)
            } else {
                if let lightData = snapshot.lightData {
                    try store.storeIcon(data: lightData, for: app.bundleIdentifier, displayName: app.name,
                                        fileExtension: snapshot.lightExtension)
                } else {
                    try store.clearLightIcon(for: app.bundleIdentifier)
                }
                if let darkData = snapshot.darkData {
                    try store.storeDarkIcon(data: darkData, for: app.bundleIdentifier, displayName: app.name,
                                            fileExtension: snapshot.darkExtension)
                } else {
                    try store.clearDarkIcon(for: app.bundleIdentifier)
                }
            }
        } catch {
            return false
        }
        return true
    }

    func applyIcon(at url: URL, to app: AppRecord) {
        let preparedURL: URL
        do {
            preparedURL = try IconSource.prepare(at: url)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        let sealed = IconApplier.isSealedSystemApp(app.path)
        let previousSnapshot = snapshot(for: app)
        guard let newData = try? Data(contentsOf: preparedURL) else {
            errorMessage = "Make sure that you're the 'owner' of, and have 'write' permission for, \(app.name)."
            return
        }
        // In dark mode with a dark variant, only store the light icon and leave
        // the live dark icon alone; the light one appears when light mode returns.
        let storeOnly = IconAppearance.current == .dark && store.hasDarkIcon(for: app.bundleIdentifier)
        if applyTransition(app: app, storedData: newData, sourceURL: preparedURL, storeOnly: storeOnly) {
            registerUndo(app: app, previous: previousSnapshot, current: snapshot(for: app))
            recordHistory(previousSnapshot.lightData, for: app, fileExtension: previousSnapshot.lightExtension)
            recordHistory(newData, for: app, fileExtension: preparedURL.pathExtension)
            refreshDockIfRunning(for: app.bundleIdentifier)
            scanner.requestRefresh()
        } else {
            _ = restoreSnapshot(previousSnapshot, for: app)
            errorMessage = sealed
                ? "Could not override \(app.name) through the macOS IconServices cache."
                : "Make sure that you're the 'owner' of, and have 'write' permission for, \(app.name)."
        }
        iconRevision += 1
        refreshMenuState()
    }

    /// Applies the stored icon variant live. Used when the user picks or removes
    /// a dark icon while the system is in dark mode.
    private func applyLive(app: AppRecord, imageURL: URL, allowPrompt: Bool = true,
                           desiredHasDark: Bool? = nil, appearance: IconAppearance? = nil) -> Bool {
        let targetAppearance = appearance ?? IconAppearance.current
        if IconApplier.isSealedSystemApp(app.path) {
            let hasDark = desiredHasDark ?? store.hasDarkIcon(for: app.bundleIdentifier)
            return IconServicesOverride.apply(
                imageURL: imageURL, toAppPath: app.path, bundleIdentifier: app.bundleIdentifier,
                privilegedToolPath: allowPrompt ? privilegedToolPath : nil,
                adaptive: adaptiveIconAppearance && !hasDark,
                appearance: targetAppearance
            )
        }
        return IconApplier.apply(imageURL: imageURL, toAppPath: app.path, privilegedToolPath: allowPrompt ? privilegedToolPath : nil)
    }

    func applyDarkIcon(at url: URL, to app: AppRecord) {
        let preparedURL: URL
        do {
            preparedURL = try IconSource.prepare(at: url)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        guard let newData = try? Data(contentsOf: preparedURL) else {
            errorMessage = "Could not read the selected dark mode icon."
            return
        }
        let previousSnapshot = snapshot(for: app)
        do {
            try store.storeDarkIcon(data: newData, for: app.bundleIdentifier, displayName: app.name,
                                     fileExtension: preparedURL.pathExtension)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        if IconAppearance.current == .dark {
            let darkURL = store.storedURL(for: app.bundleIdentifier, appearance: .dark)
            if !applyLive(app: app, imageURL: darkURL, desiredHasDark: true) {
                if let previous = previousSnapshot.darkData {
                    try? store.storeDarkIcon(data: previous, for: app.bundleIdentifier, displayName: app.name,
                                              fileExtension: previousSnapshot.darkExtension)
                } else {
                    try? store.clearDarkIcon(for: app.bundleIdentifier)
                }
                errorMessage = "Could not apply the dark mode icon for \(app.name)."
                iconRevision += 1
                return
            }
            refreshDockIfRunning(for: app.bundleIdentifier)
        }
        registerUndo(app: app, previous: previousSnapshot, current: snapshot(for: app))
        recordHistory(previousSnapshot.darkData, for: app, appearance: .dark,
                      fileExtension: previousSnapshot.darkExtension)
        recordHistory(newData, for: app, appearance: .dark, fileExtension: preparedURL.pathExtension)
        scanner.requestRefresh()
        iconRevision += 1
        refreshMenuState()
    }

    func removeDarkIcon(for app: AppRecord) {
        guard store.hasDarkIcon(for: app.bundleIdentifier) else { return }
        let previousSnapshot = snapshot(for: app)
        if IconAppearance.current == .dark {
            let restored: Bool
            if store.hasCustomIcon(for: app.bundleIdentifier) {
                restored = applyLive(app: app, imageURL: store.storedURL(for: app.bundleIdentifier),
                                     desiredHasDark: false, appearance: .dark)
            } else {
                restored = clearLive(app: app)
            }
            guard restored else {
                errorMessage = "Could not restore the icon for \(app.name)."
                return
            }
            refreshDockIfRunning(for: app.bundleIdentifier)
        }
        do {
            try store.clearDarkIcon(for: app.bundleIdentifier)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        registerUndo(app: app, previous: previousSnapshot, current: snapshot(for: app))
        recordHistory(previousSnapshot.darkData, for: app, appearance: .dark,
                      fileExtension: previousSnapshot.darkExtension)
        scanner.requestRefresh()
        iconRevision += 1
        refreshMenuState()
    }

    private func clearLive(app: AppRecord, allowPrompt: Bool = true) -> Bool {
        if IconApplier.isSealedSystemApp(app.path) {
            guard IconServicesOverride.hasOverride(bundleIdentifier: app.bundleIdentifier) else { return true }
            return IconServicesOverride.restore(
                bundleIdentifier: app.bundleIdentifier,
                privilegedToolPath: allowPrompt ? privilegedToolPath : nil
            )
        }
        return IconApplier.clear(appPath: app.path, privilegedToolPath: allowPrompt ? privilegedToolPath : nil)
    }

    func requestRestoreOriginalIcon(app: AppRecord) {
        let hasLight = store.hasCustomIcon(for: app.bundleIdentifier)
        let hasDark = store.hasDarkIcon(for: app.bundleIdentifier)
        if hasLight && hasDark {
            restoreChoiceApp = app
        } else if hasLight {
            restoreLightIcon(for: app)
        } else if hasDark {
            removeDarkIcon(for: app)
        }
    }

    func restoreLightIcon(for app: AppRecord) {
        guard store.hasCustomIcon(for: app.bundleIdentifier) else { return }
        guard store.hasDarkIcon(for: app.bundleIdentifier) else {
            restoreOriginalIcon(app: app)
            return
        }
        let previousSnapshot = snapshot(for: app)
        if IconAppearance.current == .light {
            guard clearLive(app: app) else {
                errorMessage = "Could not restore the original icon for \(app.name)."
                return
            }
            refreshDockIfRunning(for: app.bundleIdentifier)
        }
        do {
            try store.clearLightIcon(for: app.bundleIdentifier)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        registerUndo(app: app, previous: previousSnapshot, current: snapshot(for: app))
        recordHistory(previousSnapshot.lightData, for: app, fileExtension: previousSnapshot.lightExtension)
        scanner.requestRefresh()
        iconRevision += 1
        refreshMenuState()
    }

    func restoreOriginalIcon(app: AppRecord) {
        let previousSnapshot = snapshot(for: app)
        if applyTransition(app: app, storedData: nil, sourceURL: nil) {
            registerUndo(app: app, previous: previousSnapshot, current: snapshot(for: app))
            recordHistory(previousSnapshot.lightData, for: app, fileExtension: previousSnapshot.lightExtension)
            recordHistory(previousSnapshot.darkData, for: app, appearance: .dark,
                          fileExtension: previousSnapshot.darkExtension)
            refreshDockIfRunning(for: app.bundleIdentifier)
            scanner.requestRefresh()
        } else {
            _ = restoreSnapshot(previousSnapshot, for: app)
            errorMessage = "Could not restore the original icon for \(app.name)."
        }
        iconRevision += 1
        refreshMenuState()
    }

    private func applyTransition(app: AppRecord, storedData: Data?, sourceURL: URL?, preserveDark: Bool = false,
                                 resultHasDark: Bool? = nil, storeOnly: Bool = false) -> Bool {
        if storeOnly {
            guard let storedData else { return false }
            return (try? store.storeIcon(data: storedData, for: app.bundleIdentifier, displayName: app.name,
                                         fileExtension: sourceURL?.pathExtension)) != nil
        }
        if IconApplier.isSealedSystemApp(app.path) {
            if let storedData {
                let applied: Bool
                let hasDark = resultHasDark ?? store.hasDarkIcon(for: app.bundleIdentifier)
                let adaptive = adaptiveIconAppearance && !hasDark
                if let sourceURL {
                    applied = IconServicesOverride.apply(imageURL: sourceURL, toAppPath: app.path, bundleIdentifier: app.bundleIdentifier, privilegedToolPath: privilegedToolPath, adaptive: adaptive, appearance: IconAppearance.current)
                } else {
                    let temp = FileManager.default.temporaryDirectory
                        .appending(path: "iconkeeper-undo-\(UUID().uuidString)")
                    guard (try? storedData.write(to: temp)) != nil else { return false }
                    applied = IconServicesOverride.apply(imageURL: temp, toAppPath: app.path, bundleIdentifier: app.bundleIdentifier, privilegedToolPath: privilegedToolPath, adaptive: adaptive, appearance: IconAppearance.current)
                    try? FileManager.default.removeItem(at: temp)
                }
                guard applied else { return false }
                return (try? store.storeIcon(data: storedData, for: app.bundleIdentifier, displayName: app.name, fileExtension: sourceURL?.pathExtension)) != nil
            }
            guard clearLive(app: app) else { return false }
            do {
                if preserveDark { try store.clearLightIcon(for: app.bundleIdentifier) }
                else { try store.clearIcon(for: app.bundleIdentifier) }
            } catch { return false }
            return true
        }
        // Live change first: if applying fails, the stored copy is untouched.
        let liveOK: Bool
        if let sourceURL {
            liveOK = IconApplier.apply(imageURL: sourceURL, toAppPath: app.path, privilegedToolPath: privilegedToolPath)
        } else if let storedData {
            let temp = FileManager.default.temporaryDirectory
                .appending(path: "iconkeeper-undo-\(UUID().uuidString)")
            guard (try? storedData.write(to: temp)) != nil else { return false }
            defer { try? FileManager.default.removeItem(at: temp) }
            liveOK = IconApplier.apply(imageURL: temp, toAppPath: app.path, privilegedToolPath: privilegedToolPath)
        } else {
            liveOK = IconApplier.clear(appPath: app.path, privilegedToolPath: privilegedToolPath)
        }
        guard liveOK else { return false }
        do {
            if let storedData {
                try store.storeIcon(data: storedData, for: app.bundleIdentifier, displayName: app.name, fileExtension: sourceURL?.pathExtension)
            } else if preserveDark {
                try store.clearLightIcon(for: app.bundleIdentifier)
            } else {
                try store.clearIcon(for: app.bundleIdentifier)
            }
        } catch {
            return false
        }
        return true
    }

    private func recordHistory(_ data: Data?, for app: AppRecord, appearance: IconAppearance = .light,
                               fileExtension: String? = nil) {
        guard iconHistoryEnabled, let data else { return }
        try? historyStore.record(data: data, for: app.bundleIdentifier, fileExtension: fileExtension,
                                 appearance: appearance)
    }

    func historyEntries(for app: AppRecord, appearance: IconAppearance = .light) -> [IconHistoryEntry] {
        _ = iconRevision
        return historyStore.entries(for: app.bundleIdentifier, appearance: appearance)
    }

    var hasIconHistory: Bool {
        _ = iconRevision
        return historyStore.hasEntries()
    }

    func clearIconHistory() {
        do {
            try historyStore.clearAll()
            iconRevision += 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reapplyHistoryIcon(_ entry: IconHistoryEntry, for app: AppRecord, appearance: IconAppearance = .light) {
        guard let data = try? Data(contentsOf: entry.url) else {
            errorMessage = "Could not read the cached icon."
            return
        }
        if appearance == .dark {
            let previousSnapshot = snapshot(for: app)
            do {
                try store.storeDarkIcon(data: data, for: app.bundleIdentifier, displayName: app.name,
                                         fileExtension: entry.url.pathExtension)
            } catch {
                errorMessage = error.localizedDescription
                return
            }
            if IconAppearance.current == .dark {
                let darkURL = store.storedURL(for: app.bundleIdentifier, appearance: .dark)
                if !applyLive(app: app, imageURL: darkURL, desiredHasDark: true) {
                    if let previous = previousSnapshot.darkData {
                        try? store.storeDarkIcon(data: previous, for: app.bundleIdentifier, displayName: app.name,
                                                  fileExtension: previousSnapshot.darkExtension)
                    } else {
                        try? store.clearDarkIcon(for: app.bundleIdentifier)
                    }
                    errorMessage = "Could not apply the dark mode icon for \(app.name)."
                    iconRevision += 1
                    return
                }
                refreshDockIfRunning(for: app.bundleIdentifier)
            }
            registerUndo(app: app, previous: previousSnapshot, current: snapshot(for: app))
            recordHistory(previousSnapshot.darkData, for: app, appearance: .dark,
                          fileExtension: previousSnapshot.darkExtension)
            recordHistory(data, for: app, appearance: .dark, fileExtension: entry.url.pathExtension)
            scanner.requestRefresh()
            iconRevision += 1
            refreshMenuState()
            return
        }
        let previousSnapshot = snapshot(for: app)
        let storeOnly = IconAppearance.current == .dark && store.hasDarkIcon(for: app.bundleIdentifier)
        if applyTransition(app: app, storedData: data, sourceURL: entry.url, storeOnly: storeOnly) {
            registerUndo(app: app, previous: previousSnapshot, current: snapshot(for: app))
            recordHistory(previousSnapshot.lightData, for: app, fileExtension: previousSnapshot.lightExtension)
            recordHistory(data, for: app, fileExtension: entry.url.pathExtension)
            refreshDockIfRunning(for: app.bundleIdentifier)
            scanner.requestRefresh()
        } else {
            _ = restoreSnapshot(previousSnapshot, for: app)
            errorMessage = IconApplier.isSealedSystemApp(app.path)
                ? "Could not override \(app.name) through the macOS IconServices cache."
                : "Could not reapply the icon for \(app.name)."
        }
        iconRevision += 1
        refreshMenuState()
    }

    func currentIconImage(for app: AppRecord) -> NSImage? {
        let appearance = IconAppearance.current
        if store.hasIcon(for: app.bundleIdentifier, appearance: appearance),
           let image = NSImage(contentsOf: store.storedURL(for: app.bundleIdentifier, appearance: appearance)) {
            return image
        }
        return NSWorkspace.shared.icon(forFile: app.path)
    }

    func exportIcon(for app: AppRecord, appearance: IconAppearance? = nil, format: IconExportFormat, to url: URL) {
        let image: NSImage?
        if let appearance, store.hasIcon(for: app.bundleIdentifier, appearance: appearance) {
            image = NSImage(contentsOf: store.storedURL(for: app.bundleIdentifier, appearance: appearance))
        } else if store.hasCustomIcon(for: app.bundleIdentifier) {
            image = NSImage(contentsOf: store.storedURL(for: app.bundleIdentifier))
        } else if store.hasDarkIcon(for: app.bundleIdentifier) {
            image = NSImage(contentsOf: store.storedURL(for: app.bundleIdentifier, appearance: .dark))
        } else {
            image = currentIconImage(for: app)
        }
        guard let image else {
            errorMessage = "Could not read the current icon for \(app.name)."
            return
        }
        do {
            try IconExporter.export(image: image, as: format, to: url)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func exportHistoryIcon(_ entry: IconHistoryEntry, format: IconExportFormat, to url: URL) {
        guard let image = NSImage(contentsOf: entry.url) else {
            errorMessage = "Could not read the cached icon."
            return
        }
        do {
            try IconExporter.export(image: image, as: format, to: url)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func registerUndo(app: AppRecord, previous: IconSnapshot, current: IconSnapshot) {
        guard let undoManager = NSApp.mainWindow?.undoManager else { return }
        undoManager.setActionName(current.isEmpty ? "Restore Original Icon" : "Apply Custom Icon")
        undoManager.registerUndo(withTarget: self) { target in
            let model = target
            MainActor.assumeIsolated {
                if model.restoreSnapshot(previous, for: app) {
                    model.registerUndo(app: app, previous: current, current: previous)
                }
                model.scanner.requestRefresh()
                model.iconRevision += 1
                model.refreshMenuState()
            }
        }
    }

    func refreshProfiles() {
        do {
            profiles = try profileStore.listProfiles()
        } catch {
            profiles = []
            errorMessage = error.localizedDescription
        }
    }

    func removePrivilegedHelper() {
        if PrivilegedHelperInstaller.remove() {
            refreshPrivileged()
        } else {
            errorMessage = "Privileged helper removal failed."
        }
    }

    func saveProfile(name: String) {
        do {
            try profileStore.saveProfile(name: name, from: store)
            refreshProfiles()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func exportProfile(name: String, to url: URL) {
        do {
            try ProfileArchive.exportProfile(name: name, from: profileStore, to: url)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func profileNameForImport(from url: URL) -> String? {
        do {
            return try ProfileArchive.profileName(in: url)
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func importProfile(from url: URL, replacingExisting: Bool = false) {
        do {
            _ = try ProfileArchive.importProfile(from: url, into: profileStore, replacingExisting: replacingExisting)
            refreshProfiles()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteProfile(name: String) {
        do {
            try profileStore.deleteProfile(name: name)
            refreshProfiles()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Creates a Dock wrapper app for sealed-system apps that cannot take a custom icon directly.
    func createWrapper(for app: AppRecord) {
        let directory = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications")
        let iconSource: URL? = store.hasCustomIcon(for: app.bundleIdentifier)
            ? store.storedURL(for: app.bundleIdentifier)
            : (store.hasDarkIcon(for: app.bundleIdentifier) ? store.storedURL(for: app.bundleIdentifier, appearance: .dark) : nil)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let wrapper = try WrapperAppFactory.createWrapper(for: app, in: directory, iconSourceURL: iconSource)
            NSWorkspace.shared.activateFileViewerSelecting([wrapper])
        } catch {
            errorMessage = "Wrapper creation failed: \(error.localizedDescription)"
        }
    }

    /// Applies a saved profile: clears customs not in the profile, then applies every profile icon.
    func applyProfile(name: String) {
        NSApp.mainWindow?.undoManager?.removeAllActions(withTarget: self)
        let lightEntries = profileStore.profileIcons(name: name)
        let lightById = Dictionary(lightEntries.map { ($0.bundleIdentifier, $0.url) }, uniquingKeysWith: { first, _ in first })
        let darkById = Dictionary(profileStore.profileDarkIcons(name: name).map { ($0.bundleIdentifier, $0.url) },
                                  uniquingKeysWith: { first, _ in first })
        let profileIds = Set(lightById.keys).union(darkById.keys)
        var failures = 0
        var missing: [String] = []
        var changedIds: Set<String> = []
        for bundleId in store.storedBundleIdentifiers() where !profileIds.contains(bundleId) {
            guard let app = scanner.apps.first(where: { $0.bundleIdentifier == bundleId }) else {
                missing.append(bundleId)
                continue
            }
            let previousSnapshot = snapshot(for: app)
            let ok = applyTransition(app: app, storedData: nil, sourceURL: nil)
            if ok {
                changedIds.insert(bundleId)
                recordHistory(previousSnapshot.lightData, for: app, fileExtension: previousSnapshot.lightExtension)
                recordHistory(previousSnapshot.darkData, for: app, appearance: .dark,
                              fileExtension: previousSnapshot.darkExtension)
            } else {
                if !restoreSnapshot(previousSnapshot, for: app, refreshDock: false) { changedIds.insert(bundleId) }
                failures += 1
            }
        }
        for bundleId in profileIds.sorted() {
            guard let app = scanner.apps.first(where: { $0.bundleIdentifier == bundleId }) else {
                missing.append(bundleId)
                continue
            }
            if let lightURL = lightById[bundleId] {
                guard let data = try? Data(contentsOf: lightURL) else {
                    failures += 1
                    continue
                }
                var darkPayload: (data: Data, ext: String)?
                if let darkURL = darkById[bundleId] {
                    guard let darkData = try? Data(contentsOf: darkURL) else {
                        failures += 1
                        continue
                    }
                    darkPayload = (darkData, darkURL.pathExtension)
                }
                let previousSnapshot = snapshot(for: app)
                let storeOnly = IconAppearance.current == .dark && darkPayload != nil
                if applyTransition(app: app, storedData: data, sourceURL: lightURL,
                                   resultHasDark: darkPayload != nil, storeOnly: storeOnly) {
                    if let darkPayload {
                        do {
                            try store.storeDarkIcon(data: darkPayload.data, for: app.bundleIdentifier, displayName: app.name,
                                                     fileExtension: darkPayload.ext)
                        } catch {
                            if !restoreSnapshot(previousSnapshot, for: app, refreshDock: false) { changedIds.insert(bundleId) }
                            failures += 1
                            continue
                        }
                        recordHistory(previousSnapshot.darkData, for: app, appearance: .dark,
                                      fileExtension: previousSnapshot.darkExtension)
                        recordHistory(darkPayload.data, for: app, appearance: .dark, fileExtension: darkPayload.ext)
                    } else {
                        do {
                            try store.clearDarkIcon(for: app.bundleIdentifier)
                        } catch {
                            if !restoreSnapshot(previousSnapshot, for: app, refreshDock: false) { changedIds.insert(bundleId) }
                            failures += 1
                            continue
                        }
                        recordHistory(previousSnapshot.darkData, for: app, appearance: .dark,
                                      fileExtension: previousSnapshot.darkExtension)
                    }
                    recordHistory(previousSnapshot.lightData, for: app, fileExtension: previousSnapshot.lightExtension)
                    recordHistory(data, for: app, fileExtension: lightURL.pathExtension)
                    changedIds.insert(bundleId)
                } else {
                    if !restoreSnapshot(previousSnapshot, for: app, refreshDock: false) { changedIds.insert(bundleId) }
                    failures += 1
                }
            } else if let darkURL = darkById[bundleId] {
                guard let darkData = try? Data(contentsOf: darkURL) else {
                    failures += 1
                    continue
                }
                let previousSnapshot = snapshot(for: app)
                if store.hasCustomIcon(for: app.bundleIdentifier) {
                    if IconAppearance.current == .dark {
                        // Dark mode shows the dark variant; drop the light entry
                        // without clearing the live icon before the dark apply.
                        do {
                            try store.clearLightIcon(for: app.bundleIdentifier)
                        } catch {
                            if !restoreSnapshot(previousSnapshot, for: app, refreshDock: false) { changedIds.insert(bundleId) }
                            failures += 1
                            continue
                        }
                    } else {
                        guard applyTransition(app: app, storedData: nil, sourceURL: nil) else {
                            if !restoreSnapshot(previousSnapshot, for: app, refreshDock: false) { changedIds.insert(bundleId) }
                            failures += 1
                            continue
                        }
                    }
                }
                do {
                    try store.storeDarkIcon(data: darkData, for: app.bundleIdentifier, displayName: app.name,
                                             fileExtension: darkURL.pathExtension)
                } catch {
                    if !restoreSnapshot(previousSnapshot, for: app, refreshDock: false) { changedIds.insert(bundleId) }
                    failures += 1
                    continue
                }
                changedIds.insert(bundleId)
                recordHistory(previousSnapshot.lightData, for: app, fileExtension: previousSnapshot.lightExtension)
                recordHistory(previousSnapshot.darkData, for: app, appearance: .dark,
                              fileExtension: previousSnapshot.darkExtension)
                recordHistory(darkData, for: app, appearance: .dark, fileExtension: darkURL.pathExtension)
            }
        }
        if IconAppearance.current == .dark {
            for bundleId in darkById.keys {
                guard let app = scanner.apps.first(where: { $0.bundleIdentifier == bundleId }),
                      store.hasDarkIcon(for: bundleId) else { continue }
                if !applyLive(app: app, imageURL: store.storedURL(for: bundleId, appearance: .dark),
                              desiredHasDark: true) {
                    failures += 1
                } else {
                    changedIds.insert(bundleId)
                }
            }
        }
        refreshDockIfRunning(for: changedIds)
        scanner.requestRefresh()
        iconRevision += 1
        refreshMenuState()
        if failures > 0 || !missing.isEmpty {
            var text = "Profile \(name) applied with \(failures) failure(s)."
            if !missing.isEmpty {
                text += " Not found on this Mac: \(missing.joined(separator: ", "))."
            }
            errorMessage = text
        }
    }

    func reapplyAllIcons() async -> Bool {
        var failures: [String] = []
        if IconApplier.reapplyVariantIcons(store: store, apps: scanner.apps,
                                           privilegedToolPath: privilegedToolPath, failures: &failures) > 0 {
            iconRevision += 1
            IconApplier.refreshDockIconCache()
        }
        let ok = await reapplySealedIcons(force: true)
        if !failures.isEmpty {
            errorMessage = "Could not switch icon(s) for \(failures.joined(separator: ", "))."
            return false
        }
        return ok
    }

    func refreshMenuState() {
        MenuState.shared.update(
            hasSelection: selectedApp != nil,
            hasCustomIcon: selectedApp.map {
                store.hasCustomIcon(for: $0.bundleIdentifier) || store.hasDarkIcon(for: $0.bundleIdentifier)
            } ?? false
        )
    }
}