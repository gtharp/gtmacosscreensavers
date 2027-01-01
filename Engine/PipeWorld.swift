import Metal
internal import SharedTypes
import simd

/// Grows pipes on a grid. One world serves every display. Pieces are only ever
/// appended, stamped with the time they start to grow.
final class PipeWorld {
    enum Shape: Int, CaseIterable { case tube, bend, ball, collar }
    struct Batch { var buffer: any MTLBuffer; var count = 0 }

    static let radius: Float = 0.25
    private static let growing = 62.0, holding = 7.0, dissolving = 4.0, resting = 0.8
    static let cycle = growing + holding + dissolving + resting
    private static let stepsPerSecond = 5.0
    private static let active = 7
    private static let capacity = 4096

    let grid: SIMD3<Int32>
    private let seed: UInt32
    /// Batches by finish (solid, then glass) and shape. Two sets, because the GPU
    /// may still be drawing one cycle when the next begins.
    private var sets: [[Batch]]
    private let cellBuffers: [any MTLBuffer]
    private(set) var cycleIndex = -1
    private var step = 0
    private var taken: Set<Int> = []
    private var pipes: [Pipe] = []
    private var nextFinish = 0
    private var random = SplitMix(state: 0)
    private(set) var palette = PipePalette.all[0]
    private var chosen = 0

    private struct Pipe {
        var cell: SIMD3<Int32>
        var direction: SIMD3<Int32>
        var finish: Int
        var length: Float = 0
        var remaining: Int
        // What the tip is growing along right now.
        var start = SIMD3<Float>(), corner = SIMD3<Float>(), end = SIMD3<Float>()
        var bends = false
        var birth = 0.0
    }

    var allocations: [any MTLAllocation] { sets.flatMap { $0.map(\.buffer) } + cellBuffers }

    init(gpu: GPU, seed: UInt32, grid: SIMD3<Int32>) throws {
        self.seed = seed
        self.grid = grid
        func buffer(_ length: Int) throws -> any MTLBuffer {
            guard let b = gpu.device.makeBuffer(length: length, options: .storageModeShared) else { throw EngineError.allocation("pipes") }
            return b
        }
        sets = try (0..<2).map { _ in
            try (0..<Shape.allCases.count * 2).map { _ in
                Batch(buffer: try buffer(Self.capacity * MemoryLayout<PipePiece>.stride))
            }
        }
        let cells = Int(grid.x * grid.y * grid.z)
        cellBuffers = try (0..<2).map { _ in try buffer(cells * MemoryLayout<SIMD4<Float>>.stride) }
    }

    // MARK: - What the renderer reads

    func batch(_ shape: Shape, glass: Bool) -> Batch { sets[cycleIndex & 1][shape.rawValue + (glass ? Shape.allCases.count : 0)] }
    var cells: any MTLBuffer { cellBuffers[cycleIndex & 1] }

    /// Seconds into the current cycle, and how far it has dissolved.
    func phase(at time: Double) -> (local: Double, dissolve: Double) {
        let local = max(0, time - Double(cycleIndex) * Self.cycle)
        return (local, min(max((local - Self.growing - Self.holding) / Self.dissolving, 0), 1))
    }

    /// The rounded noses of the pipes still growing.
    func tips(at local: Double, glass: Bool) -> [PipePiece] {
        pipes.compactMap { p in
            guard (palette.finishes[p.finish].kind == 3) == glass, p.birth <= local else { return nil }
            let t = Float(min((local - p.birth) * Self.stepsPerSecond, 1))
            let at: SIMD3<Float>
            if p.bends {
                let o = p.start + p.end - p.corner, a = t * .pi / 2
                at = o + cos(a) * (p.start - o) + sin(a) * (p.end - o)
            } else {
                at = t < 0.5 ? simd_mix(p.start, p.corner, .init(repeating: t * 2)) : simd_mix(p.corner, p.end, .init(repeating: t * 2 - 1))
            }
            return PipePiece(start: .init(at, Self.radius), end: .init(at, Float(p.finish)),
                             corner: .init(at, -10), extra: [0.01, p.length, Float((p.birth + Double(t) / Self.stepsPerSecond) / Self.growing), 0])
        }
    }

    // MARK: - Growing

    func advance(to time: Double) {
        let index = Int(time / Self.cycle)
        // A new palette replays this cycle's steps, so the layout appears at once.
        if index != cycleIndex || chosen != PipeControls.shared.palette { begin(index) }
        let local = min(time - Double(index) * Self.cycle, Self.growing)
        while Double(step) / Self.stepsPerSecond <= local {
            grow(at: Double(step) / Self.stepsPerSecond)
            step += 1
        }
    }

    private func begin(_ index: Int) {
        cycleIndex = index
        step = 0
        taken = []
        pipes = []
        random = SplitMix(state: UInt64(seed) << 20 ^ UInt64(index + 1) &* 0x9E37_79B9)
        chosen = PipeControls.shared.palette
        palette = PipePalette.all[chosen]
        nextFinish = Int.random(in: 0..<palette.finishes.count, using: &random)
        for i in sets[index & 1].indices { sets[index & 1][i].count = 0 }
        let cells = cellBuffers[index & 1]
        let p = cells.contents().bindMemory(to: SIMD4<Float>.self, capacity: cells.length / 16)
        p.update(repeating: [0, 0, 0, -1], count: cells.length / 16)
    }

