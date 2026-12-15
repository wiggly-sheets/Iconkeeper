import AppKit
import Foundation

// Privileged helper: run via osascript administrator privileges to set/clear
// icons on root-owned bundles (system/App Store apps). Exit 0 = success.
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
default:
    exit(64)
}