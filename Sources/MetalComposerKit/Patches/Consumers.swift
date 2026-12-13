import Foundation
import Metal
import simd

package final class ClearPatch: Patch {
    package override class var typeID: String { "clear" }
    package override class var title: String { "Clear" }
    package override class var category: PatchCategory { .consumer }
    package override class var summary: String { "Fills the whole viewer with a color." }
    package override class var inputSpecs: [PortSpec] { [.color("color", "Color", SIMD4(0, 0, 0, 1))] }

    package override func render(_ i: Inputs, _ ctx: RenderContext) {
        var color = i.color("color")
        let enc = ctx.encoder
        enc.setRenderPipelineState(ctx.resources.clearPipeline)
        enc.setDepthStencilState(ctx.resources.depthReset)
        enc.setFragmentBytes(&color, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }
}

package struct QuadUniforms {
    package var c0, c1, c2, c3: SIMD4<Float> // clip-space corners: bottom-left, bottom-right, top-left, top-right
    package var color: SIMD4<Float>
    package var hasTexture: Int32
}

/// Unit quad corners in the order the triangle strip expects.
package let quadCorners: [SIMD2<Float>] = [SIMD2(-0.5, -0.5), SIMD2(0.5, -0.5), SIMD2(-0.5, 0.5), SIMD2(0.5, 0.5)]

/// Draws a textured or solid quad from four clip-space corners.
package func drawQuad(_ ctx: RenderContext, corners: [SIMD4<Float>], color: SIMD4<Float>, texture: MTLTexture?,
              additive: Bool, depthTest: Bool) {
    let res = ctx.resources
    var u = QuadUniforms(c0: corners[0], c1: corners[1], c2: corners[2], c3: corners[3],
                         color: color, hasTexture: texture == nil ? 0 : 1)
    let enc = ctx.encoder
    enc.setRenderPipelineState(additive ? res.spriteAdd : res.spriteOver)
    enc.setDepthStencilState(depthTest ? res.depthReadWrite : res.depthOff)
    enc.setVertexBytes(&u, length: MemoryLayout<QuadUniforms>.stride, index: 0)
    enc.setFragmentBytes(&u, length: MemoryLayout<QuadUniforms>.stride, index: 0)
    enc.setFragmentTexture(texture ?? res.whiteTexture, index: 0)
    enc.setFragmentSamplerState(res.sampler, index: 0)
    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
}

/// Matches `MeshVertex` in ShaderLibrary (32-byte stride).
package struct MeshVertex {
    package var position: SIMD4<Float>
    package var uv: SIMD2<Float>
}

/// Draws triangles (`vertices`, three per triangle, in model space) with a color and optional image.
package func drawMesh(_ ctx: RenderContext, _ buffer: MTLBuffer, range: Range<Int>, mvp: simd_float4x4,
                      color: SIMD4<Float>, texture: MTLTexture?, additive: Bool, depthTest: Bool) {
    guard !range.isEmpty else { return }
    let res = ctx.resources
    var u = QuadUniforms(c0: .zero, c1: .zero, c2: .zero, c3: .zero, color: color, hasTexture: texture == nil ? 0 : 1)
    var m = mvp
    let enc = ctx.encoder
    enc.setRenderPipelineState(additive ? res.meshAdd : res.meshOver)
    enc.setDepthStencilState(depthTest ? res.depthReadWrite : res.depthOff)
    enc.setVertexBuffer(buffer, offset: 0, index: 1)
    enc.setVertexBytes(&m, length: MemoryLayout<simd_float4x4>.stride, index: 2)
    enc.setFragmentBytes(&u, length: MemoryLayout<QuadUniforms>.stride, index: 0)
    enc.setFragmentTexture(texture ?? res.whiteTexture, index: 0)
    enc.setFragmentSamplerState(res.sampler, index: 0)
    enc.drawPrimitives(type: .triangle, vertexStart: range.lowerBound, vertexCount: range.count)
}

/// Height 0 means "keep the image's aspect ratio" (square without an image).
private func resolvedSize(_ i: Inputs, _ tex: MTLTexture?) -> SIMD2<Float> {
    let w = i.float("width")
    var h = i.float("height")
    if h <= 0 { h = tex.map { w * Float($0.height) / Float(max($0.width, 1)) } ?? w }
    return SIMD2(w, h)
}

/// 2D quad that always faces the viewer. Inside a 3D Transformation only its position moves.
package final class BillboardPatch: Patch {
    package override class var typeID: String { "billboard" }
    package override class var title: String { "Billboard" }
    package override class var category: PatchCategory { .consumer }
    package override class var summary: String { "2D image or solid quad that always faces the viewer. Height 0 keeps the image aspect ratio." }
    package override class var inputSpecs: [PortSpec] {
        [.bool("enable", "Enable", true),
         .position("x", "X Position"), .position("y", "Y Position"),
         .number("width", "Width", 1, 0...2).limited(min: 0), .number("height", "Height (0 = auto)", 0, 0...2).limited(min: 0),
         .angle("rotation", "Rotation (°)"),
         .color("color", "Color"), .image("image", "Image"),
         .menu("blending", "Blending", ["Over", "Add"]),
         .menu("depth", "Depth Test", ["Off", "On"], 0).setting()]
    }

    package override func render(_ i: Inputs, _ ctx: RenderContext) {
        guard i.bool("enable") else { return }
        let tex = i.image("image")
        let size = resolvedSize(i, tex)
        let angle = i.float("rotation") * .pi / 180
        let (s, c) = (sin(angle), cos(angle))
        let center = ctx.modelView * SIMD4(i.float("x"), i.float("y"), 0, 1)
        let proj = ctx.projection
        let corners = quadCorners.map { k -> SIMD4<Float> in
            let p = k * size
            let r = SIMD2(p.x * c - p.y * s, p.x * s + p.y * c)
            return proj * SIMD4(center.x + r.x, center.y + r.y, center.z, 1)
        }
        drawQuad(ctx, corners: corners, color: i.color("color"), texture: tex,
                 additive: i.int("blending") == 1, depthTest: i.int("depth") == 1)
    }
}

/// Quad placed in 3D space with perspective.
package final class SpritePatch: Patch {
    package override class var typeID: String { "sprite" }
    package override class var title: String { "Sprite" }
    package override class var category: PatchCategory { .consumer }
    package override class var summary: String { "Image or solid quad in 3D space (position and rotation on X/Y/Z). Height 0 keeps the image aspect ratio." }
    package override class var inputSpecs: [PortSpec] {
        [.bool("enable", "Enable", true),
         .position("x", "X Position"), .position("y", "Y Position"), .position("z", "Z Position"),
         .angle("rotationX", "X Rotation (°)"), .angle("rotationY", "Y Rotation (°)"),
         // "rotation" keeps files saved before 3D support loading unchanged.
         .angle("rotation", "Z Rotation (°)"),
         .number("width", "Width", 1, 0...2).limited(min: 0), .number("height", "Height (0 = auto)", 1, 0...2).limited(min: 0),
         .color("color", "Color"), .image("image", "Image"),
         .menu("blending", "Blending", ["Over", "Add"]),
         .menu("depth", "Depth Test", ["Off", "On"], 1).setting()]
    }

    package override func render(_ i: Inputs, _ ctx: RenderContext) {
        guard i.bool("enable") else { return }
        let tex = i.image("image")
        let size = resolvedSize(i, tex)
        let local = simd_float4x4.translation(SIMD3(i.float("x"), i.float("y"), i.float("z")))
            * simd_float4x4.rotation(degrees: SIMD3(i.float("rotationX"), i.float("rotationY"), i.float("rotation")))
            * simd_float4x4.scale(SIMD3(size.x, size.y, 1))
        let mvp = ctx.projection * ctx.modelView * local
        let corners = quadCorners.map { mvp * SIMD4($0.x, $0.y, 0, 1) }
        drawQuad(ctx, corners: corners, color: i.color("color"), texture: tex,
                 additive: i.int("blending") == 1, depthTest: i.int("depth") == 1)
    }
}

/// A box in 3D space with a color and an image per face, like Quartz Composer's Cube.
package final class CubePatch: Patch {
    package override class var typeID: String { "cube" }
    package override class var title: String { "Cube" }
    package override class var category: PatchCategory { .consumer }
    package override class var summary: String { "Box in 3D space (position, rotation, size) with a color and an image on each face." }

    /// Faces in port order, each placed on the unit cube: (key, name, transform of a unit quad).
    private static let faces: [(key: String, name: String, transform: simd_float4x4)] = [
        ("front", "Front", .translation(SIMD3(0, 0, 0.5))),
        ("back", "Back", .translation(SIMD3(0, 0, -0.5)) * .rotation(degrees: SIMD3(0, 180, 0))),
        ("left", "Left", .translation(SIMD3(-0.5, 0, 0)) * .rotation(degrees: SIMD3(0, -90, 0))),
        ("right", "Right", .translation(SIMD3(0.5, 0, 0)) * .rotation(degrees: SIMD3(0, 90, 0))),
        ("top", "Top", .translation(SIMD3(0, 0.5, 0)) * .rotation(degrees: SIMD3(-90, 0, 0))),
        ("bottom", "Bottom", .translation(SIMD3(0, -0.5, 0)) * .rotation(degrees: SIMD3(90, 0, 0))),
    ]

    package override class var inputSpecs: [PortSpec] {
        [.bool("enable", "Enable", true),
         .position("x", "X Position"), .position("y", "Y Position"), .position("z", "Z Position"),
         .angle("rotationX", "X Rotation (°)"), .angle("rotationY", "Y Rotation (°)"), .angle("rotationZ", "Z Rotation (°)"),
         .number("width", "Width", 0.5, 0...2).limited(min: 0), .number("height", "Height", 0.5, 0...2).limited(min: 0),
         .number("depth", "Depth", 0.5, 0...2).limited(min: 0)]
        + faces.flatMap { [PortSpec.color("\($0.key)Color", "\($0.name) Color"), .image("\($0.key)Image", "\($0.name) Image")] }
        + [.menu("blending", "Blending", ["Over", "Add"]),
           .menu("depthTest", "Depth Test", ["Off", "On"], 1).setting()]
    }

    package override func render(_ i: Inputs, _ ctx: RenderContext) {
        guard i.bool("enable") else { return }
        let local = simd_float4x4.translation(SIMD3(i.float("x"), i.float("y"), i.float("z")))
            * simd_float4x4.rotation(degrees: SIMD3(i.float("rotationX"), i.float("rotationY"), i.float("rotationZ")))
            * simd_float4x4.scale(SIMD3(i.float("width"), i.float("height"), i.float("depth")))
        let mvp = ctx.projection * ctx.modelView * local
        for face in Self.faces {
            let m = mvp * face.transform
            drawQuad(ctx, corners: quadCorners.map { m * SIMD4($0.x, $0.y, 0, 1) },
                     color: i.color("\(face.key)Color"), texture: i.image("\(face.key)Image"),
                     additive: i.int("blending") == 1, depthTest: i.int("depthTest") == 1)
        }
    }
}

/// A cylinder (or cone, with different radii) in 3D space, like Quartz Composer's Cylinder.
package final class CylinderPatch: Patch {
    package override class var typeID: String { "cylinder" }
    package override class var title: String { "Cylinder" }
    package override class var category: PatchCategory { .consumer }
    package override class var summary: String { "Cylinder or cone in 3D space. The side image wraps around; the caps have their own images." }
    package override class var inputSpecs: [PortSpec] {
        [.bool("enable", "Enable", true),
         .position("x", "X Position"), .position("y", "Y Position"), .position("z", "Z Position"),
         .angle("rotationX", "X Rotation (°)"), .angle("rotationY", "Y Rotation (°)"), .angle("rotationZ", "Z Rotation (°)"),
         .number("topRadius", "Top Radius", 0.25, 0...1).limited(min: 0),
         .number("bottomRadius", "Bottom Radius", 0.25, 0...1).limited(min: 0),
         .number("height", "Height", 0.5, 0...2).limited(min: 0),
         .color("color", "Side Color"), .image("image", "Side Image"),
         .color("topColor", "Top Color"), .image("topImage", "Top Image"),
         .color("bottomColor", "Bottom Color"), .image("bottomImage", "Bottom Image"),
         .menu("blending", "Blending", ["Over", "Add"]),
         .menu("depthTest", "Depth Test", ["Off", "On"], 1).setting(),
         PortSpec.number("segments", "Segments", 64, 3...256).limited(3...256).setting()]
    }

    /// Triangles for the side, then the top cap, then the bottom cap, and where each part starts.
    package static func mesh(top: Float, bottom: Float, height: Float, segments n: Int)
        -> (vertices: [MeshVertex], side: Range<Int>, top: Range<Int>, bottom: Range<Int>) {
        let h = height / 2
        // Around the axis: u = 0.5 faces the viewer (+z), increasing to the right (+x).
        func point(_ k: Int, _ r: Float, _ y: Float) -> SIMD4<Float> {
            let a = 2 * Float.pi * (Float(k) / Float(n) - 0.5)
            return SIMD4(r * sin(a), y, r * cos(a), 1)
        }
        var v: [MeshVertex] = []
        v.reserveCapacity(n * 12)
        for k in 0..<n {
            let u0 = Float(k) / Float(n), u1 = Float(k + 1) / Float(n)
            let t0 = MeshVertex(position: point(k, top, h), uv: SIMD2(u0, 0))
            let t1 = MeshVertex(position: point(k + 1, top, h), uv: SIMD2(u1, 0))
            let b0 = MeshVertex(position: point(k, bottom, -h), uv: SIMD2(u0, 1))
            let b1 = MeshVertex(position: point(k + 1, bottom, -h), uv: SIMD2(u1, 1))
            v += [t0, b0, t1, t1, b0, b1]
        }
        let side = 0..<v.count
        // Caps read like Cube's Top and Bottom: the image's top edge toward the back (top cap)
        // or toward the front (bottom cap).
        func cap(_ r: Float, _ y: Float, flip: Float) {
            guard r > 0 else { return }
            func vertex(_ p: SIMD4<Float>) -> MeshVertex {
                MeshVertex(position: p, uv: SIMD2(0.5 + p.x / (2 * r), 0.5 + flip * p.z / (2 * r)))
            }
            let center = vertex(SIMD4(0, y, 0, 1))
            for k in 0..<n { v += [center, vertex(point(k, r, y)), vertex(point(k + 1, r, y))] }
        }
        cap(top, h, flip: 1)
        let topRange = side.upperBound..<v.count
        cap(bottom, -h, flip: -1)
        return (v, side, topRange, topRange.upperBound..<v.count)
    }

    package override func render(_ i: Inputs, _ ctx: RenderContext) {
        guard i.bool("enable") else { return }
        let mesh = Self.mesh(top: max(0, i.float("topRadius")), bottom: max(0, i.float("bottomRadius")),
                             height: max(0, i.float("height")), segments: min(max(3, i.int("segments")), 256))
        guard let buffer = ctx.resources.device.makeBuffer(bytes: mesh.vertices,
                                                           length: MemoryLayout<MeshVertex>.stride * mesh.vertices.count)
        else { return }
        let local = simd_float4x4.translation(SIMD3(i.float("x"), i.float("y"), i.float("z")))
            * simd_float4x4.rotation(degrees: SIMD3(i.float("rotationX"), i.float("rotationY"), i.float("rotationZ")))
        let mvp = ctx.projection * ctx.modelView * local
        let additive = i.int("blending") == 1, depth = i.int("depthTest") == 1
        drawMesh(ctx, buffer, range: mesh.side, mvp: mvp, color: i.color("color"), texture: i.image("image"),
                 additive: additive, depthTest: depth)
        drawMesh(ctx, buffer, range: mesh.top, mvp: mvp, color: i.color("topColor"), texture: i.image("topImage"),
                 additive: additive, depthTest: depth)
        drawMesh(ctx, buffer, range: mesh.bottom, mvp: mvp, color: i.color("bottomColor"), texture: i.image("bottomImage"),
                 additive: additive, depthTest: depth)
    }
}

/// A sphere in 3D space, like Quartz Composer's Sphere. The image wraps around it as an
/// equirectangular (latitude/longitude) map, so panoramas and planet textures fit as they are.
package final class SpherePatch: Patch {
    package override class var typeID: String { "sphere" }
    package override class var title: String { "Sphere" }
    package override class var category: PatchCategory { .consumer }
    package override class var summary: String { "Sphere in 3D space. The image wraps around it as an equirectangular (latitude/longitude) map." }
    package override class var inputSpecs: [PortSpec] {
        [.bool("enable", "Enable", true),
         .position("x", "X Position"), .position("y", "Y Position"), .position("z", "Z Position"),
         .angle("rotationX", "X Rotation (°)"), .angle("rotationY", "Y Rotation (°)"), .angle("rotationZ", "Z Rotation (°)"),
         .number("radius", "Radius", 0.3, 0...1).limited(min: 0),
         .color("color", "Color"), .image("image", "Image"),
         .menu("blending", "Blending", ["Over", "Add"]),
         .menu("depthTest", "Depth Test", ["Off", "On"], 1).setting(),
         PortSpec.number("segments", "Segments", 64, 6...256).limited(6...256).setting()]
    }

    /// A unit sphere (radius 1): `segments` around the axis and half as many rings from pole to pole.
    /// u = 0.5 faces the viewer (+z), increasing to the right (+x); v = 0 at the top pole.
    package static func mesh(segments n: Int) -> [MeshVertex] {
        let rings = max(3, n / 2)
        func vertex(_ k: Int, _ j: Int) -> MeshVertex {
            let u = Float(k) / Float(n), v = Float(j) / Float(rings)
            let a = 2 * Float.pi * (u - 0.5), polar = Float.pi * v
            return MeshVertex(position: SIMD4(sin(polar) * sin(a), cos(polar), sin(polar) * cos(a), 1), uv: SIMD2(u, v))
        }
        var out: [MeshVertex] = []
        out.reserveCapacity(n * rings * 6)
        for j in 0..<rings {
            for k in 0..<n {
                let a = vertex(k, j), b = vertex(k + 1, j), c = vertex(k, j + 1), d = vertex(k + 1, j + 1)
                // The rows at the poles collapse to triangles.
                if j > 0 { out += [a, c, b] }
                if j < rings - 1 { out += [b, c, d] }
            }
        }
        return out
    }

    private var cachedSegments = 0
    private var cachedMesh: MTLBuffer?
    private var cachedCount = 0

    package override func render(_ i: Inputs, _ ctx: RenderContext) {
        guard i.bool("enable") else { return }
        // The mesh only depends on the detail level; the radius goes into the transform.
        let segments = min(max(6, i.int("segments")), 256)
        if segments != cachedSegments || cachedMesh == nil {
            let vertices = Self.mesh(segments: segments)
            cachedMesh = ctx.resources.device.makeBuffer(bytes: vertices, length: MemoryLayout<MeshVertex>.stride * vertices.count)
            cachedCount = vertices.count
            cachedSegments = segments
        }
        guard let buffer = cachedMesh else { return }
        let r = max(0, i.float("radius"))
        let local = simd_float4x4.translation(SIMD3(i.float("x"), i.float("y"), i.float("z")))
            * simd_float4x4.rotation(degrees: SIMD3(i.float("rotationX"), i.float("rotationY"), i.float("rotationZ")))
            * simd_float4x4.scale(SIMD3(r, r, r))
        drawMesh(ctx, buffer, range: 0..<cachedCount, mvp: ctx.projection * ctx.modelView * local,
                 color: i.color("color"), texture: i.image("image"),
                 additive: i.int("blending") == 1, depthTest: i.int("depthTest") == 1)
    }
}

/// Matches `ParticleInstance` in ShaderLibrary (48-byte stride; `color` starts at 32).
package struct ParticleInstance {
    package var position: SIMD2<Float>
    package var z: Float
    package var size: Float
    package var alpha: Float
    /// The emitter's color when the particle was born.
    package var color: SIMD4<Float>
}

package struct ParticleUniforms {
    package var modelView: simd_float4x4
    package var projection: simd_float4x4
    package var hasTexture: Int32
}

package final class ParticleSystemPatch: Patch {
    package override class var usesTime: Bool { true }
    package override class var typeID: String { "particle-system" }
    package override class var title: String { "Particle System" }
    package override class var category: PatchCategory { .consumer }
    package override class var summary: String { "Emits and draws particles (GPU instanced). Follows its Time Base, so it can be stopped, rewound or scrubbed." }
    package override class var inputSpecs: [PortSpec] {
        [.bool("enable", "Enable", true),
         .position("x", "X Position"), .position("y", "Y Position"), .position("z", "Z Position"),
         .number("count", "Count", 600, 1...2000).limited(1...20000),
         .number("lifetime", "Lifetime", 2, 0.1...10).limited(min: 0.01),
         .number("speed", "Speed", 0.6, 0...3).limited(min: 0), .angle("direction", "Direction (°)", 90),
         .number("spread", "Spread (°)", 360, 0...360).limited(0...360), .number("gravity", "Gravity", -0.4, -3...3),
         .number("size", "Size", 0.05, 0...0.3).limited(min: 0),
         .color("color", "Color", SIMD4(1, 0.6, 0.2, 1)), .image("image", "Image"),
         .menu("blending", "Blending", ["Over", "Add"], 1),
         PortSpec.number("seed", "Random Seed", 0).setting()]
    }

    /// Emitter settings at a moment in time. Each particle uses the values from its birth.
    private struct EmitterSample {
        var time: Double
        var origin: SIMD3<Float>
        var speed: Float
        var direction: Float // radians
        var spread: Float    // radians
        var color: SIMD4<Float>
        var size: Float
    }

    /// Emitter history, sorted by time. Kept for `historySeconds` around the latest time so the
    /// system can be stopped, rewound or scrubbed (External time base) and still look the same.
    private var history: [EmitterSample] = []
    package static let historySeconds = 120.0

    package override func reset() { history.removeAll() }

    /// Particles alive at `time`. A pure function of time and the recorded emitter history:
    /// particle k is born at k / rate with its own fixed random values, so playing forward,
    /// pausing, rewinding or jumping to a time always gives the same picture.
    package func instances(_ i: Inputs, time t: Double) -> [ParticleInstance] {
        let count = min(max(1, i.int("count")), 20000) // inputs can be wired to anything
        let life = max(0.05, i.number("lifetime"))
        record(EmitterSample(time: t, origin: SIMD3(i.float("x"), i.float("y"), i.float("z")),
                             speed: i.float("speed"), direction: i.float("direction") * .pi / 180,
                             spread: i.float("spread") * .pi / 180, color: i.color("color"),
                             size: i.float("size")))

        let rate = Double(count) / life
        guard t >= 0 else { return [] }
        let newest = Int((t * rate).rounded(.down))
        let oldest = max(0, Int(((t - life) * rate).rounded(.up)))
        guard newest >= oldest else { return [] }

        let seed = i.number("seed") * 7.31
        let gravity = SIMD2<Float>(0, i.float("gravity"))
        var out: [ParticleInstance] = []
        out.reserveCapacity(newest - oldest + 1)
        for k in oldest...newest {
            func random(_ n: Double) -> Float { Float(MathExpression.hash(Double(k) * 3.17 + n + seed)) }
            let birth = Double(k) / rate
            let lifespan = Float(life) * (0.6 + 0.4 * random(0))
            let age = Float(t - birth)
            guard age >= 0, age < lifespan else { continue }
            let e = sample(at: birth)
            let angle = e.direction + (random(1) - 0.5) * e.spread
            let velocity = SIMD2(cos(angle), sin(angle)) * e.speed * (0.4 + 0.6 * random(2))
            let position = SIMD2(e.origin.x, e.origin.y) + velocity * age + 0.5 * gravity * age * age
            let f = age / lifespan
            out.append(ParticleInstance(position: position, z: e.origin.z, size: e.size * (1 - 0.6 * f),
                                        alpha: 1 - f, color: e.color))
        }
        return out
    }

    /// Stores the emitter state at `sample.time`, replacing a sample at (almost) the same time.
    private func record(_ sample: EmitterSample) {
        let i = insertionIndex(sample.time)
        let tolerance = 1.0 / 240
        if i < history.count, abs(history[i].time - sample.time) < tolerance {
            history[i] = sample
        } else if i > 0, abs(history[i - 1].time - sample.time) < tolerance {
            history[i - 1] = sample
        } else {
            history.insert(sample, at: i)
        }
        history.removeAll { abs($0.time - sample.time) > Self.historySeconds }
    }

    private func insertionIndex(_ t: Double) -> Int {
        var lo = 0, hi = history.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if history[mid].time < t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Emitter state at time `t`, interpolated between recorded samples.
    private func sample(at t: Double) -> EmitterSample {
        let i = insertionIndex(t)
        if i == 0 { return history[0] }
        if i >= history.count { return history[history.count - 1] }
        let a = history[i - 1], b = history[i]
        let f = Float((t - a.time) / max(b.time - a.time, 1e-9))
        return EmitterSample(time: t, origin: a.origin + (b.origin - a.origin) * f,
                             speed: a.speed + (b.speed - a.speed) * f,
                             direction: a.direction + (b.direction - a.direction) * f,
                             spread: a.spread + (b.spread - a.spread) * f,
                             color: a.color + (b.color - a.color) * f,
                             size: a.size + (b.size - a.size) * f)
    }

    package override func render(_ i: Inputs, _ ctx: RenderContext) {
        guard i.bool("enable") else { return }
        let instances = instances(i, time: ctx.eval.time)
        guard !instances.isEmpty,
              let buffer = ctx.resources.device.makeBuffer(bytes: instances,
                                                           length: MemoryLayout<ParticleInstance>.stride * instances.count)
        else { return }

        let tex = i.image("image")
        var u = ParticleUniforms(modelView: ctx.modelView, projection: ctx.projection, hasTexture: tex == nil ? 0 : 1)
        let res = ctx.resources
        let enc = ctx.encoder
        enc.setRenderPipelineState(i.int("blending") == 1 ? res.particleAdd : res.particleOver)
        enc.setDepthStencilState(res.depthReadOnly)
        enc.setVertexBytes(&u, length: MemoryLayout<ParticleUniforms>.stride, index: 0)
        enc.setVertexBuffer(buffer, offset: 0, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<ParticleUniforms>.stride, index: 0)
        enc.setFragmentTexture(tex ?? res.whiteTexture, index: 0)
        enc.setFragmentSamplerState(res.sampler, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: instances.count)
    }
}

package struct ShaderUniforms {
    package var time: Float
    package var resolution: SIMD2<Float>
    package var mouse: SIMD2<Float>
    package var color: SIMD4<Float>
    package var params: SIMD4<Float>
}

package final class MetalShaderPatch: Patch {
    package override class var usesTime: Bool { true }
    package override class var typeID: String { "metal-shader" }
    package override class var title: String { "Metal Shader" }
    package override class var category: PatchCategory { .consumer }
    package override class var summary: String { "Full-screen fragment shader written in Metal Shading Language, compiled live." }
    package override class var inputSpecs: [PortSpec] {
        [.bool("enable", "Enable", true), .color("color", "Color"),
         .number("p1", "Param 1", 0, 0...1), .number("p2", "Param 2", 0, 0...1),
         .number("p3", "Param 3", 0, 0...1), .number("p4", "Param 4", 0, 0...1),
         .image("image", "Image"),
         .string("source", "Source", ShaderLibrary.defaultUserShader, isPort: false, multiline: true)]
    }

    /// The last pipeline that compiled, drawn while a newer source compiles in the background.
    private var lastPipeline: MTLRenderPipelineState?
    /// The source being compiled in the background for this patch.
    private var pendingSource: String?

    package override func render(_ i: Inputs, _ ctx: RenderContext) {
        guard i.bool("enable") else { return }
        let res = ctx.resources
        let live = ctx.eval.loadsInBackground
        var source = i.string("source")
        // While typing, finish the compile already running before starting one for the newer text,
        // so at most one runs per patch and the latest text wins.
        if live, let pending = pendingSource, pending != source, res.isCompilingUserShader(pending) { source = pending }
        let pipeline: MTLRenderPipelineState
        switch res.userShaderPipeline(source: source, inBackground: live) {
        case .ready(let p):
            pipeline = p
            pendingSource = nil
            lastPipeline = p
            setStatus(nil)
        case .failed(let e):
            pendingSource = nil
            setStatus(e.message)
            // Live, keep showing the last shader that compiled while the text is being fixed.
            guard live, let last = lastPipeline else { return }
            pipeline = last
        case .compiling:
            pendingSource = source
            guard let last = lastPipeline else { return }
            pipeline = last
        }
        let size = ctx.targetSize
        let m = ctx.eval.mouse
        var u = ShaderUniforms(
            time: Float(ctx.eval.time),
            resolution: SIMD2(Float(size.width), Float(size.height)),
            mouse: SIMD2((m.x + 1) / 2, (m.y * ctx.eval.aspect + 1) / 2),
            color: i.color("color"),
            params: SIMD4(i.float("p1"), i.float("p2"), i.float("p3"), i.float("p4")))
        let enc = ctx.encoder
        enc.setRenderPipelineState(pipeline)
        enc.setDepthStencilState(res.depthOff)
        enc.setFragmentBytes(&u, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
        enc.setFragmentTexture(i.image("image") ?? res.whiteTexture, index: 0)
        enc.setFragmentSamplerState(res.sampler, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }
}
