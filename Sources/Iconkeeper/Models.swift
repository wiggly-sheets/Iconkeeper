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
    private(set) var helperStatus: SMAppService.Status = .notFound
    private(set) var extraFolders: [String] = []
    var showHelperPrompt = false
    private(set) var privilegedReady = false
    private(set) var privilegedInstalled = false
    /// Bumped after icon store changes so SwiftUI re-reads stored icon files.
    private(set) var iconRevision = 0
    @ObservationIgnored private var appearanceMonitorTask: Task<Void, Never>?
    @ObservationIgnored private var lastAppearanceSignature = ""
    @ObservationIgnored private var isReapplyingSealedIcons = false
    @ObservationIgnored private var pendingSealedReapply = false
    @ObservationIgnored private var watchedIndexModDate: Date?
    @ObservationIgnored private var appearanceWatchDeadline = Date.distantPast
    @ObservationIgnored private var indexRetryCount = 0
    private static let appearanceMigrationKey = "iconServicesAppearanceMigratedIDsV4"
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
                Task { _ = await self.reapplySealedIcons() }
            }
        }
    }

    init() {
        iconHistoryEnabled = (UserDefaults.standard.object(forKey: Self.iconHistoryEnabledKey) as? Bool) ?? true
        adaptiveIconAppearance = UserDefaults.standard.bool(forKey: IconServicesOverride.adaptiveAppearanceDefaultsKey)
        extraFolders = UserDefaults.standard.stringArray(forKey: ApplicationsScanner.extraFoldersDefaultsKey) ?? []
        scanner.extraDirectories = extraFolders
        refreshHelperStatus()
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
                IconApplier.isSealedSystemApp($0.path) && self.store.hasCustomIcon(for: $0.bundleIdentifier)
                    && !migrated.contains($0.bundleIdentifier)
            }
            if !pending.isEmpty {
                Task { _ = await self.reapplySealedIcons(apps: pending, refresh: false) }
            }
        }
        if helperStatus != .enabled, !UserDefaults.standard.bool(forKey: "helperPromptSeen") {
            showHelperPrompt = true
        }
        lastAppearanceSignature = IconServicesOverride.appearanceSignature()
        watchedIndexModDate = IconServicesOverride.indexModificationDate()
        appearanceMonitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                let now = Date()
                let signature = IconServicesOverride.appearanceSignature()
                if signature != self.lastAppearanceSignature {
                    self.lastAppearanceSignature = signature
                    self.appearanceWatchDeadline = now.addingTimeInterval(20)
                    self.indexRetryCount = 0
                    let ok = await self.reapplySealedIcons()
                    self.watchedIndexModDate = IconServicesOverride.indexModificationDate()
                    if !ok { self.watchedIndexModDate = nil }
                } else if !self.isReapplyingSealedIcons,
                          now < self.appearanceWatchDeadline,
                          let mod = IconServicesOverride.indexModificationDate(),
                          mod != self.watchedIndexModDate {
                    let ok = await self.reapplySealedIcons()
                    self.watchedIndexModDate = IconServicesOverride.indexModificationDate() ?? mod
                    if !ok {
                        self.indexRetryCount += 1
                        if self.indexRetryCount <= 5 {
                            self.watchedIndexModDate = nil
                        } else {
                            self.appearanceWatchDeadline = .distantPast
                        }
                    } else {
                        self.indexRetryCount = 0
                    }
                }
            }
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
        let imageURL: URL
    }

    @discardableResult
    func reapplySealedIcons(apps: [AppRecord]? = nil, refresh: Bool = true) async -> Bool {
        if isReapplyingSealedIcons {
            pendingSealedReapply = true
            return true
        }
        let targets = (apps ?? scanner.apps).filter {
            IconApplier.isSealedSystemApp($0.path) && store.hasCustomIcon(for: $0.bundleIdentifier)
        }
        guard !targets.isEmpty else { return true }
        isReapplyingSealedIcons = true
        defer {
            isReapplyingSealedIcons = false
            if pendingSealedReapply {
                pendingSealedReapply = false
                Task { _ = await self.reapplySealedIcons() }
            }
        }
        let jobs = targets.map {
            SealedReapplyJob(bundleIdentifier: $0.bundleIdentifier, appPath: $0.path,
                             imageURL: store.storedURL(for: $0.bundleIdentifier))
        }
        let adaptive = adaptiveIconAppearance
        let toolPath = privilegedToolPath
        let (failures, attempted) = await Task.detached(priority: .userInitiated) {
            var failures = 0
            IconServicesOverride.suspendIconServicesAgent()
            defer { IconServicesOverride.resumeIconServicesAgent() }
            for job in jobs {
                if !IconServicesOverride.apply(imageURL: job.imageURL, toAppPath: job.appPath,
                                               bundleIdentifier: job.bundleIdentifier,
                                               privilegedToolPath: toolPath, adaptive: adaptive,
                                               manageAgent: false) {
                    failures += 1
                }
            }
            return (failures, jobs.map(\.bundleIdentifier))
        }.value
        var migrated = Set(UserDefaults.standard.stringArray(forKey: Self.appearanceMigrationKey) ?? [])
        migrated.formUnion(attempted)
        // Record the attempt even on failure so a cancelled prompt is not
        // retried on every Spotlight refresh; the Reapply button retries.
        UserDefaults.standard.set(Array(migrated).sorted(), forKey: Self.appearanceMigrationKey)
        if refresh { scanner.requestRefresh() }
        iconRevision += 1
        if failures == 0 {
            appearanceWatchDeadline = Date().addingTimeInterval(20)
            watchedIndexModDate = IconServicesOverride.indexModificationDate()
        } else {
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
        let preparedURL: URL
        do {
            preparedURL = try IconSource.prepare(at: url)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        let sealed = IconApplier.isSealedSystemApp(app.path)
        let previous = store.data(for: app.bundleIdentifier)
        guard let newData = try? Data(contentsOf: preparedURL) else {
            errorMessage = "Make sure that you're the 'owner' of, and have 'write' permission for, \(app.name)."
            return
        }
        if applyTransition(app: app, storedData: newData, sourceURL: preparedURL) {
            registerUndo(app: app, previous: previous, current: newData)
            recordHistory(previous, for: app)
            recordHistory(newData, for: app, fileExtension: preparedURL.pathExtension)
            scanner.requestRefresh()
        } else {
            _ = applyTransition(app: app, storedData: previous, sourceURL: nil)
            errorMessage = sealed
                ? "Could not override \(app.name) through the macOS IconServices cache."
                : "Make sure that you're the 'owner' of, and have 'write' permission for, \(app.name)."
        }
        iconRevision += 1
        refreshMenuState()
    }

    func restoreOriginalIcon(app: AppRecord) {
        let previous = store.data(for: app.bundleIdentifier)
        if applyTransition(app: app, storedData: nil, sourceURL: nil) {
            registerUndo(app: app, previous: previous, current: nil)
            recordHistory(previous, for: app)
            scanner.requestRefresh()
        } else {
            _ = applyTransition(app: app, storedData: previous, sourceURL: nil)
            errorMessage = "Could not restore the original icon for \(app.name)."
        }
        iconRevision += 1
        refreshMenuState()
    }

    private func applyTransition(app: AppRecord, storedData: Data?, sourceURL: URL?) -> Bool {
        if IconApplier.isSealedSystemApp(app.path) {
            if let storedData {
                let applied: Bool
                if let sourceURL {
                    applied = IconServicesOverride.apply(imageURL: sourceURL, toAppPath: app.path, bundleIdentifier: app.bundleIdentifier, privilegedToolPath: privilegedToolPath, adaptive: adaptiveIconAppearance)
                } else {
                    let temp = FileManager.default.temporaryDirectory
                        .appending(path: "iconkeeper-undo-\(UUID().uuidString)")
                    guard (try? storedData.write(to: temp)) != nil else { return false }
                    applied = IconServicesOverride.apply(imageURL: temp, toAppPath: app.path, bundleIdentifier: app.bundleIdentifier, privilegedToolPath: privilegedToolPath, adaptive: adaptiveIconAppearance)
                    try? FileManager.default.removeItem(at: temp)
                }
                guard applied else { return false }
                return (try? store.storeIcon(data: storedData, for: app.bundleIdentifier, displayName: app.name, fileExtension: sourceURL?.pathExtension)) != nil
            }
            guard IconServicesOverride.restore(bundleIdentifier: app.bundleIdentifier, privilegedToolPath: privilegedToolPath) else { return false }
            do { try store.clearIcon(for: app.bundleIdentifier) } catch { return false }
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
            } else {
                try store.clearIcon(for: app.bundleIdentifier)
            }
        } catch {
            return false
        }
        return true
    }

    private func recordHistory(_ data: Data?, for app: AppRecord, fileExtension: String? = nil) {
        guard iconHistoryEnabled, let data else { return }
        try? historyStore.record(data: data, for: app.bundleIdentifier, fileExtension: fileExtension)
    }

    func historyEntries(for app: AppRecord) -> [IconHistoryEntry] {
        _ = iconRevision
        return historyStore.entries(for: app.bundleIdentifier)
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

    func reapplyHistoryIcon(_ entry: IconHistoryEntry, for app: AppRecord) {
        guard let data = try? Data(contentsOf: entry.url) else {
            errorMessage = "Could not read the cached icon."
            return
        }
        let previous = store.data(for: app.bundleIdentifier)
        if applyTransition(app: app, storedData: data, sourceURL: entry.url) {
            registerUndo(app: app, previous: previous, current: data)
            recordHistory(previous, for: app)
            recordHistory(data, for: app, fileExtension: entry.url.pathExtension)
            scanner.requestRefresh()
        } else {
            errorMessage = IconApplier.isSealedSystemApp(app.path)
                ? "Could not override \(app.name) through the macOS IconServices cache."
                : "Could not reapply the icon for \(app.name)."
        }
        iconRevision += 1
        refreshMenuState()
    }

    func currentIconImage(for app: AppRecord) -> NSImage? {
        if store.hasCustomIcon(for: app.bundleIdentifier),
           let image = NSImage(contentsOf: store.storedURL(for: app.bundleIdentifier)) {
            return image
        }
        return NSWorkspace.shared.icon(forFile: app.path)
    }

    func exportIcon(for app: AppRecord, format: IconExportFormat, to url: URL) {
        guard let image = currentIconImage(for: app) else {
            errorMessage = "Could not read the current icon for \(app.name)."
            return
        }
        do {
            try IconExporter.export(image: image, as: format, to: url)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func registerUndo(app: AppRecord, previous: Data?, current: Data?) {
        guard let undoManager = NSApp.mainWindow?.undoManager else { return }
        undoManager.setActionName(current == nil ? "Restore Original Icon" : "Apply Custom Icon")
        undoManager.registerUndo(withTarget: self) { target in
            let model = target
            MainActor.assumeIsolated {
                if model.applyTransition(app: app, storedData: previous, sourceURL: nil) {
                    model.registerUndo(app: app, previous: current, current: previous)
                }
                model.scanner.requestRefresh()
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
        let iconSource = store.hasCustomIcon(for: app.bundleIdentifier) ? store.storedURL(for: app.bundleIdentifier) : nil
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
        let entries = profileStore.profileIcons(name: name)
        let entryIds = Set(entries.map(\.bundleIdentifier))
        var failures = 0
        var missing: [String] = []
        for bundleId in store.storedBundleIdentifiers() where !entryIds.contains(bundleId) {
            guard let app = scanner.apps.first(where: { $0.bundleIdentifier == bundleId }) else {
                missing.append(bundleId)
                try? store.clearIcon(for: bundleId)
                continue
            }
            let previous = store.data(for: bundleId)
            let ok = applyTransition(app: app, storedData: nil, sourceURL: nil)
            if ok {
                recordHistory(previous, for: app)
            } else {
                failures += 1
            }
        }
        for entry in entries {
            guard let app = scanner.apps.first(where: { $0.bundleIdentifier == entry.bundleIdentifier }) else {
                missing.append(entry.bundleIdentifier)
                continue
            }
            guard let data = try? Data(contentsOf: entry.url) else {
                failures += 1
                continue
            }
            let previous = store.data(for: app.bundleIdentifier)
            if applyTransition(app: app, storedData: data, sourceURL: entry.url) {
                recordHistory(previous, for: app)
                recordHistory(data, for: app, fileExtension: entry.url.pathExtension)
            } else {
                failures += 1
            }
        }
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

    func refreshMenuState() {
        MenuState.shared.update(
            hasSelection: selectedApp != nil,
            hasCustomIcon: selectedApp.map { store.hasCustomIcon(for: $0.bundleIdentifier) } ?? false
        )
    }
}