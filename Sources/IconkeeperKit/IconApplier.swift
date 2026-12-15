import AppKit
import Foundation

@MainActor
public enum IconApplier {
    public static func apply(imageURL: URL, toAppPath path: String) -> Bool {
        guard let image = NSImage(contentsOf: imageURL) else { return false }
        return NSWorkspace.shared.setIcon(image, forFile: path, options: [])
    }

    public static func clear(appPath path: String) -> Bool {
        NSWorkspace.shared.setIcon(nil, forFile: path, options: [])
    }

    public static func currentIconMatches(storedURL: URL, appPath: String) -> Bool {
        guard let stored = NSImage(contentsOf: storedURL) else { return false }
        let current = NSWorkspace.shared.icon(forFile: appPath)
        return imagesEqual(current, stored)
    }

    /// Helper pass: reapply every stored icon whose live icon differs. Returns changed count.
    public static func reapplyStoredIcons(store: IconStore, apps: [AppRecord]) -> Int {
        var changed = 0
        let byBundleId = Dictionary(apps.map { ($0.bundleIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        for bundleId in store.storedBundleIdentifiers() {
            guard let app = byBundleId[bundleId] else { continue }
            let stored = store.storedURL(for: bundleId)
            if !currentIconMatches(storedURL: stored, appPath: app.path),
               apply(imageURL: stored, toAppPath: app.path) {
                print("Setting custom icon for \(app.name)")
                changed += 1
            }
        }
        return changed
    }

    private static func imagesEqual(_ a: NSImage, _ b: NSImage) -> Bool {
        // System re-encodes and resizes set icons, so compare small thumbnails.
        guard let ta = thumbnail(a), let tb = thumbnail(b) else { return false }
        return ta == tb
    }

    private static func thumbnail(_ image: NSImage) -> Data? {
        let size = NSSize(width: 32, height: 32)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.tiffRepresentation
    }
}