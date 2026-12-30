import AppKit
import Foundation

@MainActor
public enum IconApplier {
    /// Per-helper memory so a cached icon mismatch cannot reapply in a loop.
    public struct ReapplyState: Sendable {
        var appliedSignatures: [String: String] = [:]
        public init() {}
    }
    public static func apply(imageURL: URL, toAppPath path: String, privilegedToolPath: String? = nil) -> Bool {
        guard let image = NSImage(contentsOf: imageURL) else { return false }
        if NSWorkspace.shared.setIcon(image, forFile: path, options: []) { return true }
        guard privilegedAllowed(path) else { return false }
        if runSudoHelper(args: ["apply", imageURL.path, path]) { return true }
        guard let privilegedToolPath else { return false }
        return runPrivileged(args: ["apply", imageURL.path, path], toolPath: privilegedToolPath)
    }

    public static func clear(appPath path: String, privilegedToolPath: String? = nil) -> Bool {
        if NSWorkspace.shared.setIcon(nil, forFile: path, options: []) { return true }
        guard privilegedAllowed(path) else { return false }
        if runSudoHelper(args: ["clear", path]) { return true }
        guard let privilegedToolPath else { return false }
        return runPrivileged(args: ["clear", path], toolPath: privilegedToolPath)
    }

    /// True for bundles on the sealed system volume (after resolving symlinks
    /// like /Applications/Safari.app). That volume is read-only: even root
    /// cannot write the Icon\r file, SIP setting irrelevant.
    public static func isSealedSystemApp(_ path: String) -> Bool {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return resolved.hasPrefix("/System/")
    }

