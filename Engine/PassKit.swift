import Metal

/// Encodes passes for one display: per-frame constants, one argument table, and
/// a barrier before every pass so it can read what earlier passes wrote.
final class PassKit {
    private let buffers: [any MTLBuffer]
    private let table: any MTL4ArgumentTable
    private var offset = 0
    private var slot = 0
    private var commands: (any MTL4CommandBuffer)!
    private static let capacity = 64 * 1024

    var allocations: [any MTLAllocation] { buffers }

    init(gpu: GPU) throws {
        buffers = try (0..<framesInFlight).map { _ in
            guard let b = gpu.device.makeBuffer(length: Self.capacity, options: .storageModeShared)
            else { throw EngineError.allocation("constants") }
            return b
        }
        let d = MTL4ArgumentTableDescriptor()
        d.maxBufferBindCount = 8
        d.maxTextureBindCount = 12
        table = try gpu.device.makeArgumentTable(descriptor: d)
    }

    func begin(_ commands: any MTL4CommandBuffer, slot: Int) {
        self.commands = commands
        self.slot = slot
        offset = 0
    }

    func end() { commands = nil }

    /// Copies a value into this frame's buffer and returns where the GPU finds it.
    func constant<T>(_ value: T) -> MTLGPUAddress { constants([value]) }

    func constants<T>(_ values: [T]) -> MTLGPUAddress {
        guard !values.isEmpty else { return 0 }
        let bytes = MemoryLayout<T>.stride * values.count
        precondition(offset + bytes <= Self.capacity, "per-frame constants overflow")
        let at = offset
        values.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            buffers[slot].contents().advanced(by: at).copyMemory(from: base, byteCount: bytes)
        }
        offset = (offset + bytes + 255) & ~255
        return buffers[slot].gpuAddress + UInt64(at)
    }

    private func bind(_ constants: [MTLGPUAddress], _ textures: [any MTLTexture]) {
        for (i, c) in constants.enumerated() { table.setAddress(c, index: i) }
        for (i, t) in textures.enumerated() { table.setTexture(t.gpuResourceID, index: i) }
    }

    /// Changes one binding between draws in the same pass.
    func set(_ address: MTLGPUAddress, at index: Int) { table.setAddress(address, index: index) }

    /// The encoder reads the table at each draw, so one table serves every pass.
    func render(_ pass: MTL4RenderPassDescriptor, constants: [MTLGPUAddress] = [], textures: [any MTLTexture] = [],
                _ body: (any MTL4RenderCommandEncoder) -> Void) {
        guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        e.barrier(afterQueueStages: [.fragment, .dispatch], beforeStages: [.vertex, .fragment], visibilityOptions: .device)
        bind(constants, textures)
        e.setArgumentTable(table, stages: [.vertex, .fragment])
        body(e)
        e.endEncoding()
    }

    func fullscreen(_ pipeline: any MTLRenderPipelineState, to target: any MTLTexture,
                    constants: [MTLGPUAddress] = [], textures: [any MTLTexture] = [], load: MTLLoadAction = .dontCare) {
        let pass = MTL4RenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = load
        pass.colorAttachments[0].storeAction = .store
        render(pass, constants: constants, textures: textures) { e in
            e.setRenderPipelineState(pipeline)
            e.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 3)
        }
    }

    func compute(_ pipeline: any MTLComputePipelineState, width: Int, height: Int, depth: Int = 1,
                 constants: [MTLGPUAddress] = [], textures: [any MTLTexture] = []) {
        computeBatch(pipeline, textures: textures) { e in
            for (i, c) in constants.enumerated() { table.setAddress(c, index: i) }
            e.dispatchThreads(threadsPerGrid: MTLSize(width: width, height: height, depth: depth),
                              threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }
    }

    /// Encodes multiple independent dispatches of the same compute pipeline behind one barrier.
    func computeBatch(_ pipeline: any MTLComputePipelineState, textures: [any MTLTexture] = [],
                      _ body: (any MTL4ComputeCommandEncoder) -> Void) {
        guard let e = commands.makeComputeCommandEncoder() else { return }
        e.barrier(afterQueueStages: [.fragment, .dispatch], beforeStages: .dispatch, visibilityOptions: .device)
        for (i, t) in textures.enumerated() { table.setTexture(t.gpuResourceID, index: i) }
        e.setArgumentTable(table)
        e.setComputePipelineState(pipeline)
        body(e)
        e.endEncoding()
    }
}
