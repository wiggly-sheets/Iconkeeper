import Foundation
import Testing
@testable import IconkeeperKit

@Suite("PrivilegedHelper")
struct PrivilegedHelperTests {
    @Test("root-owned targets only in allowlist dirs")
    func rootTargetAllowlist() {
        #expect(PrivilegedHelperPolicy.isAllowed(appPath: "/Applications/Foo.app", userOwnsApp: false))
        #expect(PrivilegedHelperPolicy.isAllowed(appPath: "/System/Applications/Safari.app", userOwnsApp: false))
        #expect(PrivilegedHelperPolicy.isAllowed(appPath: "/System/Library/CoreServices/Finder.app", userOwnsApp: false))
        #expect(!PrivilegedHelperPolicy.isAllowed(appPath: "/tmp/Foo.app", userOwnsApp: false))
        #expect(!PrivilegedHelperPolicy.isAllowed(appPath: "/Applications/Foo", userOwnsApp: false))
        #expect(!PrivilegedHelperPolicy.isAllowed(appPath: "/Applications/Foo.app", userOwnsApp: false) == false)
    }

    @Test("user-owned apps allowed anywhere without control chars")
    func userOwnedAllowed() {
        #expect(PrivilegedHelperPolicy.isAllowed(appPath: "/tmp/Foo.app", userOwnsApp: true))
        #expect(!PrivilegedHelperPolicy.isAllowed(appPath: "/tmp/Foo\n.app", userOwnsApp: true))
    }

    @Test("symlinks rejected")
    func symlinkRejected() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ph-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let real = dir.appendingPathComponent("Real.app")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = dir.appendingPathComponent("Link.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        #expect(!PrivilegedHelperPolicy.isAllowed(appPath: link.path, userOwnsApp: true))
    }

    @Test("username validation")
    func usernameValidation() {
        #expect(PrivilegedHelperPolicy.isValidUsername("zeb"))
        #expect(PrivilegedHelperPolicy.isValidUsername("_svc"))
        #expect(!PrivilegedHelperPolicy.isValidUsername("0bad"))
        #expect(!PrivilegedHelperPolicy.isValidUsername("bad name"))
        #expect(!PrivilegedHelperPolicy.isValidUsername(""))
    }

    @Test("pam_tid detection ignores comments")
    func pamTouchIDDetection() {
        #expect(PrivilegedHelperPolicy.pamEnablesTouchID(["auth sufficient pam_tid.so"]))
        #expect(!PrivilegedHelperPolicy.pamEnablesTouchID(["# auth sufficient pam_tid.so"]))
        #expect(PrivilegedHelperPolicy.pamEnablesTouchID(["# comment\nauth optional /x/pam_tid.so"]))
        #expect(!PrivilegedHelperPolicy.pamEnablesTouchID(["auth include sudo_local"]))
    }

    @Test("sha256 hash match and mismatch")
    @MainActor
    func hashMatch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ph2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a")
        let b = dir.appendingPathComponent("b")
        let c = dir.appendingPathComponent("c")
        try Data("iconkeeper".utf8).write(to: a)
        try Data("iconkeeper".utf8).write(to: b)
        try Data("other".utf8).write(to: c)
        #expect(PrivilegedHelperInstaller.hashesMatch(a, b))
        #expect(!PrivilegedHelperInstaller.hashesMatch(a, c))
    }
}
