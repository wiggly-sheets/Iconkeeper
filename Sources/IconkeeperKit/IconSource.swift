import AppKit
import Foundation

public enum IconSourceError: Error, LocalizedError {
    case unsupported(URL)
    case iconComposerMissing
    case renderFailed(URL)

    public var errorDescription: String? {
        switch self {
        case .unsupported(let url):
            return "Unsupported icon file \(url.lastPathComponent). Use .icns, .png, .jpg, .jpeg, .tiff, .gif, .heic, .webp, or an Icon Composer .icon package."
        case .iconComposerMissing:
            return "Icon Composer (ictool) not found. Install Xcode to use .icon packages."
        case .renderFailed(let url):
            return "Could not render \(url.lastPathComponent) with Icon Composer."
        }
    }
}

/// Prepares a user-picked icon source for applying and storing.
/// Raster formats load directly; .icon packages are rendered to PNG via ictool.
public enum IconSource {
    public static let rasterExtensions: Set<String> = ["icns", "png", "jpg", "jpeg", "tiff", "tif", "gif", "heic", "webp"]

    public static func prepare(at source: URL) throws -> URL {
        let ext = source.pathExtension.lowercased()
        if ext == "icon" {
            return try renderIconPackage(source)
        }
        guard rasterExtensions.contains(ext), NSImage(contentsOf: source) != nil else {
            throw IconSourceError.unsupported(source)
        }
        return source
    }

    public static func renderIconPackage(_ package: URL) throws -> URL {
        guard FileManager.default.fileExists(atPath: package.path),
              let ictool = iconComposerTool() else {
            throw FileManager.default.fileExists(atPath: package.path) ? IconSourceError.iconComposerMissing : IconSourceError.unsupported(package)
        }
        let output = FileManager.default.temporaryDirectory
            .appending(path: "iconkeeper-icon-\(UUID().uuidString).png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ictool)
        process.arguments = [package.path, "--export-image", "--output-file", output.path,
                             "--platform", "macOS", "--rendition", "Default",
                             "--width", "256", "--height", "256", "--scale", "2"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw IconSourceError.renderFailed(package)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              FileManager.default.fileExists(atPath: output.path),
              NSImage(contentsOf: output) != nil else {
            throw IconSourceError.renderFailed(package)
        }
        return output
    }

    public static func iconComposerTool() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        process.arguments = ["-p"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let developerPath = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let candidates = [
            developerPath + "/../Applications/Icon Composer.app/Contents/Executables/ictool",
            "/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool",
        ]
        for candidate in candidates {
            let standardized = (candidate as NSString).standardizingPath
            if FileManager.default.isExecutableFile(atPath: standardized) {
                return standardized
            }
        }
        return nil
    }
}
