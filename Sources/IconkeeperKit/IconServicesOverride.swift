import AppKit
import CoreGraphics
import Darwin
import Foundation
import IconServicesBridge

/// Overrides app icons through the private IconServices store index.
/// Works for bundles on the sealed system volume (Safari, Finder), where
/// writing an Icon file is impossible. Fragile across macOS updates.
@MainActor
public enum IconServicesOverride {
    struct Backup: Codable {
        var entries: [Entry]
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
        var key: String { "\(iconDigest)|\(descDigest)|\(min.bitPattern)|\(w.bitPattern)|\(h.bitPattern)|\(scale)" }
    }

    static let templateDescs: Set<String> = [
        "658A1966-93E7-3384-B205-9C02FC2329D4",
        "153442CF-E122-388E-8184-D109DEE67BBE",
        "D2EB4B7A-1417-3A4A-A4E0-A68C5EE018EC",
        "0E9F1465-D40D-34F0-9E65-ACE20C6F10F7",
    ]
    nonisolated static let constantToken: [UInt8] = [UInt8](repeating: 0, count: 16) + [UInt8](repeating: 0xFF, count: 8)
        + uuidBytes("04B370B7-9573-3078-A49C-8AB0C5BEF265")!

    public static func hasOverride(bundleIdentifier: String) -> Bool {
        FileManager.default.fileExists(atPath: backupURL(bundleIdentifier).path)
    }

