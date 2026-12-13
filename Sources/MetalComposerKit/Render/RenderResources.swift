import CoreImage
import Metal
import MetalKit

package struct ShaderCompileError: Error {
    package let message: String
}

/// Shared GPU objects: pipelines, samplers, texture loader and the live shader cache.
package final class RenderResources {
    package static let pixelFormat: MTLPixelFormat = .bgra8Unorm
    package static let depthFormat: MTLPixelFormat = .depth32Float

    package let device: MTLDevice
    package let queue: MTLCommandQueue
    package let library: MTLLibrary
    package let clearPipeline: MTLRenderPipelineState
    package let spriteOver: MTLRenderPipelineState
    package let spriteAdd: MTLRenderPipelineState
    package let meshOver: MTLRenderPipelineState
    package let meshAdd: MTLRenderPipelineState
    package let particleOver: MTLRenderPipelineState
    package let particleAdd: MTLRenderPipelineState
    package let sampler: MTLSamplerState
    /// Depth states: no test, test + write (opaque 3D), test only (translucent), and reset (Clear).
    package let depthOff: MTLDepthStencilState
    package let depthReadWrite: MTLDepthStencilState
    package let depthReadOnly: MTLDepthStencilState
    package let depthReset: MTLDepthStencilState
    package let whiteTexture: MTLTexture
    package let transparentTexture: MTLTexture
    package let textureLoader: MTKTextureLoader
    package let ciContext: CIContext
    package let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Draws Text Image strings on the GPU from cached glyphs (nil if its pipeline failed to build;
    /// Text Image then draws on the CPU).
    package private(set) lazy var textRenderer: TextRenderer? = try? TextRenderer(device: device, library: library)

    /// Draws the Image Importer presets (straight-alpha white shapes) into an RGBA texture.
    package private(set) lazy var presetPipeline: MTLRenderPipelineState? = {
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "fullscreen_vertex")
        d.fragmentFunction = library.makeFunction(name: "preset_fragment")
        d.colorAttachments[0].pixelFormat = .rgba8Unorm
        return try? device.makeRenderPipelineState(descriptor: d)
    }()

    /// The passes behind Tile and Outline (nil if their pipelines failed to build).
    package private(set) lazy var imageEffects: ImageEffects? = try? ImageEffects(device: device, library: library)

    /// Folder that relative file paths (Image Importer) are resolved against: the composition's folder.
    package var baseDirectory: URL?

    /// Compiled user shaders by source, least recently used first.
    private var userShaders: [String: Result<MTLRenderPipelineState, ShaderCompileError>] = [:]
    private var userShaderOrder: [String] = []
    private static let userShaderLimit = 64
    /// Sources being compiled in the background.
    private var compilingShaders: Set<String> = []
    private static let shaderQueue = DispatchQueue(label: "MetalComposer.shaderCompile", qos: .userInitiated)

    package enum UserShaderState {
        case ready(MTLRenderPipelineState)
        case failed(ShaderCompileError)
        /// Being compiled in the background (only when asked for with `inBackground`).
        case compiling
    }

    package enum Blend { case none, over, add }

    package init(device: MTLDevice) throws {
        self.device = device
        queue = device.makeCommandQueue()!
        let lib = try device.makeLibrary(source: ShaderLibrary.builtin, options: nil)
        library = lib

        let pipeline = { (v: String, f: String, blend: Blend) throws -> MTLRenderPipelineState in
            try RenderResources.makePipeline(device: device, library: lib, vertex: v, fragment: f, blend: blend)
        }
        clearPipeline = try pipeline("fullscreen_vertex", "clear_fragment", .none)
        spriteOver = try pipeline("sprite_vertex", "sprite_fragment", .over)
        spriteAdd = try pipeline("sprite_vertex", "sprite_fragment", .add)
        meshOver = try pipeline("mesh_vertex", "sprite_fragment", .over)
        meshAdd = try pipeline("mesh_vertex", "sprite_fragment", .add)
        particleOver = try pipeline("particle_vertex", "particle_fragment", .over)
        particleAdd = try pipeline("particle_vertex", "particle_fragment", .add)

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear
        sd.magFilter = .linear
        sd.sAddressMode = .clampToEdge
        sd.tAddressMode = .clampToEdge
        sampler = device.makeSamplerState(descriptor: sd)!

        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        whiteTexture = device.makeTexture(descriptor: td)!
        var white: UInt32 = 0xFFFF_FFFF
        whiteTexture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &white, bytesPerRow: 4)
        transparentTexture = device.makeTexture(descriptor: td)!
        var clear: UInt32 = 0
        transparentTexture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &clear, bytesPerRow: 4)

        func depthState(_ compare: MTLCompareFunction, write: Bool) -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare
            d.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: d)!
        }
        depthOff = depthState(.always, write: false)
        // lessEqual lets coplanar 2D layers at z = 0 keep drawing in layer order.
        depthReadWrite = depthState(.lessEqual, write: true)
        depthReadOnly = depthState(.lessEqual, write: false)
        depthReset = depthState(.always, write: true)

        textureLoader = MTKTextureLoader(device: device)
        ciContext = CIContext(mtlDevice: device, options: [.workingColorSpace: colorSpace])
    }

    package static func makePipeline(device: MTLDevice, library: MTLLibrary, vertex: String, fragment: String,
                             blend: Blend) throws -> MTLRenderPipelineState {
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: vertex)
        d.fragmentFunction = library.makeFunction(name: fragment)
        let att = d.colorAttachments[0]!
        att.pixelFormat = pixelFormat
        d.depthAttachmentPixelFormat = depthFormat
        if blend != .none {
            att.isBlendingEnabled = true
            att.rgbBlendOperation = .add
            att.alphaBlendOperation = .add
            att.sourceRGBBlendFactor = .sourceAlpha
            att.destinationRGBBlendFactor = blend == .add ? .one : .oneMinusSourceAlpha
            att.sourceAlphaBlendFactor = .one
            att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        return try device.makeRenderPipelineState(descriptor: d)
    }

    /// The pipeline for a user-written fragment shader, compiled on first use. With `inBackground`
    /// an uncompiled source is compiled off the calling thread and `.compiling` is returned until it is
    /// ready; otherwise it is compiled right away. Call from one thread (the main thread).
    package func userShaderPipeline(source: String, inBackground: Bool = false) -> UserShaderState {
        if let cached = userShaders[source] {
            if let i = userShaderOrder.lastIndex(of: source), i != userShaderOrder.count - 1 {
                userShaderOrder.remove(at: i)
                userShaderOrder.append(source)
            }
            return Self.state(cached)
        }
        guard inBackground else {
            let result = Self.compileUserShader(source, device: device)
            store(result, for: source)
            return Self.state(result)
        }
        if compilingShaders.insert(source).inserted {
            let device = device
            Self.shaderQueue.async { [weak self] in
                let result = Self.compileUserShader(source, device: device)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.compilingShaders.remove(source)
                    self.store(result, for: source)
                }
            }
        }
        return .compiling
    }

    /// Whether `source` is being compiled in the background.
    package func isCompilingUserShader(_ source: String) -> Bool { compilingShaders.contains(source) }

    private func store(_ result: Result<MTLRenderPipelineState, ShaderCompileError>, for source: String) {
        if userShaders.updateValue(result, forKey: source) == nil { userShaderOrder.append(source) }
        while userShaderOrder.count > Self.userShaderLimit {
            userShaders[userShaderOrder.removeFirst()] = nil
        }
    }

    private static func state(_ result: Result<MTLRenderPipelineState, ShaderCompileError>) -> UserShaderState {
        switch result {
        case .success(let p): return .ready(p)
        case .failure(let e): return .failed(e)
        }
    }

    private static func compileUserShader(_ source: String, device: MTLDevice) -> Result<MTLRenderPipelineState, ShaderCompileError> {
        do {
            let lib = try device.makeLibrary(source: ShaderLibrary.wrapUserShader(source), options: nil)
            return .success(try makePipeline(device: device, library: lib, vertex: "mc_vertex",
                                             fragment: "mc_fragment", blend: .over))
        } catch {
            return .failure(ShaderCompileError(message: cleanCompilerMessage(error)))
        }
    }

    private static func cleanCompilerMessage(_ error: Error) -> String {
        let text = (error as NSError).localizedDescription
        let lines = text.components(separatedBy: "\n")
            .filter { $0.contains("error:") }
            .map { $0.replacingOccurrences(of: "program_source:", with: "line ") }
        return lines.isEmpty ? text : lines.joined(separator: "\n")
    }
}
