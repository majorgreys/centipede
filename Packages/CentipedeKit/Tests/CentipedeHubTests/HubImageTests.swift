import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
import RoonKit
@testable import CentipedeHub

final class HubImageTests: XCTestCase {
    private var dir: URL!
    private var fake: FakeRoon!
    private var hub: Hub!

    override func setUp() async throws {
        dir = try HubFixtures.tempDir()
        fake = FakeRoon()
        hub = HubFixtures.makeHub(fake, configDir: dir)
        fake.setConnected()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func test_imageResizedCachedByKeySizeFormat() async throws {
        await fake.setImage(try Self.makeJPEG(width: 480, height: 480, progressive: false))

        let first = try await hub.image(key: "art/1", width: 100, height: 100, format: .jpeg)
        XCTAssertEqual(try Self.pixelSize(first), CGSize(width: 100, height: 100))
        var calls = await fake.imageCalls.count
        XCTAssertEqual(calls, 1)

        // Same key/size/format: served from the disk cache, Roon not asked.
        let second = try await hub.image(key: "art/1", width: 100, height: 100, format: .jpeg)
        XCTAssertEqual(second, first)
        calls = await fake.imageCalls.count
        XCTAssertEqual(calls, 1)
        let cached = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("images").path)
        XCTAssertEqual(cached.count, 1)

        // Different size or format: a new entry.
        let small = try await hub.image(key: "art/1", width: 50, height: nil, format: .jpeg)
        XCTAssertEqual(try Self.pixelSize(small), CGSize(width: 50, height: 50))
        let png = try await hub.image(key: "art/1", width: 100, height: 100, format: .png)
        XCTAssertEqual(try Self.typeIdentifier(png), UTType.png.identifier)
        calls = await fake.imageCalls.count
        XCTAssertEqual(calls, 3)
        let after = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("images").path)
        XCTAssertEqual(after.count, 3)
    }

    func test_sourceScaleFollowsRequestedSize() async throws {
        await fake.setImage(try Self.makeJPEG(width: 480, height: 480, progressive: false))
        _ = try await hub.image(key: "k", width: 100, height: 100, format: .jpeg)
        _ = try await hub.image(key: "k", width: 200, height: nil, format: .jpeg)
        _ = try await hub.image(key: "k", width: nil, height: nil, format: .jpeg)
        let scales = await fake.imageCalls.map(\.scale)
        XCTAssertEqual(scales, [.small, .medium, .large])
    }

    func test_jpegBaselineNotProgressive() async throws {
        let progressive = try Self.makeJPEG(width: 240, height: 240, progressive: true)
        XCTAssertEqual(try Self.isProgressive(progressive), true, "fixture should be progressive")
        await fake.setImage(progressive)

        let out = try await hub.image(key: "p", width: nil, height: nil, format: .jpegBaseline)
        XCTAssertEqual(try Self.typeIdentifier(out), UTType.jpeg.identifier)
        XCTAssertNotEqual(try Self.isProgressive(out), true)
        XCTAssertEqual(try Self.pixelSize(out), CGSize(width: 240, height: 240))
    }

    func test_badSizeIsBadRequest() async throws {
        do {
            _ = try await hub.image(key: "k", width: 0, height: nil, format: .jpeg)
            XCTFail("expected bad_request")
        } catch let e as HubError {
            XCTAssertEqual(e.code, .badRequest)
        }
    }

    // MARK: helpers

    static func makeJPEG(width: Int, height: Int, progressive: Bool) throws -> Data {
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        ctx.setFillColor(red: 0.8, green: 0.2, blue: 0.3, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 0.1, green: 0.6, blue: 0.9, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
        let image = try XCTUnwrap(ctx.makeImage())
        let data = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.9,
            kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: progressive],
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }

    static func source(_ data: Data) throws -> CGImageSource {
        try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    }

    static func pixelSize(_ data: Data) throws -> CGSize {
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(try source(data), 0, nil) as? [CFString: Any])
        let w = try XCTUnwrap(props[kCGImagePropertyPixelWidth] as? Int)
        let h = try XCTUnwrap(props[kCGImagePropertyPixelHeight] as? Int)
        return CGSize(width: w, height: h)
    }

    static func typeIdentifier(_ data: Data) throws -> String? {
        CGImageSourceGetType(try source(data)) as String?
    }

    static func isProgressive(_ data: Data) throws -> Bool? {
        let props = CGImageSourceCopyPropertiesAtIndex(try source(data), 0, nil) as? [CFString: Any]
        let jfif = props?[kCGImagePropertyJFIFDictionary] as? [CFString: Any]
        return jfif?[kCGImagePropertyJFIFIsProgressive] as? Bool
    }
}
