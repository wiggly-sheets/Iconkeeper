import CoreGraphics
import Foundation
import Testing
@testable import IconkeeperKit

struct IconServicesOverrideTests {
    @Test func indexPatchAndAppend() throws {
        let digestA = "7580EAE9-EB17-0885-19CF-CFC57E38D0AB"
        let digestB = "85CEAB70-F879-326D-A922-7315C612079A"
        let digestC = "086F84A0-9DD8-0B65-1DE0-A2757BB70B3D"
        let desc = "658A1966-93E7-3384-B205-9C02FC2329D4"
        let unit1 = "FCB4127D-B9BD-3E95-9CF9-806E00816F0E"
        let unit2 = "37E453E6-4017-3150-95EC-084856327ABA"
        let buckets = 4, rs = 172
        var bytes = [UInt8](repeating: 0, count: 20 + buckets * 8 + rs)
        func putU32(_ off: Int, _ v: UInt32) {
            let p = withUnsafeBytes(of: v.littleEndian) { Array($0) }
            for i in 0..<4 { bytes[off + i] = p[i] }
        }
        putU32(0, 11); putU32(4, 1); putU32(8, 1); putU32(12, UInt32(buckets)); putU32(16, UInt32(rs))
        let base = 20 + buckets * 8
        putU32(base + 0x00, 0); putU32(base + 0x04, UInt32(rs))
        let aBytes = IconServicesOverride.uuidBytes(digestA)!
        for i in 0..<16 { bytes[base + 0x08 + i] = aBytes[i]; bytes[base + 0x24 + i] = aBytes[i] }
        putU32(base + 0x20, 1)
        let dBytes = IconServicesOverride.uuidBytes(desc)!
        for i in 0..<16 { bytes[base + 0x50 + i] = dBytes[i] }
        let u1Bytes = IconServicesOverride.uuidBytes(unit1)!
        for i in 0..<16 { bytes[base + 0x60 + i] = u1Bytes[i] }

        var index = IconServicesIndex(data: Data(bytes))
        #expect(index.records().count == 1)
        #expect(index.records()[0].iconDigest == digestA)

        let unitB = IconServicesOverride.uuidBytes(unit2)!
        index.patchUnit(offset: 0, unit: unitB)
        #expect(index.records()[0].unit == unit2)

        let template = index.records()[0].raw
        let cBytes = IconServicesOverride.uuidBytes(digestC)!
        let off = index.appendRecord(templateRaw: template, iconDigest: cBytes, unit: unitB)
        #expect(off == UInt32(rs))
        #expect(index.count == 2)
        let records = index.records()
        #expect(records.count == 2)
        #expect(records[1].iconDigest == digestC)
        #expect(records[1].unit == unit2)
        #expect(records[1].active == 1)
        #expect(records[1].key == records[0].key)
        #expect(IconServicesOverride.uuidString(cBytes) == digestC)

        index.setActive(offset: off, 0)
        #expect(index.records()[1].active == 0)
        _ = digestB
    }

    @Test func appearanceDescriptorParsing() {
        let lines = [
            "658a1966-93e7-3384-b205-9c02fc2329d4\t2\t0\t0",
            "913D0498-D631-39DE-9FE1-33A0FE95462A\t2\t1\t0",
            "bad line",
            "913D0498-D631-39DE-9FE1-33A0FE95462A\t2\t1\t0",
        ].joined(separator: "\n")
        let parsed = IconServicesOverride.parseAppearanceDescriptorLines(lines)
        #expect(parsed.count == 2)
        #expect(parsed[0].digest == "658A1966-93E7-3384-B205-9C02FC2329D4")
        #expect(parsed[0].scale == 2)
        #expect(parsed[0].kind == 0)
        #expect(parsed[1].kind == 1)
    }

    @Test @MainActor func appearanceDescriptorsAvailable() {
        let parsed = IconServicesOverride.appearanceDescriptors()
        #expect(parsed.count > 4)
        #expect(Set(parsed.map(\.digest)).count == parsed.count)
        #expect(parsed.contains { $0.digest == "658A1966-93E7-3384-B205-9C02FC2329D4" && $0.scale == 2 && $0.kind == 0 })
        #expect(parsed.contains { $0.kind == 3 })
    }

