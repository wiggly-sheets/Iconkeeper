import CoreGraphics
import CoreImage
import Darwin
import Foundation
import ImageIO
import IconServicesBridge

/// Overrides app icons through the private IconServices store index.
/// Works for bundles on the sealed system volume (Safari, Finder), where
/// writing an Icon file is impossible. Fragile across macOS updates.
public enum IconServicesOverride {
    struct Backup: Codable {
        var entries: [Entry]
        var appliedAppearance: String? = nil
    }
    struct Entry: Codable, Equatable {
        var iconDigest: String
        var descDigest: String
        var min: Double
        var w: Double
        var h: Double
        var scale: UInt32
        var originalUnit: String
        var offset: UInt32
        var appended: Bool
        var originalActive: UInt32
        var appliedUnit: String?
        var key: String { "\(iconDigest)|\(descDigest)|\(min.bitPattern)|\(w.bitPattern)|\(h.bitPattern)|\(scale)" }
    }

    public static let adaptiveAppearanceDefaultsKey = "adaptiveIconAppearance"
    static let templateDescs: Set<String> = [
        "658A1966-93E7-3384-B205-9C02FC2329D4",
        "153442CF-E122-388E-8184-D109DEE67BBE",
        "D2EB4B7A-1417-3A4A-A4E0-A68C5EE018EC",
        "0E9F1465-D40D-34F0-9E65-ACE20C6F10F7",
    ]
    static let baseDescScales: [String: UInt32] = [
        "D2EB4B7A-1417-3A4A-A4E0-A68C5EE018EC": 1,
        "0E9F1465-D40D-34F0-9E65-ACE20C6F10F7": 1,
        "658A1966-93E7-3384-B205-9C02FC2329D4": 2,
        "153442CF-E122-388E-8184-D109DEE67BBE": 2,
    ]
    struct AppearanceDescriptor: Sendable {
        let digest: String
        let scale: UInt32
        let kind: UInt32
        let tintName: UInt32
    }
    struct ImageVariant: Hashable, Sendable {
        let kind: UInt32
        let tintName: UInt32
        static let base = ImageVariant(kind: 0, tintName: 0)
    }
    nonisolated static let constantToken: [UInt8] = [UInt8](repeating: 0, count: 16) + [UInt8](repeating: 0xFF, count: 8)
        + uuidBytes("04B370B7-9573-3078-A49C-8AB0C5BEF265")!

    public static func hasOverride(bundleIdentifier: String) -> Bool {
        FileManager.default.fileExists(atPath: backupURL(bundleIdentifier).path)
    }

    public static func apply(imageURL: URL, toAppPath appPath: String, bundleIdentifier: String, privilegedToolPath: String?, adaptive: Bool = false, manageAgent: Bool = true, appearance: IconAppearance? = nil) -> Bool {
        let lockFD = acquireLock()
        guard lockFD >= 0 else { return false }
        defer { releaseLock(lockFD) }
        guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
              let baseCG = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let indexURL = indexURL(),
              let storeDir = storeDirectory(),
              let originalData = try? Data(contentsOf: indexURL, options: .alwaysMapped) else { return false }
        let digests = iconDigests(appPath: appPath, bundleIdentifier: bundleIdentifier)
        guard !digests.isEmpty else { return false }
        var idx = IconServicesIndex(data: originalData)
        let records = idx.records(iconDigests: Set(digests), descDigests: templateDescs)
        let templates = collectTemplates(from: records, storeDir: storeDir)
        guard !templates.isEmpty else { return false }
        var templateHeaders: [String: [UInt8]] = [:]
        for (geometry, raw) in templates where raw.count >= 48 {
            let unit = uuidString(Array(raw[0x60..<0x70]))
            guard let header = readHeader(storeDir.appendingPathComponent(unit.uppercased() + ".isdata")) else { continue }
            templateHeaders[geometry] = header
            if let wPts = header.loadFloat(16), let hPts = header.loadFloat(20) {
                let derived = geometryKey(min: raw.loadDouble(0x34) ?? 0, w: Double(wPts), h: Double(hPts), scale: raw.loadU32(0x4c) ?? 0)
                if templateHeaders[derived] == nil { templateHeaders[derived] = header }
            }
        }
        let targets = appearanceDescriptors()
        let targetByDigest = Dictionary(targets.map { ($0.digest, $0) }, uniquingKeysWith: { first, _ in first })
        var geometriesByScale: [UInt32: [(String, [UInt8])]] = [:]
        for (key, raw) in templates {
            let scale = raw.loadU32(0x4c) ?? 0
            geometriesByScale[scale, default: []].append((key, raw))
        }
        for scale in geometriesByScale.keys {
            geometriesByScale[scale]?.sort { $0.0 < $1.0 }
        }

        let tempDir = URL(fileURLWithPath: "/private/tmp/iconkeeper-units-\(getuid())-\(UUID().uuidString)", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)) != nil else { return false }
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var backup: Backup
        let backupPath = backupURL(bundleIdentifier)
        if FileManager.default.fileExists(atPath: backupPath.path) {
            guard let data = try? Data(contentsOf: backupPath),
                  let decoded = try? JSONDecoder().decode(Backup.self, from: data) else { return false }
            backup = decoded
        } else {
            backup = Backup(entries: [])
        }
        var entryIndexByKey: [String: Int] = [:]
        for (i, entry) in backup.entries.enumerated() where entryIndexByKey[entry.key] == nil {
            entryIndexByKey[entry.key] = i
        }
        func saveEntry(_ entry: Entry) {
            if let i = entryIndexByKey[entry.key] {
                backup.entries[i].appliedUnit = entry.appliedUnit
            } else {
                entryIndexByKey[entry.key] = backup.entries.count
                backup.entries.append(entry)
            }
        }
        var failures = 0
        var patched = 0
        var unitCache: [String: String] = [:]
        var variantImageCache: [ImageVariant: CGImage] = [:]

