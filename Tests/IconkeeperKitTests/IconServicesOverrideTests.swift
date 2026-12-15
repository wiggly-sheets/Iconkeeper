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
}
