import Metal
internal import SharedTypes
import simd

/// Draws one display's slice of the pipe world: neighbourhood volume, shadow
/// map, wall shadows, lit pass with 4x MSAA, then focus blur, bloom and tone mapping.
final class PipesScene: SaverScene {
    let framesPerSecond = 60

    private let slice: DisplaySlice
    private let session: SaverSession
    private let world: PipeWorld
    private let kit: PassKit

    private let volumePipeline: any MTLComputePipelineState
    private let shadowPipeline, pipePipeline, glassPipeline, wallPipeline: any MTLRenderPipelineState
    private let wallLightPipeline, packPipeline, softPipeline, downPipeline, upPipeline, finishPipeline: any MTLRenderPipelineState
    private let depthWrite, depthTest: any MTLDepthStencilState

    /// Index grids for each shape: rings along the piece, sides around it.
    private struct Mesh { var indices: any MTLBuffer; var count: Int }
    private let meshes: [Mesh]

    private let samples, sampleDepth, colour, depth, packed, soft, volume, shadow, wallLight: any MTLTexture
    private let bloom: [any MTLTexture]
    /// Avoids recomputing volume, shadow map and wall light while geometry is stationary.
    private enum StaticBake: Equatable { case none, holding(Int), resting(Int) }
    private var staticBake = StaticBake.none

    private static let nearPlane: Float = 6, farPlane: Float = 70, distance: Float = 33
    private static let halfHeight: Float = 0.198 // tangent of half the vertical view

    /// `samples` and `sampleDepth` are left out: memoryless textures have no memory
    /// to make resident.
    var allocations: [any MTLAllocation] {
        kit.allocations + world.allocations + meshes.map(\.indices)
            + [colour, depth, packed, soft, volume, shadow, wallLight] + bloom
    }

    init(gpu: GPU, slice: DisplaySlice, session: SaverSession, format: MTLPixelFormat, pixels: CGSize) throws {
        self.slice = slice
        self.session = session
        kit = try PassKit(gpu: gpu)
        if let world = session.world as? PipeWorld {
            self.world = world
        } else {
            // Wide enough to run off both ends of the canvas.
            let aspect = Float(session.layout.size.width / max(session.layout.size.height, 1))
            let x = Int32((Self.distance * Self.halfHeight * aspect * 1.12).rounded(.up)) * 2
            world = try PipeWorld(gpu: gpu, seed: session.seed, grid: [x, 14, 10])
            session.world = world
        }

        let device = gpu.device
        volumePipeline = try gpu.computePipeline("pipeVolume")
        shadowPipeline = try gpu.renderPipeline(vertex: "pipeShadowVertex", fragment: "pipeShadowFragment", format: .invalid)
        let hdr = MTLPixelFormat.rg11b10Float
        pipePipeline = try gpu.renderPipeline(vertex: "pipeVertex", fragment: "pipeFragment", format: hdr, variant: "msaa4") { $0.rasterSampleCount = 4 }
        wallPipeline = try gpu.renderPipeline(vertex: "wallVertex", fragment: "wallFragment", format: hdr, variant: "msaa4") { $0.rasterSampleCount = 4 }
        glassPipeline = try gpu.renderPipeline(vertex: "pipeVertex", fragment: "glassFragment", format: hdr, variant: "glass4") {
            $0.rasterSampleCount = 4
            // Light from behind is multiplied by the tint, then reflections are added.
            $0.colorAttachments[0].blendingState = .enabled
            $0.colorAttachments[0].sourceRGBBlendFactor = .one
            $0.colorAttachments[0].destinationRGBBlendFactor = .source1Color
        }
        wallLightPipeline = try gpu.fullscreenPipeline(fragment: "wallLightFragment", format: .r8Unorm)
        packPipeline = try gpu.fullscreenPipeline(fragment: "pipesPack", format: .rgba16Float)
        softPipeline = try gpu.fullscreenPipeline(fragment: "pipesSoft", format: .rgba16Float)
        downPipeline = try gpu.fullscreenPipeline(fragment: "bloomDown", format: hdr)
        upPipeline = try gpu.fullscreenPipeline(fragment: "bloomUp", format: hdr, additive: true)
        finishPipeline = try gpu.fullscreenPipeline(fragment: "pipesFinish", format: format)

        func depthState(write: Bool) throws -> any MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = .lessEqual
            d.isDepthWriteEnabled = write
            guard let s = device.makeDepthStencilState(descriptor: d) else { throw EngineError.allocation("depth state") }
            return s
        }
        depthWrite = try depthState(write: true)
        depthTest = try depthState(write: false)

        // Must match ringsOf and sidesOf in Pipes.metal.
        meshes = try [(1, 20), (10, 20), (16, 32), (7, 24)].map { rings, sides in
            var indices: [UInt16] = []
            for r in 0..<rings {
                for s in 0..<sides {
                    let a = UInt16(r * (sides + 1) + s), b = a + UInt16(sides + 1)
                    indices += [a, b, a + 1, a + 1, b, b + 1]
                }
            }
            guard let b = device.makeBuffer(bytes: indices, length: indices.count * 2, options: .storageModeShared)
            else { throw EngineError.allocation("mesh") }
            return Mesh(indices: b, count: indices.count)
        }

