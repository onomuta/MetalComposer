import Metal
import XCTest
@testable import MetalComposerKit

/// Image patches inside an Iterator run once per pass, but the passes are drawn only after every
/// pass has run: each pass's image has to survive until then.
final class IteratorImageTests: XCTestCase {
    private var resources: RenderResources!

    override func setUpWithError() throws {
        resources = try RenderResources(device: try XCTUnwrap(MTLCreateSystemDefaultDevice()))
    }

    /// Three passes side by side, each showing a Render In Image cleared to red = 0, 0.5, 1
    /// (optionally through a Core Image Color Invert). Returns the red channel of each third.
    private func renderPasses(invert: Bool) throws -> [UInt8] {
        let g = Graph()
        g.put(ClearPatch.self, 0, 0, ["color": .color(SIMD4(0, 0, 0, 1))])
        let iterator = g.put(IteratorPatch.self, 200, 0, ["iterations": .number(3)])
        let c = iterator.contents
        let vars = try XCTUnwrap(c.nodes.first as? IteratorVariablesPatch)
        let color = c.put(RGBColorPatch.self, 200, 0, ["g": .number(0), "b": .number(0)])
        let rii = c.put(RenderInImagePatch.self, 400, 0, ["width": .number(8), "height": .number(8)])
        let scale = c.put(MathPatch.self, 200, 200, ["op": .number(2), "b": .number(1.2)])
        let shift = c.put(MathPatch.self, 400, 200, ["op": .number(1), "b": .number(0.6)])
        let board = c.put(BillboardPatch.self, 600, 0, ["width": .number(0.4)])
        c.link(vars, "position", color, "r")
        c.link(color, "color", rii, "clear")
        c.link(vars, "position", scale, "a")
        c.link(scale, "result", shift, "a")
        c.link(shift, "result", board, "x")
        if invert {
            let filter = c.put(CoreImageFilterPatch.self, 500, 0, ["filter": .number(3)])
            c.link(rii, "image", filter, "image")
            c.link(filter, "image", board, "image")
        } else {
            c.link(rii, "image", board, "image")
        }

        let (w, h) = (96, 32)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderResources.pixelFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        let target = try XCTUnwrap(resources.device.makeTexture(descriptor: desc))
        let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderResources.depthFormat, width: w, height: h, mipmapped: false)
        dd.usage = [.renderTarget]
        dd.storageMode = .private
        let cb = try XCTUnwrap(resources.queue.makeCommandBuffer())
        let ctx = EvalContext(resources: resources, commandBuffer: cb, time: 0, deltaTime: 0,
                              viewportSize: CGSize(width: w, height: h), mouse: .zero, mouseDown: false)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = resources.device.makeTexture(descriptor: dd)
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        FrameRenderer.encodeFrame(graph: g, context: ctx, pass: pass, targetSize: CGSize(width: w, height: h))
        cb.commit()
        cb.waitUntilCompleted()

        // x = -0.6, 0, 0.6 in composition units.
        return [19, 48, 77].map { x in
            var bgra = [UInt8](repeating: 0, count: 4)
            target.getBytes(&bgra, bytesPerRow: w * 4, from: MTLRegionMake2D(x, h / 2, 1, 1), mipmapLevel: 0)
            return bgra[2]
        }
    }

    func testRenderInImageKeepsEachPassImage() throws {
        let reds = try renderPasses(invert: false)
        XCTAssertLessThan(reds[0], 20, "pass 0 is cleared to black-red 0, not another pass's color: \(reds)")
        XCTAssertEqual(Int(reds[1]), 128, accuracy: 10, "\(reds)")
        XCTAssertGreaterThan(reds[2], 235, "\(reds)")
    }

    func testCoreImageFilterKeepsEachPassImage() throws {
        let reds = try renderPasses(invert: true)
        XCTAssertGreaterThan(reds[0], 235, "inverted red 0: \(reds)")
        XCTAssertEqual(Int(reds[1]), 128, accuracy: 10, "\(reds)")
        XCTAssertLessThan(reds[2], 20, "\(reds)")
    }
}
