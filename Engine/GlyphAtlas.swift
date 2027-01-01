import CoreText
import Metal
import Synchronization

/// Characters from system fonts, stored as distance fields so they stay crisp at
/// any size. One array slice per character.
struct GlyphAtlas {
    nonisolated static let width = 48, height = 72 // a 2:3 cell
    private nonisolated static let oversample = 4
    private nonisolated static let spread: Float = 8 // distance covered either side of an edge, in texels

    /// Half-width katakana, digits and symbols, all mirrored.
    private static let common = "ｦｱｳｴｵｶｷｹｺｻｼｽｾｿﾀﾂﾃﾅﾆﾇﾈﾊﾋﾎﾏﾐﾑﾒﾓﾔﾕﾗﾘﾜｲｸﾁﾄﾉﾌﾍﾖﾙﾚﾛﾝ012345789Z:.=*+-<>¦|ç"
    /// Scripts nobody reads any more, used sparingly.
    private static let odd = "𐀀𐀁𐀅𐀔𐀞𐀠𐀫𐀷𐤀𐤄𐤈𐤏𐤑𐤔𐤠𐤥𐤨𐤭𐤯𐊀𐊊𐊍𐊙"

    let texture: any MTLTexture
    let count: Int
    let oddStart: Int

    init(gpu: GPU) throws {
        let glyphs = Array(Self.common) + Array(Self.odd)
        count = glyphs.count
        oddStart = Self.common.count
        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray
        d.pixelFormat = .r8Unorm
        d.width = Self.width
        d.height = Self.height
        d.arrayLength = glyphs.count
        d.storageMode = .shared
        d.usage = .shaderRead
        guard let t = gpu.device.makeTexture(descriptor: d) else { throw EngineError.allocation("glyphs") }
        // Spread over the cores, so the rain starts without a pause.
        let sheet = Mutex([UInt8](repeating: 0, count: Self.width * Self.height * glyphs.count))
        DispatchQueue.concurrentPerform(iterations: glyphs.count) { @Sendable i in
            let field = Self.distanceField(of: String(glyphs[i]))
            sheet.withLock { $0.replaceSubrange(i * field.count..<(i + 1) * field.count, with: field) }
        }
        let size = Self.width * Self.height
        sheet.withLock {
            $0.withUnsafeBytes { bytes in
                for i in glyphs.indices {
                    t.replace(region: MTLRegionMake2D(0, 0, Self.width, Self.height), mipmapLevel: 0, slice: i,
                              withBytes: bytes.baseAddress! + i * size, bytesPerRow: Self.width, bytesPerImage: size)
                }
            }
        }
        texture = t
        // Hand the working memory straight back, or it stays ours for the whole run.
        malloc_zone_pressure_relief(nil, 0)
    }

    private nonisolated static func distanceField(of glyph: String) -> [UInt8] {
        let w = width * oversample, h = height * oversample
        var pixels = [UInt8](repeating: 0, count: w * h)
        pixels.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            let base = CTFontCreateWithName("HiraginoSans-W5" as CFString, CGFloat(h) * 0.78, nil)
            let font = CTFontCreateForString(base, glyph as CFString, CFRange(location: 0, length: glyph.utf16.count))
            let text = CFAttributedStringCreate(nil, glyph as CFString,
                                                [kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(gray: 1, alpha: 1)] as CFDictionary)!
            let line = CTLineCreateWithAttributedString(text)
            let box = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            guard box.width > 0, box.height > 0 else { return }
            // Shrink anything too wide, centre it, and mirror it.
            let fit = min(1, CGFloat(w) * 0.80 / box.width, CGFloat(h) * 0.80 / box.height)
            ctx.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
            ctx.scaleBy(x: -fit, y: fit)
            ctx.textPosition = CGPoint(x: -box.midX, y: -box.midY)
            CTLineDraw(line, ctx)
        }
        let inside = squaredDistances(w, h) { pixels[$0] < 128 }
        let outside = squaredDistances(w, h) { pixels[$0] >= 128 }
        let reach = spread * Float(oversample)
        var out = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * oversample + oversample / 2) * w + x * oversample + oversample / 2
                let signed = inside[i].squareRoot() - outside[i].squareRoot()
                out[y * width + x] = UInt8(max(0, min(1, 0.5 + 0.5 * signed / reach)) * 255)
            }
        }
        return out
    }

    /// Exact squared distance from every pixel to the nearest seed (Felzenszwalb
    /// and Huttenlocher's two-pass method).
    private nonisolated static func squaredDistances(_ w: Int, _ h: Int, seed: (Int) -> Bool) -> [Float] {
        let far: Float = 1e12
        var grid = (0..<w * h).map { seed($0) ? 0 : far }
        func pass(_ n: Int, _ start: Int, _ step: Int) {
            var f = [Float](repeating: 0, count: n)
            for i in 0..<n { f[i] = grid[start + i * step] }
            var v = [Int](repeating: 0, count: n), z = [Float](repeating: 0, count: n + 1)
            var k = 0
            z[0] = -far; z[1] = far
            for q in 1..<n {
                func cross(_ p: Int) -> Float { ((f[q] + Float(q * q)) - (f[p] + Float(p * p))) / Float(2 * q - 2 * p) }
                var s = cross(v[k])
                while s <= z[k], k > 0 { k -= 1; s = cross(v[k]) }
                k += 1
                v[k] = q; z[k] = s; z[k + 1] = far
            }
            k = 0
            for q in 0..<n {
                while z[k + 1] < Float(q) { k += 1 }
                grid[start + q * step] = Float((q - v[k]) * (q - v[k])) + f[v[k]]
            }
        }
        for x in 0..<w { pass(h, x, w) }
        for y in 0..<h { pass(w, y * w, 1) }
        return grid
    }
}
