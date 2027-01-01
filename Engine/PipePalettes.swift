internal import SharedTypes
import simd

struct PipePalette {
    var name: String
    var wall: SIMD3<Float>
    var tint: SIMD3<Float>
    var finishes: [PipeFinish]

    private enum Kind: Float { case enamel, polished, brushed, glass }
    private static func f(_ k: Kind, _ r: Float, _ g: Float, _ b: Float, _ rough: Float) -> PipeFinish {
        PipeFinish(colour: [r, g, b, 1], kind: k.rawValue, roughness: rough, pad: .zero)
    }

    // Colours are linear light, not sRGB.
    static let all = [
        // Mostly black metal that only shows where light catches it, and one warm accent.
        PipePalette(name: "Midnight", wall: [0.0028, 0.0030, 0.0036], tint: [0.72, 0.86, 1.0], finishes: [
            f(.polished, 0.20, 0.21, 0.23, 0.06), f(.enamel, 0.010, 0.011, 0.013, 0.20),
            f(.brushed, 0.30, 0.31, 0.34, 0.30), f(.enamel, 0.62, 0.060, 0.018, 0.28),
            f(.polished, 0.26, 0.27, 0.30, 0.05), f(.enamel, 0.012, 0.016, 0.026, 0.20),
            f(.glass, 0.34, 0.52, 0.72, 0.04),
        ]),
        // The bright primaries of the original, as good paint.
        PipePalette(name: "Classic", wall: [0.0042, 0.0046, 0.0056], tint: [0.80, 0.90, 1.0], finishes: [
            f(.enamel, 0.62, 0.030, 0.022, 0.30), f(.polished, 0.93, 0.94, 0.95, 0.05),
            f(.enamel, 0.020, 0.095, 0.52, 0.28), f(.enamel, 0.80, 0.40, 0.020, 0.30),
            f(.glass, 0.30, 0.86, 0.62, 0.04), f(.brushed, 0.72, 0.73, 0.75, 0.30),
            f(.enamel, 0.030, 0.30, 0.13, 0.30), f(.enamel, 0.78, 0.76, 0.71, 0.32),
        ]),
        PipePalette(name: "Foundry", wall: [0.0034, 0.0048, 0.0050], tint: [1.0, 0.86, 0.70], finishes: [
            f(.brushed, 0.86, 0.60, 0.26, 0.28), f(.enamel, 0.012, 0.13, 0.14, 0.28),
            f(.polished, 0.93, 0.56, 0.40, 0.08), f(.polished, 0.93, 0.94, 0.95, 0.05),
            f(.glass, 0.92, 0.56, 0.22, 0.04), f(.enamel, 0.022, 0.024, 0.028, 0.22),
            f(.brushed, 0.55, 0.56, 0.58, 0.34),
        ]),
        PipePalette(name: "Gallery", wall: [0.0052, 0.0049, 0.0046], tint: [1.0, 0.97, 0.92], finishes: [
            f(.enamel, 0.80, 0.77, 0.70, 0.35), f(.enamel, 0.50, 0.13, 0.065, 0.34),
            f(.polished, 0.32, 0.33, 0.35, 0.07), f(.enamel, 0.17, 0.25, 0.17, 0.34),
            f(.glass, 0.45, 0.72, 0.92, 0.04), f(.enamel, 0.70, 0.42, 0.11, 0.34),
            f(.brushed, 0.72, 0.70, 0.66, 0.32),
        ]),
    ]
}

/// What the app can change while the pipes run.
public final class PipeControls {
    public static let shared = PipeControls()
    public static let paletteNames = PipePalette.all.map(\.name)
    public var palette = 0
}