        func variantImage(_ variant: ImageVariant) -> CGImage {
            if let cached = variantImageCache[variant] { return cached }
            let image = variant.kind == 0 ? baseCG : (renderedVariant(baseCG, variant: variant) ?? baseCG)
            variantImageCache[variant] = image
            return image
        }

        func variant(for target: AppearanceDescriptor) -> ImageVariant {
            adaptive ? ImageVariant(kind: target.kind, tintName: target.tintName) : .base
        }

        func customUnit(forUnitFile unit: String, variant: ImageVariant, fallbackHeader: [UInt8]? = nil, fallbackKey: String? = nil) -> String? {
            let cacheKey = "\(fallbackKey ?? unit.uppercased())|\(variant.kind)|\(variant.tintName)"
            if let cached = unitCache[cacheKey] { return cached }
            let fileHeader = fallbackHeader ?? readHeader(storeDir.appendingPathComponent(unit.uppercased() + ".isdata"))
            guard let header = fileHeader else { return nil }
            guard let unitData = makeUnitData(header: header, cg: variantImage(variant)) else { return nil }
            let uuidPtr = unitData.withUnsafeBytes { isc_copy_store_unit_uuid($0.baseAddress, $0.count) }
            guard let uuid = bridgeString(uuidPtr)?.uppercased(), !uuid.isEmpty else { return nil }
            let out = tempDir.appendingPathComponent(uuid + ".isdata")
            guard (try? unitData.write(to: out)) != nil else { return nil }
            unitCache[cacheKey] = uuid
            return uuid
        }

        let recordsByDigest = Dictionary(grouping: records, by: { $0.iconDigest })
        for digest in digests {
            let allExisting = recordsByDigest[digest] ?? []
            let existing = allExisting
            let existingKeys = Set(allExisting.map { $0.key })
            for r in existing {
                let variant = targetByDigest[r.descDigest].map(variant(for:)) ?? .base
                let geometry = geometryKey(min: r.min, w: r.w, h: r.h, scale: r.scale)
                guard let newUUID = customUnit(forUnitFile: r.unit, variant: variant,
                                             fallbackHeader: templateHeaders[geometry], fallbackKey: geometry) else { failures += 1; continue }
                idx.patchUnit(offset: r.offset, unit: uuidBytes(newUUID)!)
                idx.setActive(offset: r.offset, 1)
                patched += 1
                let entry = Entry(iconDigest: r.iconDigest, descDigest: r.descDigest, min: r.min, w: r.w, h: r.h,
                                  scale: r.scale, originalUnit: r.unit, offset: r.offset, appended: false,
                                  originalActive: r.active, appliedUnit: newUUID)
                saveEntry(entry)
            }
            for target in targets {
                for (geometry, templateRaw) in geometriesByScale[target.scale] ?? [] {
                    let key = "\(target.digest)|\(geometry)"
                    guard !existingKeys.contains(key) else { continue }
                    var raw = templateRaw
                    guard let descBytes = uuidBytes(target.digest) else { failures += 1; continue }
                    for i in 0..<16 { raw[0x50 + i] = descBytes[i] }
                    let templateUnit = uuidString(Array(templateRaw[0x60..<0x70]))
                    guard let newUUID = customUnit(forUnitFile: templateUnit, variant: variant(for: target)) else { failures += 1; continue }
                    let newOff = idx.appendRecord(templateRaw: raw, iconDigest: uuidBytes(digest)!, unit: uuidBytes(newUUID)!)
                    patched += 1
                    let parsed = parseRecord(raw, offset: newOff, recSize: raw.count)
                    let entry = Entry(iconDigest: digest, descDigest: parsed.descDigest, min: parsed.min, w: parsed.w, h: parsed.h,
                                      scale: parsed.scale, originalUnit: templateUnit, offset: newOff, appended: true,
                                      originalActive: 1, appliedUnit: newUUID)
                    saveEntry(entry)
                }
            }
        }

        guard failures == 0, patched > 0 else { return false }
        guard installUnits(tempDir, privilegedToolPath: privilegedToolPath) else { return false }

