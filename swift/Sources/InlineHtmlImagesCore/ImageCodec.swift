import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Image file formats the tool can write.
public enum ImageFmt: String, Sendable, CaseIterable {
    case png, jpeg, gif, bmp, tiff

    public var ext: String { self == .jpeg ? "jpg" : rawValue }
    public var mime: String { rawValue }

    var utType: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .gif: .gif
        case .bmp: .bmp
        case .tiff: .tiff
        }
    }

    static func from(typeIdentifier: String?) -> ImageFmt? {
        guard let typeIdentifier, let type = UTType(typeIdentifier) else { return nil }
        return allCases.first { type.conforms(to: $0.utType) }
    }
}

public struct ImageError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

/// A decoded image plus the file format it was read from (nil if unknown).
struct LoadedImage {
    let image: CGImage
    let format: ImageFmt?
}

/// Image helpers built on ImageIO / CoreGraphics (thread safe: no shared state).
///
/// Author: Dennis Lang - https://landenlabs.com/
/// This file is part of InlineHtmlImages, GNU General Public License v3 or later.
enum ImageCodec {
    static func load(url: URL) throws -> LoadedImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw ImageError("Cannot open \(url.path)")
        }
        return try load(source, what: url.path)
    }

    static func load(data: Data) throws -> LoadedImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw ImageError("Cannot read image data")
        }
        return try load(source, what: "image data")
    }

    private static func load(_ source: CGImageSource, what: String) throws -> LoadedImage {
        guard CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ImageError("Unsupported image format: \(what)")
        }
        return LoadedImage(image: image, format: ImageFmt.from(typeIdentifier: CGImageSourceGetType(source) as String?))
    }

    /// Bits per pixel, ex 32 for ARGB.
    static func depth(_ image: CGImage) -> Int { image.bitsPerPixel }

    static func hasAlphaChannel(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
    }

    /// Pixel format description in the same style as the C# version, ex Format32bppArgb.
    static func pixelFormat(_ image: CGImage) -> String {
        let model = image.colorSpace?.model
        let kind = if model == .indexed { "Indexed" }
            else if hasAlphaChannel(image) { "Argb" }
            else if model == .monochrome { "GrayScale" }
            else { "Rgb" }
        return "Format\(image.bitsPerPixel)bpp\(kind)"
    }

    private static func rgbaContext(width: Int, height: Int, opaque: Bool = false) -> CGContext? {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    /// True if any pixel is not fully opaque.
    static func hasTransparentPixel(_ image: CGImage) -> Bool {
        guard hasAlphaChannel(image),
              let ctx = rgbaContext(width: image.width, height: image.height) else { return false }
        ctx.clear(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = ctx.data else { return false }
        let bytesPerRow = ctx.bytesPerRow
        let pixels = data.bindMemory(to: UInt8.self, capacity: bytesPerRow * image.height)
        for y in 0..<image.height {
            let row = pixels + y * bytesPerRow
            for x in 0..<image.width where row[x * 4 + 3] != 255 {
                return true
            }
        }
        return false
    }

    /// Compute image size which fits in max dimensions while keeping aspect ratio.
    static func resizeKeepAspect(width: Int, height: Int, maxWidth: Int, maxHeight: Int) -> (width: Int, height: Int) {
        var w = Double(width)
        var h = Double(height)
        if maxWidth > 0, w > Double(maxWidth) { h *= Double(maxWidth) / w; w = Double(maxWidth) }
        if maxHeight > 0, h > Double(maxHeight) { w *= Double(maxHeight) / h; h = Double(maxHeight) }
        return (max(1, Int(w.rounded())), max(1, Int(h.rounded())))
    }

    /// High quality resize.
    static func resize(_ image: CGImage, width: Int, height: Int) throws -> CGImage {
        guard let ctx = rgbaContext(width: width, height: height) else { throw ImageError("Cannot resize image") }
        ctx.interpolationQuality = .high
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let out = ctx.makeImage() else { throw ImageError("Cannot resize image") }
        return out
    }

    /// Copy onto an opaque white RGB image (JPEG / BMP have no alpha).
    private static func flattened(_ image: CGImage) -> CGImage {
        guard hasAlphaChannel(image) || image.colorSpace?.model == .indexed,
              let ctx = rgbaContext(width: image.width, height: image.height, opaque: true) else { return image }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        return ctx.makeImage() ?? image
    }

    /// Encode image in the given format, or nil if this format can't encode it.
    static func encode(_ image: CGImage, as fmt: ImageFmt) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, fmt.utType.identifier as CFString, 1, nil) else {
            return nil
        }
        var props: [CFString: Any] = [:]
        if fmt == .jpeg { props[kCGImageDestinationLossyCompressionQuality] = 0.75 }
        let toWrite = (fmt == .jpeg || fmt == .bmp) ? flattened(image) : image
        CGImageDestinationAddImage(dest, toWrite, props as CFDictionary)
        guard CGImageDestinationFinalize(dest), data.length > 0 else { return nil }
        return data as Data
    }
}
