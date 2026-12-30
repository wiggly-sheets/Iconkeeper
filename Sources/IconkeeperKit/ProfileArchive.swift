import Foundation

public enum ProfileArchiveError: LocalizedError {
    case profileNotFound(String)
    case profileExists(String)
    case invalidArchive
    case unsupportedArchiveVersion(Int)
    case archiveToolFailed(String)

    public var errorDescription: String? {
        switch self {
        case .profileNotFound(let name):
            "Profile \(name) does not exist."
        case .profileExists(let name):
            "A profile named \(name) already exists."
        case .invalidArchive:
            "This file is not a valid Iconkeeper profile backup."
        case .unsupportedArchiveVersion(let version):
            "This profile backup uses unsupported format version \(version)."
        case .archiveToolFailed(let message):
            message.isEmpty ? "Could not create or extract the profile archive." : "Profile archive failed: \(message)"
        }
    }
}

/// Compressed zip backup of one saved profile. Icon files are archived byte-for-byte,
/// so extracting restores the original lossless icon data.
public enum ProfileArchive {
    private static let manifestName = ".iconkeeper-profile.json"
    private static let formatIdentifier = "iconkeeper-profile"
    private static let currentVersion = 3
    private static let supportedVersions: Set<Int> = [1, 2, 3]

    private struct Manifest: Codable {
        var format: String
        var version: Int
        var name: String
        var icons: [String]
        var darkIcons: [String]?
    }

