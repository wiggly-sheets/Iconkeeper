import AppKit
import Foundation
import UniformTypeIdentifiers

public enum IconExportFormat: String, CaseIterable, Identifiable, Sendable {
    case png, icns, jpeg, tiff

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .png: "PNG"
        case .icns: "ICNS"
        case .jpeg: "JPEG"
        case .tiff: "TIFF"
        }
    }

    public var fileExtension: String {
        switch self {
        case .png: "png"
        case .icns: "icns"
        case .jpeg: "jpg"
        case .tiff: "tiff"
        }
    }

    public var contentType: UTType {
        switch self {
        case .png: .png
        case .icns: .icns
        case .jpeg: .jpeg
        case .tiff: .tiff
        }
    }
}

public enum IconExportError: LocalizedError {
    case renderFailed

    public var errorDescription: String? {
        "Could not render the icon for export."
    }
}

public enum IconExporter {
    public static func export(image: NSImage, as format: IconExportFormat, to url: URL) throws {
        let data: Data
        switch format {
        case .png:
            data = try encoded(renderBitmap(image, side: exportSide(for: image), opaque: false), using: .png)
        case .jpeg:
            data = try encoded(renderBitmap(image, side: exportSide(for: image), opaque: true), using: .jpeg)
        case .tiff:
            data = try encoded(renderBitmap(image, side: exportSide(for: image), opaque: false), using: .tiff)
        case .icns:
            data = try icnsData(from: image)
        }
        try data.write(to: url, options: .atomic)
    }

    private static func exportSide(for image: NSImage) -> Int {
        let repSides = image.representations.compactMap { rep -> Int? in
            let w = rep.pixelsWide
            let h = rep.pixelsHigh
            guard w > 0, h > 0 else { return nil }
            return max(w, h)
        }
        let fallback = Int(max(image.size.width, image.size.height).rounded())
        let side = repSides.max() ?? fallback
        return min(max(side, 1), 1024)
    }

    private static func renderBitmap(_ image: NSImage, side: Int, opaque: Bool) throws -> NSBitmapImageRep {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else {
            throw IconExportError.renderFailed
        }
        rep.size = NSSize(width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        if opaque {
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: side, height: side).fill()
        }
        let rect = NSRect(x: 0, y: 0, width: side, height: side)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0,
                   respectFlipped: false, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    private static func encoded(_ rep: NSBitmapImageRep, using fileType: NSBitmapImageRep.FileType) throws -> Data {
        let properties: [NSBitmapImageRep.PropertyKey: Any] = fileType == .jpeg ? [.compressionFactor: 0.92] : [:]
        guard let data = rep.representation(using: fileType, properties: properties) else {
            throw IconExportError.renderFailed
        }
        return data
    }

    private static func icnsData(from image: NSImage) throws -> Data {
        let entries: [(String, Int)] = [
            ("icp4", 16), ("icp5", 32), ("icp6", 64),
            ("ic07", 128), ("ic08", 256), ("ic09", 512), ("ic10", 1024),
        ]
        var body = Data()
        for (type, side) in entries {
            let png = try encoded(renderBitmap(image, side: side, opaque: false), using: .png)
            body.append(contentsOf: type.utf8)
            body.appendBigEndian(UInt32(8 + png.count))
            body.append(png)
        }
        var data = Data()
        data.append(contentsOf: "icns".utf8)
        data.appendBigEndian(UInt32(8 + body.count))
        data.append(body)
        return data
    }
}

private extension Data {
    mutating func appendBigEndian(_ value: UInt32) {
        var big = value.bigEndian
        Swift.withUnsafeBytes(of: &big) { append(contentsOf: $0) }
    }
}
