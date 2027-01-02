import Metal

/// Device-level objects shared by every display. Held weakly, so all of it is
/// freed once the last view goes away.
final class GPU {
    let device: any MTLDevice
    let library: any MTLLibrary
    let compiler: any MTL4Compiler

    private struct Weak { weak var gpu: GPU? }
    private static var live: [String: Weak] = [:]

    /// Each saver's bundle carries only its own shaders.
    static func shared(bundle: Bundle) throws -> GPU {
        live = live.filter { $0.value.gpu != nil }
        if let gpu = live[bundle.bundlePath]?.gpu { return gpu }
        let gpu = try GPU(bundle: bundle)
        live[bundle.bundlePath] = Weak(gpu: gpu)
        return gpu
    }

    private init(bundle: Bundle) throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.metal4) else {
            throw EngineError.noMetal4
        }
        self.device = device
        library = try device.makeDefaultLibrary(bundle: bundle)
        compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
    }

    private var renderPipelines: [String: any MTLRenderPipelineState] = [:]
    private var computePipelines: [String: any MTLComputePipelineState] = [:]

    private func function(_ name: String) -> MTL4LibraryFunctionDescriptor {
        let f = MTL4LibraryFunctionDescriptor()
        f.library = library
        f.name = name
        return f
    }

    /// Pipelines are cached, so a second display does not compile them again.
    func renderPipeline(vertex: String, fragment: String, format: MTLPixelFormat, additive: Bool = false,
                        variant: String = "",
                        configure: (MTL4RenderPipelineDescriptor) -> Void = { _ in }) throws -> any MTLRenderPipelineState {
        let key = "\(vertex)/\(fragment)/\(format.rawValue)/\(additive)/\(variant)"
        if let p = renderPipelines[key] { return p }
        let d = MTL4RenderPipelineDescriptor()
        d.vertexFunctionDescriptor = function(vertex)
        d.fragmentFunctionDescriptor = function(fragment)
        d.colorAttachments[0].pixelFormat = format
        if additive {
            d.colorAttachments[0].blendingState = .enabled
            d.colorAttachments[0].sourceRGBBlendFactor = .one
            d.colorAttachments[0].destinationRGBBlendFactor = .one
        }
        configure(d)
        let p = try compiler.makeRenderPipelineState(descriptor: d)
        renderPipelines[key] = p
        return p
    }

    func fullscreenPipeline(fragment: String, format: MTLPixelFormat, additive: Bool = false) throws -> any MTLRenderPipelineState {
        try renderPipeline(vertex: "fullscreenVertex", fragment: fragment, format: format, additive: additive)
    }

    func computePipeline(_ name: String) throws -> any MTLComputePipelineState {
        if let p = computePipelines[name] { return p }
        let d = MTL4ComputePipelineDescriptor()
        d.computeFunctionDescriptor = function(name)
        let p = try compiler.makeComputePipelineState(descriptor: d)
        computePipelines[name] = p
        return p
    }

    private var glyphs: GlyphAtlas?
    private var blank: (any MTLTexture)?

    /// Shared, because drawing the characters takes a moment.
    func glyphAtlas() throws -> GlyphAtlas {
        if let glyphs { return glyphs }
        let new = try GlyphAtlas(gpu: self)
        glyphs = new
        return new
    }

    /// Tiny zeroed placeholder texture when optional passes (such as hidden scenes) are inactive.
    func blankTexture() throws -> any MTLTexture {
        if let blank { return blank }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        d.storageMode = .shared
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { throw EngineError.allocation("blank") }
        let zero: [UInt16] = [0, 0, 0, 0]
        zero.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 8) }
        blank = t
        return t
    }

    func texture(_ format: MTLPixelFormat, _ width: Int, _ height: Int,
                 usage: MTLTextureUsage = [.renderTarget, .shaderRead]) throws -> any MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(width, 1), height: max(height, 1), mipmapped: false)
        d.storageMode = .private
        d.usage = usage
        guard let t = device.makeTexture(descriptor: d) else { throw EngineError.allocation("texture") }
        return t
    }
}

enum EngineError: Error { case noMetal4, allocation(String) }