    public static func exportProfile(name: String, from profiles: IconProfileStore, to destination: URL) throws {
        guard let safeName = IconProfileStore.sanitizedName(name),
              try profiles.listProfiles().contains(safeName) else {
            throw ProfileArchiveError.profileNotFound(name)
        }
        let icons = profiles.profileIcons(name: safeName)
        let darkIcons = profiles.profileDarkIcons(name: safeName)
        for icon in icons where !isSafeComponent(icon.bundleIdentifier) {
            throw ProfileArchiveError.invalidArchive
        }
        for icon in darkIcons where !isSafeComponent(icon.bundleIdentifier) {
            throw ProfileArchiveError.invalidArchive
        }

        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appending(path: "iconkeeper-profile-export-\(UUID().uuidString)")
        let staging = tempRoot.appending(path: "contents")
        let zipURL = tempRoot.appending(path: "profile.zip")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }
        for icon in icons {
            try fm.copyItem(
                at: icon.url,
                to: staging.appending(path: icon.bundleIdentifier)
            )
        }
        if !darkIcons.isEmpty {
            let darkStaging = staging.appending(path: ".dark", directoryHint: .isDirectory)
            try fm.createDirectory(at: darkStaging, withIntermediateDirectories: true)
            for icon in darkIcons {
                try fm.copyItem(at: icon.url, to: darkStaging.appending(path: icon.bundleIdentifier))
            }
        }
        let manifest = Manifest(
            format: formatIdentifier,
            version: currentVersion,
            name: safeName,
            icons: icons.map(\.bundleIdentifier),
            darkIcons: darkIcons.map(\.bundleIdentifier)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(to: staging.appending(path: manifestName))

        _ = try run("/usr/bin/ditto", ["-c", "-k", "--norsrc", staging.path, zipURL.path])
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: zipURL, to: destination)
    }

    public static func profileName(in archiveURL: URL) throws -> String {
        let scanned = try inspectArchive(at: archiveURL)
        try? FileManager.default.removeItem(at: scanned.tempRoot)
        return scanned.manifest.name
    }

    public static func importProfile(
        from archiveURL: URL,
        into profiles: IconProfileStore,
        replacingExisting: Bool = false
    ) throws -> String {
        let scanned = try inspectArchive(at: archiveURL)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: scanned.tempRoot) }
        let manifest = scanned.manifest
        guard let name = IconProfileStore.sanitizedName(manifest.name) else {
            throw ProfileArchiveError.invalidArchive
        }
        let destination = profiles.directory.appending(path: name)
        if fm.fileExists(atPath: destination.path), !replacingExisting {
            throw ProfileArchiveError.profileExists(name)
        }

        let staging = profiles.directory.appending(path: name + ".import-\(UUID().uuidString)")
        try fm.createDirectory(at: profiles.directory, withIntermediateDirectories: true)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            for bundleId in manifest.icons {
                try fm.copyItem(
                    at: scanned.contents.appending(path: bundleId),
                    to: staging.appending(path: bundleId)
                )
            }
            let darkIDs = manifest.darkIcons ?? []
            if !darkIDs.isEmpty {
                let darkStaging = staging.appending(path: ".dark", directoryHint: .isDirectory)
                try fm.createDirectory(at: darkStaging, withIntermediateDirectories: true)
                for bundleId in darkIDs {
                    try fm.copyItem(
                        at: scanned.contents.appending(path: ".dark").appending(path: bundleId),
                        to: darkStaging.appending(path: bundleId)
                    )
                }
            }
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: staging, to: destination)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
        return name
    }

    private static func inspectArchive(at archiveURL: URL) throws -> (manifest: Manifest, contents: URL, tempRoot: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: archiveURL.path) else {
            throw ProfileArchiveError.invalidArchive
        }
        let tempRoot = fm.temporaryDirectory.appending(path: "iconkeeper-profile-import-\(UUID().uuidString)")
        let contents = tempRoot.appending(path: "contents")
        try fm.createDirectory(at: contents, withIntermediateDirectories: true)
        do {
            guard let listing = try? run("/usr/bin/unzip", ["-Z1", archiveURL.path]) else {
                throw ProfileArchiveError.invalidArchive
            }
            let entries = listing.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard !entries.isEmpty,
                  entries.allSatisfy({ entry in
                      entry == manifestName || isSafeComponent(entry) || entry == ".dark" || entry == ".dark/"
                          || (entry.hasPrefix(".dark/") && isSafeComponent(String(entry.dropFirst(6))))
                  }) else {
                throw ProfileArchiveError.invalidArchive
            }
            _ = try run("/usr/bin/ditto", ["-x", "-k", archiveURL.path, contents.path])
            let manifestURL = contents.appending(path: manifestName)
            let manifestValues = try? manifestURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard manifestValues?.isRegularFile == true, manifestValues?.isSymbolicLink != true,
                  let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
                  manifest.format == formatIdentifier else {
                throw ProfileArchiveError.invalidArchive
            }
            guard supportedVersions.contains(manifest.version) else {
                throw ProfileArchiveError.unsupportedArchiveVersion(manifest.version)
            }
            let darkIDs = manifest.darkIcons ?? []
            guard IconProfileStore.sanitizedName(manifest.name) != nil,
                  Set(manifest.icons).count == manifest.icons.count,
                  Set(darkIDs).count == darkIDs.count,
                  manifest.version >= 3 || Set(darkIDs).isSubset(of: Set(manifest.icons)) else {
                throw ProfileArchiveError.invalidArchive
            }
            let actualFiles = try fm.contentsOfDirectory(atPath: contents.path)
            let expectedTop = Set(manifest.icons + [manifestName] + (darkIDs.isEmpty ? [] : [".dark"]))
            guard Set(actualFiles) == expectedTop else {
                throw ProfileArchiveError.invalidArchive
            }
            let darkDir = contents.appending(path: ".dark")
            if !darkIDs.isEmpty {
                let darkValues = try? darkDir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard darkValues?.isDirectory == true, darkValues?.isSymbolicLink != true else {
                    throw ProfileArchiveError.invalidArchive
                }
            }
            let actualDark = (try? fm.contentsOfDirectory(atPath: darkDir.path)) ?? []
            guard Set(actualDark) == Set(darkIDs) else {
                throw ProfileArchiveError.invalidArchive
            }
            for bundleId in manifest.icons {
                guard isSafeComponent(bundleId) else { throw ProfileArchiveError.invalidArchive }
                let url = contents.appending(path: bundleId)
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values?.isRegularFile == true, values?.isSymbolicLink != true else {
                    throw ProfileArchiveError.invalidArchive
                }
            }
            for bundleId in darkIDs {
                guard isSafeComponent(bundleId) else { throw ProfileArchiveError.invalidArchive }
                let url = darkDir.appending(path: bundleId)
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values?.isRegularFile == true, values?.isSymbolicLink != true else {
                    throw ProfileArchiveError.invalidArchive
                }
            }
            return (manifest, contents, tempRoot)
        } catch {
            try? fm.removeItem(at: tempRoot)
            throw error
        }
    }

    private static func isSafeComponent(_ value: String) -> Bool {
        guard !value.isEmpty, !value.hasPrefix("."),
              !value.contains("/"), !value.contains("\\") else {
            return false
        }
        return !value.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f })
    }

    @discardableResult
    private static func run(_ executablePath: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let outputData = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(data: outputData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard process.terminationStatus == 0 else {
            throw ProfileArchiveError.archiveToolFailed(output)
        }
        return output
    }
}