    private func key(_ c: SIMD3<Int32>) -> Int { Int(c.x + grid.x * (c.y + grid.y * c.z)) }
    private func isFree(_ c: SIMD3<Int32>) -> Bool {
        all(c .>= 0) && all(c .< grid) && !taken.contains(key(c))
    }
    private func position(_ c: SIMD3<Int32>) -> SIMD3<Float> {
        SIMD3<Float>(c) + 0.5 - SIMD3<Float>(grid) / 2
    }
    private static let directions: [SIMD3<Int32>] = [[1, 0, 0], [-1, 0, 0], [0, 1, 0], [0, -1, 0], [0, 0, 1], [0, 0, -1]]

    private func claim(_ c: SIMD3<Int32>, finish: Int, birth: Double) {
        taken.insert(key(c))
        let f = palette.finishes[finish]
        let shade: Float = f.kind == 3 ? 0.35 : 1
        cells.contents().bindMemory(to: SIMD4<Float>.self, capacity: cells.length / 16)[key(c)] =
            SIMD4(f.colour.x * shade, f.colour.y * shade, f.colour.z * shade, Float(birth))
    }

    private func add(_ shape: Shape, _ p: Pipe, from a: SIMD3<Float>, to b: SIMD3<Float>, corner: SIMD3<Float>? = nil,
                     radius: Float = PipeWorld.radius, birth: Double, duration: Double) {
        let i = shape.rawValue + (palette.finishes[p.finish].kind == 3 ? Shape.allCases.count : 0)
        let set = cycleIndex & 1
        guard sets[set][i].count < Self.capacity else { return }
        sets[set][i].buffer.contents().bindMemory(to: PipePiece.self, capacity: Self.capacity)[sets[set][i].count] =
            PipePiece(start: .init(a, radius), end: .init(b, Float(p.finish)), corner: .init(corner ?? (a + b) / 2, Float(birth)),
                      extra: [Float(duration), p.length, Float(birth / Self.growing), Float(duration / Self.growing)])
        sets[set][i].count += 1
    }

    private func grow(at time: Double) {
        let one = 1 / Self.stepsPerSecond
        // Start gently, one pipe at a time.
        if pipes.count < Self.active, step % 4 == 0 || step > 60 { sprout(at: time) }

        for i in pipes.indices.reversed() {
            var p = pipes[i]
            let centre = position(p.cell), d = SIMD3<Float>(p.direction)
            let ahead = isFree(p.cell &+ p.direction)
            let turns = Self.directions.filter { simd_dot(SIMD3<Float>($0), d) == 0 && isFree(p.cell &+ $0) }
            p.remaining -= 1
            guard p.remaining > 0, ahead || !turns.isEmpty else {
                // Boxed in, or long enough: finish with a ball.
                add(.tube, p, from: centre - d / 2, to: centre, birth: time, duration: one / 2)
                add(.ball, p, from: centre, to: centre, radius: Self.radius * 1.62, birth: time + one * 0.4, duration: 0.35)
                pipes.remove(at: i)
                continue
            }
            var out = p.direction
            if !ahead || (!turns.isEmpty && Float.random(in: 0..<1, using: &random) < 0.24) {
                // Favour turns across the wide canvas over ones in depth.
                let weighted = turns.flatMap { Array(repeating: $0, count: $0.z == 0 ? 3 : 2) }
                out = weighted.randomElement(using: &random)!
            }
            let o = SIMD3<Float>(out)
            p.start = centre - d / 2
            p.corner = centre
            p.end = centre + o / 2
            p.birth = time
            p.bends = false
            let chance = Float.random(in: 0..<1, using: &random)
            if out == p.direction {
                add(.tube, p, from: p.start, to: p.end, birth: time, duration: one)
                if chance < 0.07 {
                    add(.collar, p, from: centre - d * 0.11, to: centre + d * 0.11, radius: Self.radius * 1.30, birth: time + one / 2, duration: 0.22)
                }
            } else if chance < 0.20 {
                add(.tube, p, from: p.start, to: centre, birth: time, duration: one / 2)
                add(.ball, p, from: centre, to: centre, radius: Self.radius * 1.62, birth: time + one * 0.35, duration: 0.35)
                add(.tube, p, from: centre, to: p.end, birth: time + one / 2, duration: one / 2)
            } else {
                p.bends = true
                add(.bend, p, from: p.start, to: p.end, corner: centre, birth: time, duration: one)
            }
            p.length += 1
            p.direction = out
            p.cell &+= out
            claim(p.cell, finish: p.finish, birth: time + one)
            pipes[i] = p
        }
    }

    private func sprout(at time: Double) {
        for _ in 0..<40 {
            let c = SIMD3<Int32>(.random(in: 0..<grid.x, using: &random), .random(in: 0..<grid.y, using: &random), .random(in: 0..<grid.z, using: &random))
            let open = Self.directions.filter { isFree(c &+ $0) }
            guard isFree(c), open.count >= 4, let d = open.randomElement(using: &random) else { continue }
            var p = Pipe(cell: c &+ d, direction: d, finish: nextFinish, remaining: .random(in: 45...150, using: &random))
            nextFinish = (nextFinish + 1) % palette.finishes.count
            let centre = position(c)
            p.birth = .infinity // no nose until its first full step
            claim(c, finish: p.finish, birth: time)
            claim(p.cell, finish: p.finish, birth: time)
            add(.ball, p, from: centre, to: centre, radius: Self.radius * 1.62, birth: time - 0.3, duration: 0.4)
            add(.tube, p, from: centre, to: centre + SIMD3<Float>(d) / 2, birth: time - 0.1, duration: 0.1)
            pipes.append(p)
            return
        }
    }
}

/// Small, fast and repeatable from a seed.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
