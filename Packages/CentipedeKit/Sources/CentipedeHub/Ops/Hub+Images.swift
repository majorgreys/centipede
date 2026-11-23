import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import os
import CentipedeCore
import RoonKit
import UniformTypeIdentifiers

private let log = Logger(subsystem: CentipedeLog.subsystem, category: "hub-images")

// `GET /image/{key}`: album art fetched from the Core, resized and re-encoded
// on request, cached on disk under `configDir/images`.

extension Hub {
    /// Largest width/height a client may ask for.
    static let maxImageDimension = 2048

    /// - `width`/`height` nil: the Core's large (480 px) image at its own size.
    ///   One given: scaled to it, aspect kept. Both: fit inside the box.
    ///   Never upscaled.
    /// - `jpeg` with no size is the Core's bytes as sent; any other request
    ///   is re-encoded. `jpeg-baseline` is always re-encoded non-progressive
    ///   (for decoders that can't do progressive JPEG).
    public func image(key: String, width: Int?, height: Int?, format: ImageFormat) async throws -> Data {
        guard !key.isEmpty else { throw HubError(.badRequest, "image key must not be empty") }
        for d in [width, height].compactMap({ $0 }) where !(1...Self.maxImageDimension).contains(d) {
            throw HubError(.badRequest, "width and height must be 1...\(Self.maxImageDimension)")
        }

        let cacheFile = imagesDir.appendingPathComponent(Self.imageCacheName(key: key, width: width, height: height, format: format))
        if let cached = try? Data(contentsOf: cacheFile) { return cached }

        let scale = Self.sourceScale(width: width, height: height)
        let source = try await upstream { try await roon.image(ImageKey(rawValue: key), scale: scale) }
        guard !source.isEmpty else { throw HubError(.upstreamError, "the Core sent an empty image") }

        let out: Data
        if width == nil, height == nil, format == .jpeg {
            out = source
        } else {
            // CPU work: off the hub actor so other requests aren't held up.
            out = try await Task.detached(priority: .userInitiated) {
                try ImageTranscoder.transcode(source, width: width, height: height, format: format)
            }.value
        }

        do {
            try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
            try out.write(to: cacheFile, options: .atomic)
        } catch {
            log.error("image cache write failed: \(error.localizedDescription, privacy: .public)")
        }
        return out
    }

    /// `<sha256(key)>-<w>x<h>.<format>`, 0 for an absent dimension. Hashing
    /// keeps arbitrary key characters out of file names.
    static func imageCacheName(key: String, width: Int?, height: Int?, format: ImageFormat) -> String {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return "\(digest)-\(width ?? 0)x\(height ?? 0).\(format.rawValue)"
    }

    /// The smallest Core size (120 / 240 / 480) that covers the request.
    static func sourceScale(width: Int?, height: Int?) -> ImageScale {
        let target = max(width ?? 0, height ?? 0)
        switch target {
        case 0: return .large
        case ...120: return .small
        case ...240: return .medium
        default: return .large
        }
    }
}

enum ImageTranscoder {
    static func transcode(_ data: Data, width: Int?, height: Int?, format: ImageFormat) throws -> Data {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let srcW = props[kCGImagePropertyPixelWidth] as? Int,
              let srcH = props[kCGImagePropertyPixelHeight] as? Int,
              srcW > 0, srcH > 0
        else {
            throw HubError(.upstreamError, "the Core sent an image that couldn't be decoded")
        }

        // Fit inside the requested box, keeping aspect; never upscale.
        var factor = 1.0
        if let width { factor = min(factor, Double(width) / Double(srcW)) }
        if let height { factor = min(factor, Double(height) / Double(srcH)) }
        let maxPixel = max(1, Int((Double(max(srcW, srcH)) * factor).rounded()))

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOptions as CFDictionary) else {
            throw HubError(.upstreamError, "couldn't resize the image")
        }

        let type: UTType = (format == .png) ? .png : .jpeg
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else {
            throw HubError(.upstreamError, "couldn't encode the image")
        }
        var destProps: [CFString: Any] = [:]
        if type == .jpeg {
            destProps[kCGImageDestinationLossyCompressionQuality] = 0.85
            destProps[kCGImagePropertyJFIFDictionary] = [kCGImagePropertyJFIFIsProgressive: false]
        }
        CGImageDestinationAddImage(dest, image, destProps as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw HubError(.upstreamError, "couldn't encode the image")
        }
        return out as Data
    }
}