    @Test func appendIntoBucketStartingAtOffsetZero() {
        let digestA = "7580EAE9-EB17-0885-19CF-CFC57E38D0AB"
        let desc = "658A1966-93E7-3384-B205-9C02FC2329D4"
        let unit = "FCB4127D-B9BD-3E95-9CF9-806E00816F0E"
        let buckets = 4, rs = 172
        var bytes = [UInt8](repeating: 0, count: 20 + buckets * 8 + rs)
        func putU32(_ off: Int, _ v: UInt32) {
            let p = withUnsafeBytes(of: v.littleEndian) { Array($0) }
            for i in 0..<4 { bytes[off + i] = p[i] }
        }
        putU32(0, 11); putU32(4, 1); putU32(8, 1); putU32(12, UInt32(buckets)); putU32(16, UInt32(rs))
        let base = 20 + buckets * 8
        putU32(base + 0x00, 0); putU32(base + 0x04, UInt32(rs))
        let aBytes = IconServicesOverride.uuidBytes(digestA)!
        for i in 0..<16 { bytes[base + 0x08 + i] = aBytes[i]; bytes[base + 0x24 + i] = aBytes[i] }
        putU32(base + 0x20, 1)
        let dBytes = IconServicesOverride.uuidBytes(desc)!
        for i in 0..<16 { bytes[base + 0x50 + i] = dBytes[i] }
        let uBytes = IconServicesOverride.uuidBytes(unit)!
        for i in 0..<16 { bytes[base + 0x60 + i] = uBytes[i] }
        var index = IconServicesIndex(data: Data(bytes))
        let bucket = index.bucketIndex(aBytes)
        let head = 20 + bucket * 8
        putU32(head, 0); putU32(head + 4, UInt32(rs))
        index.bytes = bytes
        let template = index.records()[0].raw
        let off = index.appendRecord(templateRaw: template, iconDigest: aBytes, unit: uBytes)
        #expect(off == UInt32(rs))
        let records = index.records()
        #expect(records.count == 2)
        #expect(records[0].raw.loadU32(0x18) == off)
        #expect(index.count == 2)
    }

    private func makeIndex(digest: String, desc: String, unit: String, active: UInt32) -> Data {
        let buckets = 4, rs = 172
        var bytes = [UInt8](repeating: 0, count: 20 + buckets * 8 + rs)
        func putU32(_ off: Int, _ v: UInt32) {
            let p = withUnsafeBytes(of: v.littleEndian) { Array($0) }
            for i in 0..<4 { bytes[off + i] = p[i] }
        }
        putU32(0, 11); putU32(4, 1); putU32(8, 1); putU32(12, UInt32(buckets)); putU32(16, UInt32(rs))
        let base = 20 + buckets * 8
        putU32(base + 0x00, 0); putU32(base + 0x04, UInt32(rs))
        let d = IconServicesOverride.uuidBytes(digest)!
        for i in 0..<16 { bytes[base + 0x08 + i] = d[i]; bytes[base + 0x24 + i] = d[i] }
        putU32(base + 0x20, active)
        let descBytes = IconServicesOverride.uuidBytes(desc)!
        for i in 0..<16 { bytes[base + 0x50 + i] = descBytes[i] }
        let unitBytes = IconServicesOverride.uuidBytes(unit)!
        for i in 0..<16 { bytes[base + 0x60 + i] = unitBytes[i] }
        return Data(bytes)
    }

    private func sampleEntry(digest: String, desc: String, original: String, applied: String?) -> IconServicesOverride.Entry {
        .init(iconDigest: digest, descDigest: desc, min: 0, w: 0, h: 0, scale: 0,
              originalUnit: original, offset: 0, appended: false, originalActive: 1, appliedUnit: applied)
    }

