import Metal
internal import SharedTypes
import simd

/// Digital rain, with scenes hidden in it. Characters are computed per cell, then
/// drawn, bloomed and finished; the hidden scene only ever steers the cells.
final class RainScene: SaverScene {
    /// Plenty for rain, which steps from cell to cell, at half the work of 60.
    let framesPerSecond = 30

    private let slice: DisplaySlice
    private let session: SaverSession
    private let kit: PassKit
    private let atlas: GlyphAtlas
    private let clock: ClockText
    private let layers: [RainLayer]
    private var drawn: Appearance?

    private let cellsPipeline: any MTLComputePipelineState
    private let hiddenPipeline, blurPipeline, glowPipeline: any MTLRenderPipelineState
    private let downPipeline, upPipeline, finishPipeline: any MTLRenderPipelineState

    private let cells, hidden, blurA, blurB: any MTLTexture
    private let bloom: [any MTLTexture]

    var allocations: [any MTLAllocation] {
        kit.allocations + clock.allocations + [atlas.texture, cells, hidden, blurA, blurB] + bloom
    }

    init(gpu: GPU, slice: DisplaySlice, session: SaverSession, format: MTLPixelFormat, pixels: CGSize) throws {
        self.slice = slice
        self.session = session
        kit = try PassKit(gpu: gpu)
        atlas = try gpu.glyphAtlas()
        clock = try ClockText(gpu: gpu)

        // Far, main and near sheets. Numbers are cell width in points, speed in
        // cells a second, brightness, blur in pixels, stream density, hidden pull.
        let sheets: [(Float, Float, Float, Float, Float, Float)] = [
            (8, 9, 0.20, 0.6, 0.62, 0.85),
            (12, 11, 1.0, 0.15, 0.66, 1.0),
            (38, 7, 0.10, 9, 0.10, 0.0),
        ]
        let origin = simd_float2(Float(slice.rect.minX), Float(slice.rect.minY))
        let size = simd_float2(Float(slice.rect.width), Float(slice.rect.height))
        layers = sheets.enumerated().map { i, s in
            let cell = simd_float2(s.0, s.0 * 1.5)
            // Two spare cells each side, for characters that bend in from outside.
            let first = simd_int2(floor(origin / cell)) &- 2
            let last = simd_int2(ceil((origin + size) / cell)) &+ 2
            return RainLayer(cell: cell, firstCell: first, count: last &- first, speed: s.1, gain: s.2,
                             softness: s.3, density: s.4, hiddenPull: s.5, index: UInt32(i))
        }

        cellsPipeline = try gpu.computePipeline("rainCells")
        hiddenPipeline = try gpu.fullscreenPipeline(fragment: "hiddenScene", format: .rgba16Float)
        blurPipeline = try gpu.fullscreenPipeline(fragment: "hiddenBlur", format: .rgba16Float)
        glowPipeline = try gpu.fullscreenPipeline(fragment: "rainGlow", format: .rg11b10Float)
        downPipeline = try gpu.fullscreenPipeline(fragment: "bloomDown", format: .rg11b10Float)
        upPipeline = try gpu.fullscreenPipeline(fragment: "bloomUp", format: .rg11b10Float, additive: true)
        finishPipeline = try gpu.fullscreenPipeline(fragment: "rainFinish", format: format)

        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray
        d.pixelFormat = .rgba16Float
        d.width = Int(layers.map(\.count.x).max() ?? 1)
        d.height = Int(layers.map(\.count.y).max() ?? 1)
        d.arrayLength = layers.count
        d.storageMode = .private
        d.usage = [.shaderRead, .shaderWrite]
        guard let cells = gpu.device.makeTexture(descriptor: d) else { throw EngineError.allocation("cells") }
        self.cells = cells

        // One texel per 3 points: a few per character.
        let hw = Int(slice.rect.width / 3), hh = Int(slice.rect.height / 3)
        hidden = try gpu.texture(.rgba16Float, hw, hh)
        blurA = try gpu.texture(.rgba16Float, hw / 2, hh / 2)
        blurB = try gpu.texture(.rgba16Float, hw / 2, hh / 2)
        let w = Int(pixels.width), h = Int(pixels.height)
        bloom = try (1...6).map { try gpu.texture(.rg11b10Float, w >> $0, h >> $0) }
    }

