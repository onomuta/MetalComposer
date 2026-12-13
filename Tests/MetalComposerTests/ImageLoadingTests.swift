import ImageIO
import Metal
import UniformTypeIdentifiers
import XCTest
@testable import MetalComposerKit

final class ImageLoadingTests: XCTestCase {
    private var resources: RenderResources!
    private var folder: URL!

    override func setUpWithError() throws {
        resources = try RenderResources(device: try XCTUnwrap(MTLCreateSystemDefaultDevice()))
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func writePNG(_ name: String, width: Int) throws -> URL {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: 4))
        let url = folder.appendingPathComponent(name)
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(ctx.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func evaluate(_ patch: ImageImporterPatch, path: String, live: Bool) throws -> MTLTexture? {
        let cb = try XCTUnwrap(resources.queue.makeCommandBuffer())
        var ctx = EvalContext(resources: resources, commandBuffer: cb, time: 0, deltaTime: 0,
                              viewportSize: CGSize(width: 16, height: 16), mouse: .zero, mouseDown: false)
        ctx.loadsInBackground = live
        var inputs: [String: Value] = [:]
        for spec in patch.allInputs { inputs[spec.key] = spec.defaultValue }
        inputs["path"] = .string(path)
        return patch.evaluate(Inputs(values: inputs), ctx)["image"]?.image
    }

    func testLoadsRightAwayOffline() throws {
        let url = try writePNG("a.png", width: 8)
        XCTAssertEqual(try evaluate(ImageImporterPatch(), path: url.path, live: false)?.width, 8)
    }

    func testLoadsInTheBackgroundLiveAndKeepsThePreviousImageMeanwhile() throws {
        let a = try writePNG("a.png", width: 8), b = try writePNG("b.png", width: 12)
        let patch = ImageImporterPatch()
        XCTAssertNil(try evaluate(patch, path: a.path, live: true), "nothing yet: the file is loading")

        func waitFor(_ path: String, width: Int) throws {
            let deadline = Date().addingTimeInterval(10)
            while try evaluate(patch, path: path, live: true)?.width != width, Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
        }
        try waitFor(a.path, width: 8)
        XCTAssertEqual(try evaluate(patch, path: b.path, live: true)?.width, 8, "the old image until the new one is in")
        try waitFor(b.path, width: 12)
        XCTAssertEqual(try evaluate(patch, path: b.path, live: true)?.width, 12)
        XCTAssertNil(patch.statusMessage)
    }

    func testReportsAMissingFileLive() throws {
        let patch = ImageImporterPatch()
        _ = try evaluate(patch, path: folder.appendingPathComponent("missing.png").path, live: true)
        let deadline = Date().addingTimeInterval(10)
        while patch.statusMessage == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertNotNil(patch.statusMessage)
    }
}
