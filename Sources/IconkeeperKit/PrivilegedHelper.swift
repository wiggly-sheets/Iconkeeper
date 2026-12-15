import CryptoKit
import Foundation

/// Pure validation policy mirrored by tools/iconkeeper-helper.sh.
public enum PrivilegedHelperPolicy {
    public static let rootTargetDirs: Set<String> = [
        "/Applications",
        "/System/Applications",
        "/System/Applications/Utilities",
        "/System/Library/CoreServices",
    ]

    public static func isAllowed(appPath: String, userOwnsApp: Bool) -> Bool {
        if appPath.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) { return false }
        guard appPath.hasSuffix(".app") else { return false }
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: appPath)) != nil { return false }
        if userOwnsApp { return true }
        return rootTargetDirs.contains(URL(fileURLWithPath: appPath).deletingLastPathComponent().path)
    }

    public static func isValidUsername(_ name: String) -> Bool {
        guard let first = name.first, first.isLetter || first == "_" else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
    }
}

@MainActor
public enum PrivilegedHelperInstaller {
    public static let installDir = "/usr/local/lib/iconkeeper"
    public static var installedToolPath: String { installDir + "/IconkeeperTool" }
    public static var installedHelperPath: String { installDir + "/iconkeeper-helper.sh" }

    public static func sha256Hex(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func hashesMatch(_ a: URL, _ b: URL) -> Bool {
        guard let ha = sha256Hex(a), let hb = sha256Hex(b) else { return false }
        return ha == hb
    }

    public static func isVerified(bundledTool: URL, bundledHelper: URL) -> Bool {
        hashesMatch(bundledTool, URL(fileURLWithPath: installedToolPath))
            && hashesMatch(bundledHelper, URL(fileURLWithPath: installedHelperPath))
    }

    /// One admin prompt installs root-owned tool + helper and a scoped
    /// NOPASSWD sudoers rule for the current user only.
    public static func install(bundledTool: String, bundledHelper: String) -> Bool {
        let user = NSUserName()
        guard PrivilegedHelperPolicy.isValidUsername(user) else { return false }
        let sudoersLine = "\(user) ALL=(root) NOPASSWD: \(installedHelperPath) *"
        let tmp = "/tmp/.iconkeeper-sudoers.\(ProcessInfo.processInfo.processIdentifier)"
        let steps = [
            "install -d -m 755 \(installDir)",
            "install -m 755 \(shellQuote(bundledTool)) \(installedToolPath)",
            "install -m 755 \(shellQuote(bundledHelper)) \(installedHelperPath)",
            "chown root:wheel \(installedToolPath) \(installedHelperPath)",
            "printf '%s\\n' \(shellQuote(sudoersLine)) > \(tmp)",
            "visudo -cf \(tmp)",
            "install -m 440 \(tmp) /etc/sudoers.d/iconkeeper",
            "rm -f \(tmp)",
        ]
        let command = steps.joined(separator: " && ")
        let script = "do shell script \"" + command + "\" with administrator privileges"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return false }
        return isVerified(bundledTool: URL(fileURLWithPath: bundledTool), bundledHelper: URL(fileURLWithPath: bundledHelper))
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