        // Re-read the index right before swapping it in: refuse to overwrite
        // any change made since we first read it (e.g. while the admin prompt
        // was open or by another Iconkeeper process).
        guard let fresh = try? Data(contentsOf: indexURL, options: .alwaysMapped), fresh == originalData else { return false }
        backup.appliedAppearance = appearance?.rawValue
        guard let backupData = try? JSONEncoder().encode(backup) else { return false }
        let bURL = backupURL(bundleIdentifier)
        try? FileManager.default.createDirectory(at: bURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let oldBackupData = try? Data(contentsOf: bURL)
        guard (try? backupData.write(to: bURL, options: .atomic)) != nil else { return false }

        if manageAgent { killIconServicesAgent() }
        guard writeIndex(idx, to: indexURL) else {
            if let oldBackupData {
                try? oldBackupData.write(to: bURL, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: bURL)
            }
            if manageAgent { restartIconServicesAgent() }
            return false
        }
        if manageAgent { restartIconServicesAgent() }
        return true
    }

    static func iconDigests(appPath: String, bundleIdentifier: String) -> [String] {
        var paths = [appPath]
        var seenPaths = Set(paths)
        var currentURL = URL(fileURLWithPath: appPath)
        for _ in 0..<8 {
            guard let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: currentURL.path) else { break }
            let nextURL = dest.hasPrefix("/") ? URL(fileURLWithPath: dest) : currentURL.deletingLastPathComponent().appendingPathComponent(dest)
            let nextPath = nextURL.standardizedFileURL.path
            guard seenPaths.insert(nextPath).inserted else { break }
            paths.append(nextPath)
            currentURL = nextURL
        }
        let resolved = URL(fileURLWithPath: appPath).resolvingSymlinksInPath().path
        if seenPaths.insert(resolved).inserted { paths.append(resolved) }
        var digests: [String] = []
        for s in paths.map({ bridgeString(isc_copy_bundle_icon_digest($0)) }) + [bridgeString(isc_copy_bundle_id_icon_digest(bundleIdentifier))] {
            if let s, !s.isEmpty {
                let up = s.uppercased()
                if !digests.contains(up) { digests.append(up) }
            }
        }
        return digests
    }

    /// False when app updates, appearance changes, or an icon cache rebuild dropped or reverted the override.
    public static func isOverrideIntact(appPath: String, bundleIdentifier: String, appearance: IconAppearance? = nil, indexData: Data? = nil) -> Bool {
        let lockFD = acquireLock()
        guard lockFD >= 0 else { return false }
        defer { releaseLock(lockFD) }
        let bURL = backupURL(bundleIdentifier)
        guard let backupData = try? Data(contentsOf: bURL),
              let backup = try? JSONDecoder().decode(Backup.self, from: backupData),
              !backup.entries.isEmpty else { return false }
        let resolvedIndexData: Data
        if let provided = indexData {
            resolvedIndexData = provided
        } else {
            guard let indexURL = indexURL(),
                  let loaded = try? Data(contentsOf: indexURL, options: .alwaysMapped) else { return false }
            resolvedIndexData = loaded
        }
        let digests = iconDigests(appPath: appPath, bundleIdentifier: bundleIdentifier)
        return isOverrideIntact(backup: backup, indexData: resolvedIndexData, digests: digests, appearance: appearance)
    }

    public static func mappedIndexData() -> Data? {
        guard let url = indexURL() else { return nil }
        return try? Data(contentsOf: url, options: .alwaysMapped)
    }

    public static func backupModificationDate(bundleIdentifier: String) -> Date? {
        let url = backupURL(bundleIdentifier)
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    static func isOverrideIntact(backup: Backup, indexData: Data, digests: [String], appearance: IconAppearance? = nil) -> Bool {
        if let appearance, backup.appliedAppearance != appearance.rawValue { return false }
        guard !digests.isEmpty, indexData.count >= 20 else { return false }
        let byKey = Dictionary(backup.entries.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let digestBytes = digests.compactMap { digest -> (bytes: [UInt8], digest: String)? in
            guard let bytes = uuidBytes(digest) else { return nil }
            return (bytes, digest)
        }
        guard digestBytes.count == digests.count else { return false }
        var seen = Set<String>()
        var ok = true
        indexData.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { ok = false; return }
            func u32(_ off: Int) -> UInt32 {
                UInt32(ptr[off]) | (UInt32(ptr[off + 1]) << 8) | (UInt32(ptr[off + 2]) << 16) | (UInt32(ptr[off + 3]) << 24)
            }
            func double(_ off: Int) -> Double {
                var value: UInt64 = 0
                for i in 0..<8 { value |= UInt64(ptr[off + i]) << (8 * UInt64(i)) }
                return Double(bitPattern: value)
            }
            let count = Int(u32(8)), buckets = Int(u32(12)), heap = Int(u32(16))
            let recSize = count == 0 ? 0 : heap / count
            guard recSize >= 0x98 else { ok = false; return }
            let heapBase = 20 + buckets * 8
            for i in 0..<count {
                let off = i * recSize
                let base = heapBase + off
                guard base + recSize <= raw.count else { ok = false; break }
                var matchedDigest: String?
                for candidate in digestBytes {
                    var equal = true
                    for j in 0..<16 where ptr[base + 8 + j] != candidate.bytes[j] {
                        equal = false
                        break
                    }
                    if equal {
                        matchedDigest = candidate.digest
                        break
                    }
                }
                guard let matchedDigest else { continue }
                let active = u32(base + 0x20)
                let minVal = double(base + 0x34)
                let wVal = double(base + 0x3c)
                let hVal = double(base + 0x44)
                let scale = u32(base + 0x4c)
                let descDigest = uuidString(Array(UnsafeBufferPointer(start: ptr + base + 0x50, count: 16)))
                let unit = uuidString(Array(UnsafeBufferPointer(start: ptr + base + 0x60, count: 16))).uppercased()
                let key = "\(matchedDigest)|\(descDigest)|\(minVal.bitPattern)|\(wVal.bitPattern)|\(hVal.bitPattern)|\(scale)"
                guard let entry = byKey[key], active != 0 else { ok = false; break }
                if let applied = entry.appliedUnit {
                    guard unit == applied.uppercased() else { ok = false; break }
                } else {
                    guard unit != entry.originalUnit.uppercased() else { ok = false; break }
                }
                seen.insert(matchedDigest)
            }
        }
        return ok && digests.allSatisfy { seen.contains($0) }
    }

    public static func restore(bundleIdentifier: String, privilegedToolPath: String?) -> Bool {
        let lockFD = acquireLock()
        guard lockFD >= 0 else { return false }
        defer { releaseLock(lockFD) }
        let bURL = backupURL(bundleIdentifier)
        guard let backupData = try? Data(contentsOf: bURL),
              let backup = try? JSONDecoder().decode(Backup.self, from: backupData),
              !backup.entries.isEmpty,
              let indexURL = indexURL(),
              let originalData = try? Data(contentsOf: indexURL, options: .alwaysMapped) else { return false }
        var idx = IconServicesIndex(data: originalData)
        let backupDigests = Set(backup.entries.map(\.iconDigest))
        let records = idx.records(iconDigests: backupDigests)
        // Match offset first, then unique digest/size key. Missing appended
        // entries can be skipped after an interrupted apply; missing existing
        // entries still refuse the restore.
        var matched: [(Entry, IconServicesRecord)] = []
        var byOffset: [UInt32: IconServicesRecord] = [:]
        var byKey: [String: [IconServicesRecord]] = [:]
        for r in records {
            byOffset[r.offset] = r
            byKey[r.matchKey, default: []].append(r)
        }
        for e in backup.entries {
            let r: IconServicesRecord?
            if let candidate = byOffset[e.offset], candidate.matchKey == e.key {
                r = candidate
            } else {
                r = byKey[e.key]?.first
            }
            guard let r else {
                if e.appended { continue }
                return false
            }
            matched.append((e, r))
        }
        for (e, r) in matched {
            if e.appended {
                idx.setActive(offset: r.offset, 0)
            } else {
                if let bytes = uuidBytes(e.originalUnit) { idx.patchUnit(offset: r.offset, unit: bytes) }
                idx.setActive(offset: r.offset, e.originalActive)
            }
        }
        killIconServicesAgent()
        guard writeIndex(idx, to: indexURL) else {
            restartIconServicesAgent()
            return false
        }
        restartIconServicesAgent()
        try? FileManager.default.removeItem(at: bURL)
        return true
    }

    /// Writes the index with mode 0600 in place before the rename swap.
    static func writeIndex(_ idx: IconServicesIndex, to url: URL) -> Bool {
        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent("store.index.iconkeeper-tmp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard (try? idx.data().write(to: tmp, options: .atomic)) != nil else { return false }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
        do {
            _ = try FileManager.default.replaceItem(at: url, withItemAt: tmp, backupItemName: nil, options: [], resultingItemURL: nil)
        } catch {
            return false
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return true
    }

    // MARK: - Paths and bridge

    static func indexURL() -> URL? {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let n = confstr(_CS_DARWIN_USER_CACHE_DIR, &buf, buf.count)
        guard n > 0 else { return nil }
        let base = String(decoding: buf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let url = URL(fileURLWithPath: base + "com.apple.iconservices/store.index")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func storeDirectory() -> URL? {
        let url = URL(fileURLWithPath: "/Library/Caches/com.apple.iconservices.store", isDirectory: true)
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    static func lockURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("com.zeb.iconkeeper", isDirectory: true)
            .appendingPathComponent("IconServices.lock")
    }

    private final class OverrideLock: @unchecked Sendable {
        private let lock = NSRecursiveLock()
        private var depth = 0
        private var heldFD: Int32 = -1

        func acquire() -> Int32 {
            lock.lock()
            if depth > 0 {
                depth += 1
                return 1
            }
            let url = IconServicesOverride.lockURL()
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let fd = open(url.path, O_CREAT | O_RDWR, 0o600)
            guard fd >= 0 else { lock.unlock(); return -1 }
            if flock(fd, LOCK_EX) != 0 {
                close(fd)
                lock.unlock()
                return -1
            }
            depth = 1
            heldFD = fd
            return fd
        }

        func release(_ fd: Int32) {
            guard depth > 0 else { return }
            depth -= 1
            if depth == 0, heldFD >= 0 {
                flock(heldFD, LOCK_UN)
                close(heldFD)
                heldFD = -1
            }
            lock.unlock()
        }
    }

    private static let processLock = OverrideLock()

    static func acquireLock() -> Int32 {
        processLock.acquire()
    }

    static func releaseLock(_ fd: Int32) {
        processLock.release(fd)
    }

    static func backupURL(_ bundleIdentifier: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let safeID = IconStore.isValidBundleIdentifier(bundleIdentifier) ? bundleIdentifier : "_invalid"
        return base.appendingPathComponent("com.zeb.iconkeeper", isDirectory: true)
            .appendingPathComponent("IconServices Backups", isDirectory: true)
            .appendingPathComponent(safeID + ".json")
    }

    static func bridgeString(_ ptr: UnsafeMutablePointer<CChar>?) -> String? {
        guard let ptr else { return nil }
        defer { isc_free(ptr) }
        return String(cString: ptr)
    }

    static func readHeader(_ url: URL) -> [UInt8]? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 48), data.count >= 48 else { return nil }
        return Array(data[0..<48])
    }

    static func renderedVariant(_ cg: CGImage, variant: ImageVariant) -> CGImage? {
        let w = cg.width, h = cg.height
        switch variant.kind {
        case 1, 2:
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            let rect = CGRect(x: 0, y: 0, width: w, height: h)
            ctx.clear(rect)
            ctx.draw(cg, in: rect)
            if variant.kind == 1 {
                ctx.setBlendMode(.sourceAtop)
                ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.30))
                ctx.fill(rect)
            } else {
                ctx.setBlendMode(.sourceAtop)
                ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.18))
                ctx.fill(rect)
                ctx.setBlendMode(.destinationIn)
                ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.82))
                ctx.fill(rect)
            }
            return ctx.makeImage()
        case 3:
            guard let filter = CIFilter(name: "CIColorMonochrome") else { return cg }
            let ci = CIImage(cgImage: cg)
            let (r, g, b) = tintComponents(variant.tintName)
            filter.setValue(ci, forKey: kCIInputImageKey)
            filter.setValue(CIColor(red: r, green: g, blue: b, alpha: 1), forKey: kCIInputColorKey)
            filter.setValue(1.0, forKey: kCIInputIntensityKey)
            guard let output = filter.outputImage,
                  let result = CIContext().createCGImage(output, from: ci.extent) else { return cg }
            return result
        default:
            return cg
        }
    }

    nonisolated static func tintComponents(_ name: UInt32) -> (CGFloat, CGFloat, CGFloat) {
        switch name {
        case 2: return (0.95, 0.25, 0.25)
        case 3: return (1.0, 0.58, 0.20)
        case 4: return (1.0, 0.84, 0.20)
        case 5: return (0.30, 0.85, 0.35)
        case 6: return (0.25, 0.55, 1.0)
        case 7: return (0.70, 0.40, 1.0)
        case 8: return (1.0, 0.40, 0.70)
        case 9: return (0.55, 0.55, 0.60)
        default: return (0.478431, 1.0, 1.0)
        }
    }

    static func makeUnitData(header: [UInt8], cg: CGImage) -> Data? {
        guard let ver = header.loadU32(0), ver == 9,
              let scaleBits = header.loadU32(12),
              let wPts = header.loadFloat(16), let hPts = header.loadFloat(20),
              let flags = header.loadU32(40), let ratio = header.loadU32(44) else { return nil }
        guard wPts.isFinite, hPts.isFinite, wPts > 0, wPts <= 4096, hPts > 0, hPts <= 4096,
              [1, 2, 3].contains(scaleBits),
              flags == 0x400201 || flags == 0x200000 else { return nil }
        let scale = Float(scaleBits)
        let pxW = Int((wPts * scale).rounded())
        let pxH = Int((hPts * scale).rounded())
        guard pxW > 0, pxH > 0, pxW <= 8192, pxH <= 8192, pxW * pxH <= 16_777_216 else { return nil }
        guard let ctx = CGContext(data: nil, width: pxW, height: pxH, bitsPerComponent: 8, bytesPerRow: pxW * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.clear(CGRect(x: 0, y: 0, width: pxW, height: pxH))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: pxW, height: pxH))
        guard let base = ctx.data else { return nil }
        let p = base.bindMemory(to: UInt8.self, capacity: pxW * pxH * 4)
        let bpp = flags == 0x400201 ? 8 : 4
        var out = Data()
        out.append(contentsOf: packU32(9))
        out.append(contentsOf: packU32(UInt32(pxW * pxH * bpp)))
        out.append(contentsOf: packU32(0))
        out.append(contentsOf: packU32(scaleBits))
        out.append(contentsOf: header[16..<40])
        out.append(contentsOf: packU32(flags))
        out.append(contentsOf: packU32(ratio))
        if bpp == 8 {
            var buf = [UInt16](repeating: 0, count: pxW * pxH * 4)
            for i in 0..<(pxW * pxH * 4) { buf[i] = Float16(Float(p[i]) / 255.0).bitPattern }
            buf.withUnsafeBufferPointer { ptr in
                out.append(UnsafeBufferPointer(start: UnsafeRawPointer(ptr.baseAddress!).assumingMemoryBound(to: UInt8.self), count: buf.count * 2))
            }
        } else {
            out.append(p, count: pxW * pxH * 4)
        }
        return out
    }

    // MARK: - Privileged install and refresh

    static func installUnits(_ dir: URL, privilegedToolPath: String?) -> Bool {
        let helper = PrivilegedHelperInstaller.installedHelperPath
        if FileManager.default.isExecutableFile(atPath: helper), runSudo([helper, "install-units", dir.path]) { return true }
        guard let privilegedToolPath else { return false }
        let command = [privilegedToolPath, "install-units", dir.path].map(shellQuote).joined(separator: " ")
        return PrivilegedCommandRunner.run(command)
    }

    static func runSudo(_ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        p.arguments = ["-n"] + args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func agentPIDs() -> [Int32] {
        let p = Process()
        let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "pid,comm"]
        p.standardOutput = pipe
        try? p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        var pids: [Int32] = []
        for line in text.split(separator: "\n") {
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
            guard parts.count == 2, parts[1].hasSuffix("/iconservicesagent"), let pid = Int32(parts[0]) else { continue }
            pids.append(pid)
        }
        return pids
    }

    public static func suspendIconServicesAgent() { killIconServicesAgent() }
    public static func resumeIconServicesAgent() { restartIconServicesAgent() }

    static func killIconServicesAgent() {
        let pids = agentPIDs()
        for pid in pids { kill(pid, SIGKILL) }
        // Wait until the agent is actually gone before swapping the index.
        for _ in 0..<20 where !pids.isEmpty {
            if agentPIDs().filter({ pids.contains($0) }).isEmpty { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    static func restartIconServicesAgent() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["kickstart", "-k", "gui/\(getuid())/com.apple.iconservices.iconservicesagent"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        let dock = Process()
        dock.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        dock.arguments = ["Dock"]
        dock.standardOutput = FileHandle.nullDevice
        dock.standardError = FileHandle.nullDevice
        try? dock.run()
        dock.waitUntilExit()
    }

    // MARK: - Data helpers

    nonisolated static func packU32(_ v: UInt32) -> [UInt8] {
        let x = v.littleEndian
        return withUnsafeBytes(of: x) { Array($0) }
    }

    nonisolated static func uuidBytes(_ s: String) -> [UInt8]? {
        let hex = s.replacingOccurrences(of: "-", with: "")
        guard hex.count == 32 else { return nil }
        var out: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            guard let b = UInt8(hex[i..<j], radix: 16) else { return nil }
            out.append(b)
            i = j
        }
        return out
    }

    nonisolated static func uuidString(_ bytes: [UInt8]) -> String {
        guard bytes.count == 16 else { return "" }
        let hex: [Character] = Array("0123456789ABCDEF")
        var chars = [Character](repeating: "0", count: 32)
        for i in 0..<16 {
            chars[i * 2] = hex[Int(bytes[i] >> 4)]
            chars[i * 2 + 1] = hex[Int(bytes[i] & 0xF)]
        }
        let h = String(chars)
        let i = h.startIndex
        func sub(_ a: Int, _ b: Int) -> String { String(h[h.index(i, offsetBy: a)..<h.index(i, offsetBy: b)]) }
        return "\(sub(0,8))-\(sub(8,12))-\(sub(12,16))-\(sub(16,20))-\(sub(20,32))"
    }

    nonisolated static func geometryKey(min: Double, w: Double, h: Double, scale: UInt32) -> String {
        "\(min.bitPattern)|\(w.bitPattern)|\(h.bitPattern)|\(scale)"
    }

    nonisolated static func parseRecord(_ raw: [UInt8], offset: UInt32, recSize: Int) -> IconServicesRecord {
        IconServicesRecord(offset: offset, recSize: recSize,
            iconDigest: uuidString(Array(raw[0x08..<0x18])),
            active: raw.loadU32(0x20) ?? 0,
            min: raw.loadDouble(0x34) ?? 0, w: raw.loadDouble(0x3c) ?? 0, h: raw.loadDouble(0x44) ?? 0,
            scale: raw.loadU32(0x4c) ?? 0,
            descDigest: uuidString(Array(raw[0x50..<0x60])),
            unit: uuidString(Array(raw[0x60..<0x70])), raw: raw)
    }

    nonisolated static func parseAppearanceDescriptorLines(_ text: String) -> [AppearanceDescriptor] {
        var out: [AppearanceDescriptor] = []
        var seen = Set<String>()
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t")
            guard parts.count >= 4 else { continue }
            let digest = String(parts[0]).uppercased()
            guard uuidBytes(digest) != nil, seen.insert(digest).inserted,
                  let scale = UInt32(parts[1]), [1, 2].contains(scale),
                  let kind = UInt32(parts[2]), kind <= 3,
                  let tint = UInt32(parts[3]) else { continue }
            out.append(AppearanceDescriptor(digest: digest, scale: scale, kind: kind, tintName: tint))
        }
        return out
    }

    public static func appearanceSignature() -> String {
        bridgeString(isc_copy_appearance_signature()) ?? ""
    }

    /// Includes the system light/dark appearance so normal app icons switch
    /// when macOS changes appearance, not only when icon tint settings change.
    @MainActor public static func monitoredAppearanceSignature() -> String {
        "\(appearanceSignature())|\(IconAppearance.current.rawValue)"
    }

    public static func indexModificationDate() -> Date? {
        guard let url = indexURL() else { return nil }
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    static func appearanceDescriptors() -> [AppearanceDescriptor] {
        let text = bridgeString(isc_copy_appearance_descriptor_digests()) ?? ""
        var out = parseAppearanceDescriptorLines(text)
        let existing = Set(out.map { $0.digest })
        for d in templateDescs where !existing.contains(d) {
            if let scale = baseDescScales[d] {
                out.append(AppearanceDescriptor(digest: d, scale: scale, kind: 0, tintName: 0))
            }
        }
        return out.sorted { $0.digest < $1.digest }
    }

    static func collectTemplates(from records: [IconServicesRecord], storeDir: URL) -> [String: [UInt8]] {
        var out: [String: [UInt8]] = [:]
        for r in records where templateDescs.contains(r.descDigest) {
            let geometry = geometryKey(min: r.min, w: r.w, h: r.h, scale: r.scale)
            guard out[geometry] == nil else { continue }
            guard FileManager.default.isReadableFile(atPath: storeDir.appendingPathComponent(r.unit.uppercased() + ".isdata").path) else { continue }
            guard r.raw.count == r.recSize else { continue }
            out[geometry] = r.raw
        }
        return out
    }
}

struct IconServicesRecord: Sendable {
    let offset: UInt32
    let recSize: Int
    let iconDigest: String
    let active: UInt32
    let min: Double
    let w: Double
    let h: Double
    let scale: UInt32
    let descDigest: String
    let unit: String
    let raw: [UInt8]
    var key: String { "\(descDigest)|\(IconServicesOverride.geometryKey(min: min, w: w, h: h, scale: scale))" }
    var matchKey: String { "\(iconDigest)|\(descDigest)|\(min.bitPattern)|\(w.bitPattern)|\(h.bitPattern)|\(scale)" }
}

struct IconServicesIndex: Sendable {
    private var storage: Data
    var bytes: [UInt8] {
        get { Array(storage) }
        set { storage = Data(newValue) }
    }
    var bucketTails: [Int: UInt32] = [:]
    let headerSize = 20
    init(data: Data) { storage = data }

    var count: UInt32 { storage.loadU32(8) ?? 0 }
    var buckets: UInt32 { storage.loadU32(12) ?? 0 }
    var heap: UInt32 { storage.loadU32(16) ?? 0 }
    var recSize: Int { count == 0 ? 0 : Int(heap) / Int(count) }
    var heapBase: Int { headerSize + Int(buckets) * 8 }

    func data() -> Data { storage }

    func records() -> [IconServicesRecord] {
        let rs = recSize
        guard rs >= 0x98 else { return [] }
        var out: [IconServicesRecord] = []
        out.reserveCapacity(Int(count))
        for i in 0..<Int(count) {
            let off = i * rs
            let base = heapBase + off
            guard base + rs <= storage.count else { break }
            let raw = Array(storage[base..<(base + rs)])
            out.append(IconServicesOverride.parseRecord(raw, offset: UInt32(off), recSize: rs))
        }
        return out
    }

    /// Parses only records whose icon digest or descriptor digest matches, avoiding
    /// materializing the full index's hundreds of megabytes of record copies.
    func records(iconDigests: Set<String>, descDigests: Set<String> = []) -> [IconServicesRecord] {
        let rs = recSize
        guard rs >= 0x98 else { return [] }
        let iconBytes = iconDigests.compactMap { IconServicesOverride.uuidBytes($0) }
        let descBytes = descDigests.compactMap { IconServicesOverride.uuidBytes($0) }
        guard !iconBytes.isEmpty || !descBytes.isEmpty else { return [] }
        var out: [IconServicesRecord] = []
        storage.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for i in 0..<Int(count) {
                let off = i * rs
                let base = heapBase + off
                guard base + rs <= raw.count else { break }
                func matches(_ offset: Int, _ candidates: [[UInt8]]) -> Bool {
                    for candidate in candidates {
                        var equal = true
                        for j in 0..<16 where ptr[base + offset + j] != candidate[j] {
                            equal = false
                            break
                        }
                        if equal { return true }
                    }
                    return false
                }
                guard matches(0x08, iconBytes) || matches(0x50, descBytes) else { continue }
                let rec = Array(UnsafeBufferPointer(start: ptr + base, count: rs))
                out.append(IconServicesOverride.parseRecord(rec, offset: UInt32(off), recSize: rs))
            }
        }
        return out
    }

    mutating func patchUnit(offset: UInt32, unit: [UInt8]) {
        let base = heapBase + Int(offset) + 0x60
        guard unit.count == 16, base + 16 <= storage.count else { return }
        for i in 0..<16 { storage[base + i] = unit[i] }
    }

    mutating func setActive(offset: UInt32, _ value: UInt32) {
        writeU32(heapBase + Int(offset) + 0x20, value)
    }

    mutating func appendRecord(templateRaw: [UInt8], iconDigest: [UInt8], unit: [UInt8]) -> UInt32 {
        let rs = recSize > 0 ? recSize : templateRaw.count
        let oldCount = Int(count)
        let newOff = oldCount * rs
        let newBase = heapBase + newOff
        if newBase + rs > storage.count {
            storage.append(contentsOf: [UInt8](repeating: 0, count: newBase + rs - storage.count))
        }
        let b = bucketIndex(iconDigest)
        var rec = [UInt8](repeating: 0, count: rs)
        for i in 0..<min(rs, templateRaw.count) { rec[i] = templateRaw[i] }
        func put(_ off: Int, _ arr: [UInt8]) { for i in 0..<arr.count where off + i < rs { rec[off + i] = arr[i] } }
        put(0x00, IconServicesOverride.packU32(UInt32(newOff)))
        put(0x04, IconServicesOverride.packU32(UInt32(rs)))
        put(0x08, iconDigest)
        put(0x18, IconServicesOverride.packU32(0))
        put(0x1c, IconServicesOverride.packU32(0))
        put(0x20, IconServicesOverride.packU32(1))
        put(0x24, iconDigest)
        put(0x60, unit)
        put(0x70, IconServicesOverride.constantToken)
        for i in 0..<rs { storage[newBase + i] = rec[i] }

        writeU32(8, UInt32(oldCount + 1))
        writeU32(16, UInt32(Int(heap) + rs))
        if Int(buckets) > 0 {
            let headOff = storage.loadU32(headerSize + b * 8) ?? 0
            let headSize = storage.loadU32(headerSize + b * 8 + 4) ?? 0
            if headOff == 0 && headSize == 0 {
                writeU32(headerSize + b * 8, UInt32(newOff))
                writeU32(headerSize + b * 8 + 4, UInt32(rs))
                bucketTails[b] = UInt32(newOff)
            } else {
                let tailOff: UInt32
                if let cached = bucketTails[b] {
                    tailOff = cached
                } else {
                    var cur = headOff
                    var hops = 0
                    while hops < 200_000 {
                        let next = storage.loadU32(heapBase + Int(cur) + 0x18) ?? 0
                        if next == 0 { break }
                        cur = next
                        hops += 1
                    }
                    tailOff = cur
                }
                writeU32(heapBase + Int(tailOff) + 0x18, UInt32(newOff))
                writeU32(heapBase + Int(tailOff) + 0x1c, UInt32(rs))
                bucketTails[b] = UInt32(newOff)
            }
        }
        return UInt32(newOff)
    }

    func bucketIndex(_ digest: [UInt8]) -> Int {
        guard buckets > 0, digest.count == 16 else { return 0 }
        var lo: UInt64 = 0, hi: UInt64 = 0
        for i in 0..<8 { lo |= UInt64(digest[i]) << (8 * UInt64(i)) }
        for i in 0..<8 { hi |= UInt64(digest[8 + i]) << (8 * UInt64(i)) }
        return Int((lo ^ hi) % UInt64(buckets))
    }

    mutating func writeU32(_ off: Int, _ v: UInt32) {
        let p = withUnsafeBytes(of: v.littleEndian) { Array($0) }
        guard off + 4 <= storage.count else { return }
        for i in 0..<4 { storage[off + i] = p[i] }
    }
}

extension Data {
    func loadU32(_ off: Int) -> UInt32? {
        guard off + 4 <= count else { return nil }
        return UInt32(self[startIndex + off]) | (UInt32(self[startIndex + off + 1]) << 8)
            | (UInt32(self[startIndex + off + 2]) << 16) | (UInt32(self[startIndex + off + 3]) << 24)
    }
}

extension Array where Element == UInt8 {
    func loadU32(_ off: Int) -> UInt32? {
        guard off + 4 <= count else { return nil }
        return UInt32(self[off]) | (UInt32(self[off+1]) << 8) | (UInt32(self[off+2]) << 16) | (UInt32(self[off+3]) << 24)
    }
    func loadFloat(_ off: Int) -> Float? {
        guard let b = loadU32(off) else { return nil }
        return Float(bitPattern: b)
    }
    func loadDouble(_ off: Int) -> Double? {
        guard off + 8 <= count else { return nil }
        var v: UInt64 = 0
        for i in 0..<8 { v |= UInt64(self[off + i]) << (8 * UInt64(i)) }
        return Double(bitPattern: v)
    }
}
