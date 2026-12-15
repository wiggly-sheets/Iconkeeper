import AppKit
import Foundation

public enum WrapperAppError: LocalizedError {
    case iconUnavailable
    case signingFailed

    public var errorDescription: String? {
        switch self {
        case .iconUnavailable: "Could not read an icon image for the wrapper app."
        case .signingFailed: "Could not sign the wrapper app."
        }
    }
}

/// Creates a tiny user-owned wrapper app with a custom icon that opens a real
/// app. Workaround for sealed-system apps (Safari, Finder): pin the wrapper
/// to the Dock in place of the system app tile. The system bundle stays
/// untouched; only the Dock tile look changes.
@MainActor
public enum WrapperAppFactory {
    public static func createWrapper(for app: AppRecord, in directory: URL, iconSourceURL: URL?) throws -> URL {
        let base = app.name.hasSuffix(".app") ? String(app.name.dropLast(4)) : app.name
        let wrapperName = "\(base) Wrapper"
        let destination = directory.appending(path: "\(wrapperName).app")
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        let macOSDir = destination.appending(path: "Contents/MacOS")
        let resourcesDir = destination.appending(path: "Contents/Resources")
        try fm.createDirectory(at: macOSDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: resourcesDir, withIntermediateDirectories: true)

        let targetPath = URL(fileURLWithPath: app.path).resolvingSymlinksInPath().path
        let executableName = "\(base)Wrapper"
        let script = "#!/bin/sh\nexec /usr/bin/open -a " + shellQuote(targetPath) + "\n"
        let executableURL = macOSDir.appending(path: executableName)
        try script.write(to: executableURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executableURL.path)

        let (iconFileName, iconData) = try makeIcon(sourceURL: iconSourceURL, appPath: app.path)
        try iconData.write(to: resourcesDir.appending(path: iconFileName))

        let slug = app.bundleIdentifier.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "." }.map(String.init).joined()
        let info: [String: Any] = [
            "CFBundleExecutable": executableName,
            "CFBundleIdentifier": "com.zeb.iconkeeper.wrapper.\(slug)",
            "CFBundleName": wrapperName,
            "CFBundleDisplayName": wrapperName,
            "CFBundleIconFile": iconFileName,
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0",
            "LSMinimumSystemVersion": "11.0"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plistData.write(to: destination.appending(path: "Contents/Info.plist"))

        let codesign = Process()
        codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        codesign.arguments = ["--force", "--sign", "-", destination.path]
        codesign.standardOutput = FileHandle.nullDevice
        codesign.standardError = FileHandle.nullDevice
        try codesign.run()
        codesign.waitUntilExit()
        guard codesign.terminationStatus == 0 else { throw WrapperAppError.signingFailed }
        return destination
    }

    private static func makeIcon(sourceURL: URL?, appPath: String) throws -> (String, Data) {
        if let sourceURL, sourceURL.pathExtension.lowercased() == "icns" {
            return ("AppIcon.icns", try Data(contentsOf: sourceURL))
        }
        let image: NSImage?
        if let sourceURL {
            image = NSImage(contentsOf: sourceURL)
        } else {
            image = NSWorkspace.shared.icon(forFile: appPath)
        }
        guard let image,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            throw WrapperAppError.iconUnavailable
        }
        return ("AppIcon.png", png)
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
