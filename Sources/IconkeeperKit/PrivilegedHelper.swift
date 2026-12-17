import CryptoKit
import Foundation
import LocalAuthentication

/// Pure validation policy mirrored by tools/iconkeeper-helper.sh.
public enum PrivilegedHelperPolicy {
    public static let rootTargetDirs: Set<String> = [
        "/Applications",
        "/System/Applications",
        "/System/Applications/Utilities",
        "/System/Library/CoreServices",
    ]

    /// Escapes a shell command for embedding in an AppleScript double-quoted string.
    /// Returns nil when the command contains control characters.
    public static func appleScriptQuoted(_ command: String) -> String? {
        if command.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) { return nil }
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"" + escaped + "\""
    }

    public static func isAllowed(appPath: String, userOwnsApp: Bool) -> Bool {
        if appPath.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) { return false }
        if appPath.contains("\"") || appPath.contains("\\") { return false }
        guard appPath.hasSuffix(".app") else { return false }
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: appPath)) != nil { return false }
        if userOwnsApp { return true }
        return rootTargetDirs.contains(URL(fileURLWithPath: appPath).deletingLastPathComponent().path)
    }

    public static func isValidUsername(_ name: String) -> Bool {
        guard let first = name.first, first.isLetter || first == "_" else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
    }

    public static func pamEnablesTouchID(_ contents: [String]) -> Bool {
        for text in contents {
            for line in text.split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("#") { continue }
                if trimmed.contains("pam_tid.so") { return true }
            }
        }
        return false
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
        let owner = (try? FileManager.default.attributesOfItem(atPath: installDir))?[.ownerAccountName] as? String
        guard owner == "root" else { return false }
        return hashesMatch(bundledTool, URL(fileURLWithPath: installedToolPath))
            && hashesMatch(bundledHelper, URL(fileURLWithPath: installedHelperPath))
    }

    public static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: installedHelperPath)
    }

    /// Removes the installed helper, sudoers rule, and install directory (Touch ID or one admin prompt).
    public static func remove() -> Bool {
        let command = "rm -f /etc/sudoers.d/iconkeeper && rm -rf \(installDir)"
        return PrivilegedCommandRunner.run(command) && !FileManager.default.fileExists(atPath: installDir)
    }

    /// One admin prompt installs root-owned tool + helper and a scoped
    /// NOPASSWD sudoers rule for the current user only.
    public static func install(bundledTool: String, bundledHelper: String) -> Bool {
        let user = NSUserName()
        guard PrivilegedHelperPolicy.isValidUsername(user) else { return false }
        let sudoersLine = "\(user) ALL=(root) NOPASSWD: \(installedHelperPath) *"
        let steps = [
            "install -d -m 755 \(installDir)",
            "chown root:wheel \(installDir)",
            "install -m 755 \(shellQuote(bundledTool)) \(installedToolPath)",
            "install -m 755 \(shellQuote(bundledHelper)) \(installedHelperPath)",
            "chown root:wheel \(installedToolPath) \(installedHelperPath)",
            "tmp=$(mktemp /tmp/iconkeeper-sudoers.XXXXXX)",
            "printf '%s\\n' \(shellQuote(sudoersLine)) > \"$tmp\"",
            "visudo -cf \"$tmp\"",
            "install -m 440 \"$tmp\" /etc/sudoers.d/iconkeeper",
            "rm -f \"$tmp\"",
        ]
        let command = steps.joined(separator: " && ")
        guard PrivilegedCommandRunner.run(command) else { return false }
        return isVerified(bundledTool: URL(fileURLWithPath: bundledTool), bundledHelper: URL(fileURLWithPath: bundledHelper))
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Runs a shell command as root. Prefers sudo's Touch ID PAM prompt when the
/// user has pam_tid configured, otherwise falls back to AppleScript's admin prompt.
@MainActor
public enum PrivilegedCommandRunner {
    public static func run(_ command: String) -> Bool {
        guard let direct = PrivilegedHelperPolicy.appleScriptQuoted(command) else { return false }
        if canUseTouchID {
            let sudoCommand = "sudo /bin/bash -c " + shellQuote(command)
            if let quoted = PrivilegedHelperPolicy.appleScriptQuoted(sudoCommand),
               runAppleScript("do shell script " + quoted) {
                return true
            }
        }
        return runAppleScript("do shell script " + direct + " with administrator privileges")
    }

    public static var canUseTouchID: Bool {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return false }
        let files = ["/etc/pam.d/sudo_local", "/etc/pam.d/sudo"]
        let contents = files.compactMap { try? String(contentsOfFile: $0, encoding: .utf8) }
        return PrivilegedHelperPolicy.pamEnablesTouchID(contents)
    }

    private static func runAppleScript(_ script: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