        let w = Int(pixels.width), h = Int(pixels.height)
        func multisampled(_ f: MTLPixelFormat) throws -> any MTLTexture {
            let d = MTLTextureDescriptor()
            d.textureType = .type2DMultisample
            d.pixelFormat = f
            (d.width, d.height, d.sampleCount) = (w, h, 4)
            d.storageMode = .memoryless // lives only in the GPU's tile memory
            d.usage = .renderTarget
            guard let t = device.makeTexture(descriptor: d) else { throw EngineError.allocation("samples") }
            return t
        }
        samples = try multisampled(hdr)
        sampleDepth = try multisampled(.depth16Unorm)
        colour = try gpu.texture(hdr, w, h)
        depth = try gpu.texture(.depth16Unorm, w, h)
        packed = try gpu.texture(.rgba16Float, w / 2, h / 2)
        soft = try gpu.texture(.rgba16Float, w / 2, h / 2)
        shadow = try gpu.texture(.depth16Unorm, 4096, 2048)
        wallLight = try gpu.texture(.r8Unorm, Int(world.grid.x / 2 + 8) * 40, 480)
        bloom = try (1...6).map { try gpu.texture(hdr, w >> $0, h >> $0) }

        let v = MTLTextureDescriptor()
        v.textureType = .type3D
        v.pixelFormat = .rgba16Float
        (v.width, v.height, v.depth) = (Int(world.grid.x), Int(world.grid.y), Int(world.grid.z))
        v.storageMode = .private
        v.usage = [.shaderRead, .shaderWrite]
        guard let volume = device.makeTexture(descriptor: v) else { throw EngineError.allocation("volume") }
        self.volume = volume
    }

    func draw(_ commands: any MTL4CommandBuffer, into target: any MTLTexture, frame: FrameInfo) {
        kit.begin(commands, slot: frame.slot)
        defer { kit.end() }
        world.advance(to: frame.time)
        let phase = world.phase(at: frame.time)
        let uniforms = uniforms(time: frame.time, local: phase.local, dissolve: phase.dissolve)
        let u = kit.constant(uniforms), finishes = kit.constants(world.palette.finishes)

        let resting = phase.dissolve >= 1
        let targetBake: StaticBake = if resting {
            .resting(world.cycleIndex)
        } else if phase.local > PipeWorld.growing + 0.6 && phase.dissolve == 0 {
            .holding(world.cycleIndex)
        } else {
            .none
        }

        let solidTips = resting ? [] : world.tips(at: phase.local, glass: false)
        let glassTips = resting ? [] : world.tips(at: phase.local, glass: true)
        let solidTipsAt = solidTips.isEmpty ? 0 : kit.constants(solidTips), glassTipsAt = glassTips.isEmpty ? 0 : kit.constants(glassTips)
        let shapeConstants = PipeWorld.Shape.allCases.map { kit.constant(UInt32($0.rawValue)) }
        func drawPieces(_ e: any MTL4RenderCommandEncoder, glass: Bool) {
            func draw(_ shape: PipeWorld.Shape, _ address: MTLGPUAddress, _ count: Int) {
                guard count > 0 else { return }
                kit.set(address, at: 1)
                kit.set(shapeConstants[shape.rawValue], at: 3)
                let m = meshes[shape.rawValue]
                e.drawIndexedPrimitives(primitiveType: .triangle, indexCount: m.count, indexType: .uint16,
                                        indexBuffer: m.indices.gpuAddress, indexBufferLength: m.indices.length, instanceCount: count)
            }
            for shape in PipeWorld.Shape.allCases {
                let b = world.batch(shape, glass: glass)
                draw(shape, b.buffer.gpuAddress, b.count)
            }
            draw(.ball, glass ? glassTipsAt : solidTipsAt, glass ? glassTips.count : solidTips.count)
        }

        if targetBake == .none || targetBake != staticBake {
            kit.compute(volumePipeline, width: volume.width, height: volume.height, depth: volume.depth,
                        constants: [u, world.cells.gpuAddress], textures: [volume])

            let shadowPass = MTL4RenderPassDescriptor()
            shadowPass.depthAttachment.texture = shadow
            shadowPass.depthAttachment.loadAction = .clear
            shadowPass.depthAttachment.clearDepth = 1
            shadowPass.depthAttachment.storeAction = .store
            kit.render(shadowPass, constants: [u, u, finishes]) { e in
                if !resting {
                    e.setRenderPipelineState(shadowPipeline)
                    e.setDepthStencilState(depthWrite)
                    e.setDepthBias(2, slopeScale: 2.5, clamp: 0.01)
                    drawPieces(e, glass: false)
                }
            }

            kit.fullscreen(wallLightPipeline, to: wallLight, constants: [u, kit.constant(texel(wallLight))], textures: [shadow])
            staticBake = targetBake
        }

        let pass = MTL4RenderPassDescriptor()
        pass.colorAttachments[0].texture = samples
        pass.colorAttachments[0].resolveTexture = colour
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = sampleDepth
        pass.depthAttachment.resolveTexture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .multisampleResolve
        pass.depthAttachment.depthResolveFilter = .min
        kit.render(pass, constants: [u, u, finishes], textures: [volume, shadow, wallLight]) { e in
            e.setFrontFacing(.clockwise)
            e.setDepthStencilState(depthWrite)
            if !resting {
                e.setRenderPipelineState(pipePipeline)
                e.setCullMode(.back)
                drawPieces(e, glass: false)
            }
            e.setCullMode(.none)
            e.setRenderPipelineState(wallPipeline)
            e.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 6)
            if !resting {
                e.setRenderPipelineState(glassPipeline)
                e.setDepthStencilState(depthTest)
                // Far walls of the tubes, then near ones.
                for side in [MTLCullMode.front, .back] {
                    e.setCullMode(side)
                    drawPieces(e, glass: true)
                }
            }
        }

        kit.fullscreen(packPipeline, to: packed, constants: [u], textures: [colour, depth])
        kit.fullscreen(softPipeline, to: soft, constants: [u], textures: [packed])
        var source: any MTLTexture = colour
        for level in bloom {
            kit.fullscreen(downPipeline, to: level, constants: [kit.constant(texel(level))], textures: [source])
            source = level
        }
        for i in stride(from: bloom.count - 2, through: 0, by: -1) {
            kit.fullscreen(upPipeline, to: bloom[i], constants: [kit.constant(texel(bloom[i]))],
                           textures: [bloom[i + 1]], load: .load)
        }
        let screen = kit.constant(simd_float2(Float(target.width), Float(target.height)))
        kit.fullscreen(finishPipeline, to: target, constants: [u, screen], textures: [colour, soft, bloom[0], depth])
    }

    private func texel(_ t: any MTLTexture) -> simd_float2 { [1 / Float(t.width), 1 / Float(t.height)] }

    // MARK: - Camera

    private func uniforms(time: Double, local: Double, dissolve: Double) -> PipesUniforms {
        // A slow drift, the same for every display. Computed in Double so multi-day runs stay smooth.
        let eye = SIMD3<Float>(Float(sin(time * 0.045) * 2.6),
                               Float(1.3 + sin(time * 0.031 + 1) * 1.1),
                               Self.distance + Float(sin(time * 0.027)))
        let aim = SIMD3<Float>(Float(sin(time * 0.045) * 0.5), 0.05, 0)

        // One camera for the whole canvas. Each display takes its own off-centre
        // window through it, so pipes line up across the gap.
        let canvas = session.layout.size, unit = Self.halfHeight / Float(canvas.height / 2)
        let left = Float(slice.rect.minX - canvas.width / 2) * unit, right = Float(slice.rect.maxX - canvas.width / 2) * unit
        let top = -Float(slice.rect.minY - canvas.height / 2) * unit, bottom = -Float(slice.rect.maxY - canvas.height / 2) * unit
        let n = Self.nearPlane, f = Self.farPlane
        let projection = simd_float4x4(columns: (
            [2 / (right - left), 0, 0, 0], [0, 2 / (top - bottom), 0, 0],
            [(right + left) / (right - left), (top + bottom) / (top - bottom), f / (n - f), -1],
            [0, 0, n * f / (n - f), 0]))

        let sun = simd_normalize(SIMD3<Float>(-0.42, 0.78, 0.62))
        let reach = Float(world.grid.x) / 2 + 12 // the wall is lit at a slant
        let lightView = Self.look(from: sun * 40, at: .zero)
        let lightProjection = simd_float4x4(diagonal: [1 / reach, 1 / 19, -1 / 80, 1])
        let palette = world.palette
        return PipesUniforms(viewProjection: projection * Self.look(from: eye, at: aim), light: lightProjection * lightView,
                             camera: .init(eye, 1), lightDirection: .init(sun, 0),
                             wall: .init(palette.wall, -Float(world.grid.z) / 2 - 1.6), tint: .init(palette.tint, 1),
                             grid: .init(world.grid.x, world.grid.y, world.grid.z, 0),
                             pixels: [Float(colour.width), Float(colour.height)], time: Float(local), dissolve: Float(dissolve),
                             focus: Self.distance - 1.5, near: n, far: f, fade: Float(min(local / 1.5, 1)))
    }

    private static func look(from eye: SIMD3<Float>, at aim: SIMD3<Float>) -> simd_float4x4 {
        let z = simd_normalize(eye - aim), x = simd_normalize(simd_cross([0, 1, 0], z)), y = simd_cross(z, x)
        return simd_float4x4(columns: ([x.x, y.x, z.x, 0], [x.y, y.y, z.y, 0], [x.z, y.z, z.z, 0],
                                       [-simd_dot(x, eye), -simd_dot(y, eye), -simd_dot(z, eye), 1]))
    }
}