    /// Runs IconkeeperTool via an admin-password prompt. Used for root-owned
    /// bundles (system/App Store apps), which direct setIcon cannot touch.
    /// Helper reapply stays direct-only so it never prompts in the background.
    /// Runs root-installed helper via scoped NOPASSWD sudoers. No prompt.
    private static func runSudoHelper(args: [String]) -> Bool {
        let helperPath = PrivilegedHelperInstaller.installedHelperPath
        guard FileManager.default.fileExists(atPath: helperPath) else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        process.arguments = ["-n", helperPath] + args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    private static func privilegedAllowed(_ path: String) -> Bool {
        let uid = getuid()
        var userOwns = false
        var st = stat()
        if stat(path, &st) == 0 { userOwns = st.st_uid == uid }
        return PrivilegedHelperPolicy.isAllowed(appPath: path, userOwnsApp: userOwns)
    }

    private static func runPrivileged(args: [String], toolPath: String) -> Bool {
        let command = ([toolPath] + args).map(shellQuote).joined(separator: " ")
        return PrivilegedCommandRunner.run(command)
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func currentIconMatches(storedURL: URL, appPath: String) -> Bool {
        guard let stored = NSImage(contentsOf: storedURL) else { return false }
        let current = NSWorkspace.shared.icon(forFile: appPath)
        return IconComparator()?.matches(current, stored) ?? false
    }

    /// Helper pass: reapply every stored icon whose live icon differs. Returns changed count.
    /// Direct setIcon first, then the scoped sudo helper when installed (no prompt).
    /// Sealed-system apps are excluded: their cache overrides need an admin install
    /// of units, which the background helper must not attempt silently.
    public static func reapplyStoredIcons(store: IconStore, apps: [AppRecord], privilegedToolPath: String? = nil) -> Int {
        var state = ReapplyState()
        return reapplyStoredIcons(store: store, apps: apps, privilegedToolPath: privilegedToolPath, state: &state)
    }

    /// Restarts Dock so running apps refresh their cached Dock tile icon.
    public static func refreshDockIconCache() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        process.arguments = ["Dock"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return }
        process.waitUntilExit()
    }

    public static func reapplyStoredIcons(store: IconStore, apps: [AppRecord], privilegedToolPath: String? = nil, state: inout ReapplyState) -> Int {
        var changed = 0
        let comparator = IconComparator()
        let byBundleId = Dictionary(apps.map { ($0.bundleIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        let appearance = IconAppearance.current
        for bundleId in store.storedBundleIdentifiers() {
            guard let app = byBundleId[bundleId], !isSealedSystemApp(app.path) else { continue }
            let bundleIcon = (app.path as NSString).appendingPathComponent("Icon\r")
            let hasCustomIconFile = FileManager.default.fileExists(atPath: bundleIcon)
            if !store.hasIcon(for: bundleId, appearance: appearance) {
                guard hasCustomIconFile else { continue }
                let signature = bundleSignature(app.path)
                if let signature, state.appliedSignatures[bundleId] == signature { continue }
                guard clear(appPath: app.path, privilegedToolPath: privilegedToolPath) else { continue }
                print("Restoring original icon for \(app.name)")
                changed += 1
                state.appliedSignatures[bundleId] = bundleSignature(app.path)
                continue
            }
            let stored = store.storedURL(for: bundleId, appearance: appearance)
            guard !hasCustomIconFile || !matches(storedURL: stored, appPath: app.path, comparator: comparator) else { continue }
            let signature = bundleSignature(app.path)
            if hasCustomIconFile, let signature, state.appliedSignatures[bundleId] == signature { continue }
            guard apply(imageURL: stored, toAppPath: app.path, privilegedToolPath: privilegedToolPath) else { continue }
            print("Setting custom icon for \(app.name)")
            changed += 1
            state.appliedSignatures[bundleId] = bundleSignature(app.path)
        }
        return changed
    }

    /// Switches apps with a dark variant when the system appearance changes.
    /// Direct and installed sudo helper only; never prompts in the background.
    public static func reapplyVariantIcons(store: IconStore, apps: [AppRecord]) -> Int {
        var failures: [String] = []
        return reapplyVariantIcons(store: store, apps: apps, privilegedToolPath: nil, failures: &failures)
    }

    public static func reapplyVariantIcons(store: IconStore, apps: [AppRecord], privilegedToolPath: String?, failures: inout [String]) -> Int {
        let appearance = IconAppearance.current
        let comparator = IconComparator()
        let byBundleId = Dictionary(apps.map { ($0.bundleIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        var changed = 0
        for bundleId in store.storedBundleIdentifiers() where store.hasDarkIcon(for: bundleId) {
            guard let app = byBundleId[bundleId], !isSealedSystemApp(app.path) else { continue }
            if !store.hasIcon(for: bundleId, appearance: appearance) {
                let bundleIcon = (app.path as NSString).appendingPathComponent("Icon\r")
                guard FileManager.default.fileExists(atPath: bundleIcon) else { continue }
                guard clear(appPath: app.path, privilegedToolPath: privilegedToolPath) else {
                    failures.append(app.name)
                    continue
                }
                print("Restoring original icon for \(app.name)")
                changed += 1
                continue
            }
            let stored = store.storedURL(for: bundleId, appearance: appearance)
            guard !matches(storedURL: stored, appPath: app.path, comparator: comparator) else { continue }
            guard apply(imageURL: stored, toAppPath: app.path, privilegedToolPath: privilegedToolPath) else {
                failures.append(app.name)
                continue
            }
            print("Switching \(appearance.rawValue) icon for \(app.name)")
            changed += 1
        }
        return changed
    }

    private static func matches(storedURL: URL, appPath: String, comparator: IconComparator?) -> Bool {
        guard let stored = NSImage(contentsOf: storedURL) else { return false }
        let current = NSWorkspace.shared.icon(forFile: appPath)
        return comparator?.matches(current, stored) ?? false
    }

    private static func bundleSignature(_ path: String) -> String? {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: path),
              let date = attrs[.modificationDate] as? Date else { return nil }
        let plist = (path as NSString).appendingPathComponent("Contents/Info.plist")
        let plistDate = (try? fm.attributesOfItem(atPath: plist)[.modificationDate] as? Date) ?? .distantPast
        return "\(date.timeIntervalSince1970)|\(plistDate.timeIntervalSince1970)"
    }

}

/// Reuses one 32x32 bitmap while comparing icons in a reapply pass.
private final class IconComparator {
    private let size = NSSize(width: 32, height: 32)
    private let bitmap: NSBitmapImageRep
    private let context: NSGraphicsContext

    init?() {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 32 * 4, bitsPerPixel: 32),
            let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        self.bitmap = bitmap
        self.context = context
    }

    func matches(_ a: NSImage, _ b: NSImage) -> Bool {
        // System re-encodes and resizes set icons, so compare small thumbnails.
        guard let ta = thumbnail(a), let tb = thumbnail(b) else { return false }
        return ta == tb
    }

    /// Raw 32x32 RGBA bytes (cheaper and stabler than TIFF re-encoding).
    private func thumbnail(_ image: NSImage) -> Data? {
        guard let data = bitmap.bitmapData else { return nil }
        bitmap.size = size
        memset(data, 0, 32 * 32 * 4)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return Data(bytes: data, count: 32 * 32 * 4)
    }
}