    @Test func overrideIntactCheckDetectsRevertAndMissingDigest() {
        let digestA = "7580EAE9-EB17-0885-19CF-CFC57E38D0AB"
        let digestB = "85CEAB70-F879-326D-A922-7315C612079A"
        let desc = "658A1966-93E7-3384-B205-9C02FC2329D4"
        let original = "FCB4127D-B9BD-3E95-9CF9-806E00816F0E"
        let applied = "37E453E6-4017-3150-95EC-084856327ABA"
        let entry = sampleEntry(digest: digestA, desc: desc, original: original, applied: applied)
        let backup = IconServicesOverride.Backup(entries: [entry])

        #expect(IconServicesOverride.isOverrideIntact(
            backup: backup,
            indexData: makeIndex(digest: digestA, desc: desc, unit: applied, active: 1),
            digests: [digestA]
        ))
        #expect(!IconServicesOverride.isOverrideIntact(
            backup: backup,
            indexData: makeIndex(digest: digestA, desc: desc, unit: original, active: 1),
            digests: [digestA]
        ))
        #expect(!IconServicesOverride.isOverrideIntact(
            backup: backup,
            indexData: makeIndex(digest: digestA, desc: desc, unit: applied, active: 0),
            digests: [digestA]
        ))
        #expect(!IconServicesOverride.isOverrideIntact(
            backup: backup,
            indexData: makeIndex(digest: digestB, desc: desc, unit: applied, active: 1),
            digests: [digestB]
        ))

        let legacy = sampleEntry(digest: digestA, desc: desc, original: original, applied: nil)
        #expect(IconServicesOverride.isOverrideIntact(
            backup: IconServicesOverride.Backup(entries: [legacy]),
            indexData: makeIndex(digest: digestA, desc: desc, unit: applied, active: 1),
            digests: [digestA]
        ))
    }

    @Test func overrideIntactChecksAppliedAppearance() {
        let digestA = "7580EAE9-EB17-0885-19CF-CFC57E38D0AB"
        let desc = "658A1966-93E7-3384-B205-9C02FC2329D4"
        let original = "FCB4127D-B9BD-3E95-9CF9-806E00816F0E"
        let applied = "37E453E6-4017-3150-95EC-084856327ABA"
        let entry = sampleEntry(digest: digestA, desc: desc, original: original, applied: applied)
        let index = makeIndex(digest: digestA, desc: desc, unit: applied, active: 1)
        let backup = IconServicesOverride.Backup(entries: [entry], appliedAppearance: "dark")
        #expect(IconServicesOverride.isOverrideIntact(backup: backup, indexData: index, digests: [digestA], appearance: .dark))
        #expect(!IconServicesOverride.isOverrideIntact(backup: backup, indexData: index, digests: [digestA], appearance: .light))
        #expect(IconServicesOverride.isOverrideIntact(backup: backup, indexData: index, digests: [digestA]))
        let legacy = IconServicesOverride.Backup(entries: [entry])
        #expect(!IconServicesOverride.isOverrideIntact(backup: legacy, indexData: index, digests: [digestA], appearance: .dark))
    }

    @Test func targetedRecordsScan() {
        let digestA = "7580EAE9-EB17-0885-19CF-CFC57E38D0AB"
        let digestB = "85CEAB70-F879-326D-A922-7315C612079A"
        let desc = "658A1966-93E7-3384-B205-9C02FC2329D4"
        let unit = "FCB4127D-B9BD-3E95-9CF9-806E00816F0E"
        let index = IconServicesIndex(data: makeIndex(digest: digestA, desc: desc, unit: unit, active: 1))
        #expect(index.records(iconDigests: [digestA]).count == 1)
        #expect(index.records(iconDigests: [digestB]).isEmpty)
        #expect(index.records(iconDigests: [], descDigests: [desc]).count == 1)
        #expect(index.records(iconDigests: [], descDigests: [digestB]).isEmpty)
    }

    @Test @MainActor func tintedVariantPreservesTransparency() throws {
        let w = 4
        let ctx = try #require(CGContext(data: nil, width: w, height: w, bitsPerComponent: 8, bytesPerRow: w * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: w))
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 1, y: 1, width: 2, height: 2))
        let source = try #require(ctx.makeImage())
        let tinted = try #require(IconServicesOverride.renderedVariant(source, variant: .init(kind: 3, tintName: 6)))
        var pixels = [UInt8](repeating: 0, count: w * w * 4)
        let out = try #require(CGContext(data: &pixels, width: w, height: w, bitsPerComponent: 8, bytesPerRow: w * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        out.draw(tinted, in: CGRect(x: 0, y: 0, width: w, height: w))
        #expect(pixels[3] == 0)
        let center = (w + 1) * 4
        #expect(pixels[center + 3] > 200)
        #expect(pixels[center + 2] > pixels[center])
    }
}