    public static func apply(imageURL: URL, toAppPath appPath: String, bundleIdentifier: String, privilegedToolPath: String?) -> Bool {
        guard let image = NSImage(contentsOf: imageURL),
              let indexURL = indexURL(),
              let storeDir = storeDirectory(),
              let originalData = try? Data(contentsOf: indexURL) else { return false }
        var idx = IconServicesIndex(data: originalData)
        let records = idx.records()
        let templates = collectTemplates(from: records, storeDir: storeDir)
        guard !templates.isEmpty else { return false }

        let resolved = URL(fileURLWithPath: appPath).resolvingSymlinksInPath().path
        var digests: [String] = []
        for s in [bridgeString(isc_copy_bundle_icon_digest(appPath)),
                  bridgeString(isc_copy_bundle_icon_digest(resolved)),
                  bridgeString(isc_copy_bundle_id_icon_digest(bundleIdentifier))] {
            if let s, !s.isEmpty {
                let up = s.uppercased()
                if !digests.contains(up) { digests.append(up) }
            }
        }
        guard !digests.isEmpty else { return false }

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
        var knownKeys = Set(backup.entries.map { $0.key })
        var failures = 0
        var patched = 0
        var unitCache: [Data: String] = [:]

        func customUnit(forUnitFile unit: String) -> String? {
            guard let header = readHeader(storeDir.appendingPathComponent(unit.uppercased() + ".isdata")) else { return nil }
            let sig = Data(header[12..<48])
            if let cached = unitCache[sig] { return cached }
            guard let unitData = makeUnitData(header: header, image: image) else { return nil }
            let uuidPtr = unitData.withUnsafeBytes { isc_copy_store_unit_uuid($0.baseAddress, $0.count) }
            guard let uuid = bridgeString(uuidPtr)?.uppercased(), !uuid.isEmpty else { return nil }
            let out = tempDir.appendingPathComponent(uuid + ".isdata")
            guard (try? unitData.write(to: out)) != nil else { return nil }
            unitCache[sig] = uuid
            return uuid
        }

        for digest in digests {
            let existing = records.filter { $0.iconDigest == digest && templates[$0.key] != nil }
            let existingKeys = Set(existing.map { $0.key })
            for r in existing {
                guard let newUUID = customUnit(forUnitFile: r.unit) else { failures += 1; continue }
                idx.patchUnit(offset: r.offset, unit: uuidBytes(newUUID)!)
                idx.setActive(offset: r.offset, 1)
                patched += 1
                let entry = Entry(iconDigest: r.iconDigest, descDigest: r.descDigest, min: r.min, w: r.w, h: r.h,
                                  scale: r.scale, originalUnit: r.unit, offset: r.offset, appended: false, originalActive: r.active)
                if !knownKeys.contains(entry.key) { backup.entries.append(entry); knownKeys.insert(entry.key) }
            }
            for (key, raw) in templates.sorted(by: { $0.key < $1.key }) where !existingKeys.contains(key) {
                let templateUnit = uuidString(Array(raw[0x60..<0x70]))
                guard let newUUID = customUnit(forUnitFile: templateUnit) else { failures += 1; continue }
                let newOff = idx.appendRecord(templateRaw: raw, iconDigest: uuidBytes(digest)!, unit: uuidBytes(newUUID)!)
                patched += 1
                let parsed = parseRecord(raw, offset: newOff, recSize: raw.count)
                let entry = Entry(iconDigest: digest, descDigest: parsed.descDigest, min: parsed.min, w: parsed.w, h: parsed.h,
                                  scale: parsed.scale, originalUnit: templateUnit, offset: newOff, appended: true, originalActive: 1)
                if !knownKeys.contains(entry.key) { backup.entries.append(entry); knownKeys.insert(entry.key) }
            }
        }

        guard failures == 0, patched > 0 else { return false }
        guard installUnits(tempDir, privilegedToolPath: privilegedToolPath) else { return false }
        guard let backupData = try? JSONEncoder().encode(backup) else { return false }
        let bURL = backupURL(bundleIdentifier)
        try? FileManager.default.createDirectory(at: bURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Re-read the index header right before swapping it in: refuse to
        // overwrite changes made since we first read it (e.g. while the
        // administrator prompt was open).
        guard let fresh = try? Data(contentsOf: indexURL),
              fresh.count >= 20, originalData.count >= 20,
              fresh[0..<20].elementsEqual(originalData[0..<20]) else { return false }

        killIconServicesAgent()
        guard writeIndex(idx, to: indexURL) else {
            restartIconServicesAgent()
            return false
        }
        guard (try? backupData.write(to: bURL, options: .atomic)) != nil else {
            restartIconServicesAgent()
            return false
        }
        restartIconServicesAgent()
        return true
    }

    public static func restore(bundleIdentifier: String, privilegedToolPath: String?) -> Bool {
        let bURL = backupURL(bundleIdentifier)
        guard let backupData = try? Data(contentsOf: bURL),
              let backup = try? JSONDecoder().decode(Backup.self, from: backupData),
              !backup.entries.isEmpty,
              let indexURL = indexURL(),
              let originalData = try? Data(contentsOf: indexURL) else { return false }
        var idx = IconServicesIndex(data: originalData)
        let records = idx.records()
        // Match every entry first (offset, then digest/size key). If any entry
        // is missing, refuse: a partial restore would corrupt the backup state.
        var matched: [(Entry, IconServicesRecord)] = []
        for e in backup.entries {
            let byOffset = records.first { r in
                r.offset == e.offset && r.iconDigest == e.iconDigest && r.descDigest == e.descDigest
                    && r.min == e.min && r.w == e.w && r.h == e.h && r.scale == e.scale
            }
            let byKey = records.first { r in
                r.iconDigest == e.iconDigest && r.descDigest == e.descDigest && r.min == e.min && r.w == e.w && r.h == e.h && r.scale == e.scale
            }
            guard let r = byOffset ?? byKey else { return false }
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

    static func makeUnitData(header: [UInt8], image: NSImage) -> Data? {
        guard let ver = header.loadU32(0), ver == 9,
              let scaleBits = header.loadU32(12),
              let wPts = header.loadFloat(16), let hPts = header.loadFloat(20),
              let flags = header.loadU32(40), let ratio = header.loadU32(44) else { return nil }
        guard wPts.isFinite, hPts.isFinite, wPts > 0, wPts <= 4096, hPts > 0, hPts <= 4096,
              [1, 2, 3].contains(scaleBits) else { return nil }
        let scale = Float(scaleBits)
        let pxW = Int((wPts * scale).rounded())
        let pxH = Int((hPts * scale).rounded())
        guard pxW > 0, pxH > 0, pxW <= 8192, pxH <= 8192, pxW * pxH <= 16_777_216,
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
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
        let helper = "/usr/local/lib/iconkeeper/iconkeeper-helper.sh"
        if FileManager.default.isExecutableFile(atPath: helper), runSudo([helper, "install-units", dir.path]) { return true }
        guard let privilegedToolPath else { return false }
        let command = [privilegedToolPath, "install-units", dir.path].map(shellQuote).joined(separator: " ")
        guard let quoted = PrivilegedHelperPolicy.appleScriptQuoted(command) else { return false }
        let script = "do shell script " + quoted + " with administrator privileges"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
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

    nonisolated static func parseRecord(_ raw: [UInt8], offset: UInt32, recSize: Int) -> IconServicesRecord {
        IconServicesRecord(offset: offset, recSize: recSize,
            iconDigest: uuidString(Array(raw[0x08..<0x18])),
            active: raw.loadU32(0x20) ?? 0,
            min: raw.loadDouble(0x34) ?? 0, w: raw.loadDouble(0x3c) ?? 0, h: raw.loadDouble(0x44) ?? 0,
            scale: raw.loadU32(0x4c) ?? 0,
            descDigest: uuidString(Array(raw[0x50..<0x60])),
            unit: uuidString(Array(raw[0x60..<0x70])), raw: raw)
    }

    static func collectTemplates(from records: [IconServicesRecord], storeDir: URL) -> [String: [UInt8]] {
        var out: [String: [UInt8]] = [:]
        for r in records where templateDescs.contains(r.descDigest) {
            guard out[r.key] == nil else { continue }
            guard FileManager.default.isReadableFile(atPath: storeDir.appendingPathComponent(r.unit.uppercased() + ".isdata").path) else { continue }
            guard r.raw.count == r.recSize else { continue }
            out[r.key] = r.raw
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
    var key: String { "\(descDigest)|\(min.bitPattern)|\(w.bitPattern)|\(h.bitPattern)|\(scale)" }
}

struct IconServicesIndex: Sendable {
    var bytes: [UInt8]
    let headerSize = 20
    init(data: Data) { bytes = Array(data) }

    var count: UInt32 { bytes.loadU32(8) ?? 0 }
    var buckets: UInt32 { bytes.loadU32(12) ?? 0 }
    var heap: UInt32 { bytes.loadU32(16) ?? 0 }
    var recSize: Int { count == 0 ? 0 : Int(heap) / Int(count) }
    var heapBase: Int { headerSize + Int(buckets) * 8 }

    func data() -> Data { Data(bytes) }

    func records() -> [IconServicesRecord] {
        let rs = recSize
        guard rs >= 0x98 else { return [] }
        var out: [IconServicesRecord] = []
        out.reserveCapacity(Int(count))
        for i in 0..<Int(count) {
            let off = i * rs
            let base = heapBase + off
            guard base + rs <= bytes.count else { break }
            let raw = Array(bytes[base..<(base + rs)])
            let r = IconServicesOverride.parseRecord(raw, offset: UInt32(off), recSize: rs)
            out.append(r)
        }
        return out
    }

    mutating func patchUnit(offset: UInt32, unit: [UInt8]) {
        let base = heapBase + Int(offset) + 0x60
        guard unit.count == 16, base + 16 <= bytes.count else { return }
        for i in 0..<16 { bytes[base + i] = unit[i] }
    }

    mutating func setActive(offset: UInt32, _ value: UInt32) {
        writeU32(heapBase + Int(offset) + 0x20, value)
    }

    mutating func appendRecord(templateRaw: [UInt8], iconDigest: [UInt8], unit: [UInt8]) -> UInt32 {
        let rs = recSize > 0 ? recSize : templateRaw.count
        let oldCount = Int(count)
        let newOff = oldCount * rs
        let newBase = heapBase + newOff
        if newBase + rs > bytes.count {
            bytes.append(contentsOf: [UInt8](repeating: 0, count: newBase + rs - bytes.count))
        }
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
        for i in 0..<rs { bytes[newBase + i] = rec[i] }

        writeU32(8, UInt32(oldCount + 1))
        writeU32(16, UInt32(Int(heap) + rs))
        let b = bucketIndex(iconDigest)
        let headOff = Int(buckets) > 0 ? Int(bytes.loadU32(headerSize + b * 8) ?? 0) : 0
        if headOff == 0 {
            writeU32(headerSize + b * 8, UInt32(newOff))
            writeU32(headerSize + b * 8 + 4, UInt32(rs))
        } else {
            var cur = headOff
            var hops = 0
            while hops < 100_000 {
                let next = Int(bytes.loadU32(heapBase + cur + 0x18) ?? 0)
                if next == 0 {
                    writeU32(heapBase + cur + 0x18, UInt32(newOff))
                    writeU32(heapBase + cur + 0x1c, UInt32(rs))
                    break
                }
                cur = next
                hops += 1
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
        guard off + 4 <= bytes.count else { return }
        for i in 0..<4 { bytes[off + i] = p[i] }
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
