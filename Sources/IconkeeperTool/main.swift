import AppKit
import Darwin
import Foundation

// Privileged helper: run via osascript administrator privileges or the scoped
// sudo helper. Exit 0 = success.
func isUUIDFileName(_ name: String) -> Bool {
    guard name.hasSuffix(".isdata") else { return false }
    let base = String(name.dropLast(7))
    guard base.count == 36 else { return false }
    let chars = Array(base)
    for (i, c) in chars.enumerated() {
        if i == 8 || i == 13 || i == 18 || i == 23 {
            guard c == "-" else { return false }
        } else {
            guard c.isHexDigit else { return false }
        }
    }
    return true
}

let args = CommandLine.arguments
guard args.count >= 2 else { exit(64) }

switch args[1] {
case "apply":
    guard args.count == 4 else { exit(64) }
    guard let image = NSImage(contentsOfFile: args[2]) else { exit(1) }
    exit(NSWorkspace.shared.setIcon(image, forFile: args[3], options: []) ? 0 : 1)
case "clear":
    guard args.count == 3 else { exit(64) }
    exit(NSWorkspace.shared.setIcon(nil, forFile: args[2], options: []) ? 0 : 1)
case "install-units":
    guard args.count == 3 else { exit(64) }
    let dir = URL(fileURLWithPath: args[2], isDirectory: true)
    guard let entries = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) else { exit(1) }
    let store = URL(fileURLWithPath: "/Library/Caches/com.apple.iconservices.store", isDirectory: true)
    guard let pw = getpwnam("_iconservices"), let gr = getgrnam("admin") else { exit(1) }
    for src in entries {
        let name = src.lastPathComponent
        guard isUUIDFileName(name) else { exit(1) }
        let vals = try? src.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard vals?.isRegularFile == true, vals?.isSymbolicLink != true else { exit(1) }
        let dst = store.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dst)
        do { try FileManager.default.copyItem(at: src, to: dst) } catch { exit(1) }
        dst.path.withCString { chown($0, pw.pointee.pw_uid, gr.pointee.gr_gid); chmod($0, 0o644) }
    }
    exit(0)
default:
    exit(64)
}
