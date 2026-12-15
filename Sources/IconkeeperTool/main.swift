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

func hasControl(_ s: String) -> Bool {
    s.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f }
}

func validatedAppPath(_ s: String) -> Bool {
    s.hasSuffix(".app") && !hasControl(s) && !s.contains("\"") && !s.contains("\\")
}

func le32(_ data: Data, _ off: Int) -> UInt32 {
    UInt32(data[off]) | (UInt32(data[off + 1]) << 8) | (UInt32(data[off + 2]) << 16) | (UInt32(data[off + 3]) << 24)
}

func validateIsdata(_ url: URL) -> Bool {
    var st = stat()
    guard stat(url.path, &st) == 0, st.st_nlink == 1 else { return false }
    let size = Int(st.st_size)
    guard size >= 48, size <= 64 * 1024 * 1024 else { return false }
    guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
    defer { try? fh.close() }
    guard let header = try? fh.read(upToCount: 48), header.count == 48 else { return false }
    guard le32(header, 0) == 9 else { return false }
    guard Int(le32(header, 4)) + 48 == size else { return false }
    let scale = le32(header, 12)
    return scale == 1 || scale == 2 || scale == 3
}

let args = CommandLine.arguments
guard args.count >= 2 else { exit(64) }

switch args[1] {
case "apply":
    guard args.count == 4 else { exit(64) }
    guard validatedAppPath(args[3]), !hasControl(args[2]) else { exit(1) }
    var imgStat = stat()
    guard stat(args[2], &imgStat) == 0, (imgStat.st_mode & S_IFMT) == S_IFREG else { exit(1) }
    guard let image = NSImage(contentsOfFile: args[2]) else { exit(1) }
    exit(NSWorkspace.shared.setIcon(image, forFile: args[3], options: []) ? 0 : 1)
case "clear":
    guard args.count == 3 else { exit(64) }
    guard validatedAppPath(args[2]) else { exit(1) }
    exit(NSWorkspace.shared.setIcon(nil, forFile: args[2], options: []) ? 0 : 1)
case "install-units":
    guard args.count == 3 else { exit(64) }
    let dir = URL(fileURLWithPath: args[2], isDirectory: true)
    guard let entries = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) else { exit(1) }
    guard !entries.isEmpty else { exit(1) }
    // Prevalidate everything before writing any unit into the root store.
    for src in entries {
        guard isUUIDFileName(src.lastPathComponent) else { exit(1) }
        let vals = try? src.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard vals?.isRegularFile == true, vals?.isSymbolicLink != true else { exit(1) }
        guard validateIsdata(src) else { exit(1) }
    }
    let store = URL(fileURLWithPath: "/Library/Caches/com.apple.iconservices.store", isDirectory: true)
    guard let pw = getpwnam("_iconservices"), let gr = getgrnam("admin") else { exit(1) }
    for src in entries {
        let name = src.lastPathComponent
        let dst = store.appendingPathComponent(name)
        let tmp = store.appendingPathComponent(name + ".tmp-\(getpid())")
        do { try FileManager.default.copyItem(at: src, to: tmp) } catch { exit(1) }
        tmp.path.withCString { chown($0, pw.pointee.pw_uid, gr.pointee.gr_gid); chmod($0, 0o644) }
        let ok = tmp.path.withCString { t in dst.path.withCString { d in rename(t, d) == 0 } }
        guard ok else { exit(1) }
    }
    exit(0)
default:
    exit(64)
}