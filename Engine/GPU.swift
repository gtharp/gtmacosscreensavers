import Metal

/// Device-level objects shared by every display. Held weakly, so all of it is
/// freed once the last view goes away.
final class GPU {
    let device: any MTLDevice
    let library: any MTLLibrary
    let compiler: any MTL4Compiler

    private static weak var live: GPU?

    static func shared(bundle: Bundle) throws -> GPU {
        if let live { return live }
        let gpu = try GPU(bundle: bundle)
        live = gpu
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

    func fullscreenPipeline(fragment: String, format: MTLPixelFormat) throws -> any MTLRenderPipelineState {
        func function(_ name: String) -> MTL4LibraryFunctionDescriptor {
            let f = MTL4LibraryFunctionDescriptor()
            f.library = library
            f.name = name
            return f
        }
        let d = MTL4RenderPipelineDescriptor()
        d.vertexFunctionDescriptor = function("fullscreenVertex")
        d.fragmentFunctionDescriptor = function(fragment)
        d.colorAttachments[0].pixelFormat = format
        return try compiler.makeRenderPipelineState(descriptor: d)
    }
}

enum EngineError: Error { case noMetal4, allocation(String) }