    func draw(_ commands: any MTL4CommandBuffer, into target: any MTLTexture, frame: FrameInfo) {
        kit.begin(commands, slot: frame.slot)
        let controls = RainControls.shared
        let origin = simd_float2(Float(slice.rect.minX), Float(slice.rect.minY))
        let size = simd_float2(Float(slice.rect.width), Float(slice.rect.height))
        let appearance = controls.appearance(at: frame.time, session: session)
        let amount = appearance?.isShowing(at: frame.time) == true ? controls.strength : 0

        let common = SliceUniforms(origin: origin, size: size,
                                   canvas: [Float(session.layout.size.width), Float(session.layout.size.height)],
                                   pixels: [Float(target.width), Float(target.height)])
        let u = kit.constant(RainUniforms(slice: common, time: Float(frame.time), hiddenAmount: amount,
                                          glyphCount: Float(atlas.count), oddGlyphStart: Float(atlas.oddStart),
                                          arriving: Float(frame.time - (appearance?.start ?? 0)),
                                          drip: Float(appearance?.drip(at: frame.time) ?? -1),
                                          bend: (appearance?.bend(at: frame.time) ?? 0) * controls.strength,
                                          seed: session.seed, layerCount: UInt32(layers.count)))

        if let appearance, amount > 0, clock.update() || drawn != appearance {
            drawn = appearance
            drawHidden(appearance, origin: origin, size: size)
        }

        for layer in layers {
            kit.compute(cellsPipeline, width: Int(layer.count.x), height: Int(layer.count.y),
                        constants: [u, kit.constant(layer)], textures: [cells, hidden])
        }
        let sheets = kit.constants(layers), sources = [cells, atlas.texture, hidden, blurA]
        kit.fullscreen(glowPipeline, to: bloom[0], constants: [u, sheets], textures: sources)
        for (larger, smaller) in zip(bloom, bloom.dropFirst()) {
            kit.fullscreen(downPipeline, to: smaller, constants: [kit.constant(texel(smaller))], textures: [larger])
        }
        for i in stride(from: bloom.count - 2, through: 0, by: -1) {
            kit.fullscreen(upPipeline, to: bloom[i], constants: [kit.constant(texel(bloom[i]))],
                           textures: [bloom[i + 1]], load: .load)
        }
        kit.fullscreen(finishPipeline, to: target, constants: [u, sheets], textures: sources + [bloom[0]])
    }

    private func texel(_ t: any MTLTexture) -> simd_float2 { [1 / Float(t.width), 1 / Float(t.height)] }

    /// Once per appearance, or when the minute changes during one.
    private func drawHidden(_ appearance: Appearance, origin: simd_float2, size: simd_float2) {
        let middle = simd_float2(Float(session.layout.size.width), Float(session.layout.size.height)) / 2
        let unit = size.y / 2
        // The time steps along the displays; the machine takes the one beside it.
        let slices = session.layout.slices.sorted { $0.rect.minX < $1.rect.minX }
        let dice = Appearance.scramble(session.seed, appearance.number)
        let pick = appearance.number % max(slices.count, 1)
        func centre(_ i: Int) -> simd_float2 {
            guard slices.indices.contains(i) else { return .zero }
            return (simd_float2(Float(slices[i].rect.midX), Float(slices[i].rect.midY)) - middle) / unit
        }
        var text = centre(pick)
        if appearance.companion == .none {
            // Drifts off centre, so it is not always in the same place.
            text += [Float((dice >> 8) % 100) / 100 * 0.8 - 0.4, Float((dice >> 16) % 100) / 100 * 0.4 - 0.2]
        } else if appearance.companion == .city {
            text.y -= 0.36 // in the sky, clear of the rooftops
        }
        // Each display holds one half of the city. Two side by side show all of it, and
        // one alone takes the halves in turn.
        let mine = slices.firstIndex { $0.rect == slice.rect } ?? 0
        let half = slices.count > 1 ? mine % 2 : appearance.number % 2
        let city = centre(mine) + [half == 0 ? 16 / 9 : -16 / 9, 0]
        // With a single display the machine comes instead of the time.
        let alone = appearance.companion == .machine && slices.count < 2
        let h = HiddenUniforms(origin: (origin - middle) / unit, size: size / unit,
                               textCentre: alone ? [1000, 0] : text, machineCentre: alone ? centre(pick) : centre((pick + 1) % max(slices.count, 1)),
                               cityCentre: city,
                               withCity: appearance.companion == .city ? 1 : 0, withMachine: appearance.companion == .machine ? 1 : 0)
        let step = texel(blurA)
        kit.fullscreen(hiddenPipeline, to: hidden, constants: [kit.constant(h), kit.constant(1 / texel(hidden))], textures: [clock.texture])
        kit.fullscreen(blurPipeline, to: blurB, constants: [kit.constant(step), kit.constant(simd_float2(step.x, 0))], textures: [hidden])
        kit.fullscreen(blurPipeline, to: blurA, constants: [kit.constant(step), kit.constant(simd_float2(0, step.y))], textures: [blurB])
    }
}
