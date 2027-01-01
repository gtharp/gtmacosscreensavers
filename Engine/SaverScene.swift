import Metal
import CoreGraphics

public enum SceneKind: String, Sendable {
    case rain, pipes

    func make(gpu: GPU, slice: DisplaySlice, session: SaverSession, format: MTLPixelFormat, pixels: CGSize) throws -> any SaverScene {
        switch self {
        case .pipes: try PipesScene(gpu: gpu, slice: slice, session: session, format: format, pixels: pixels)
        case .rain: try RainScene(gpu: gpu, slice: slice, session: session, format: format, pixels: pixels)
        }
    }

    /// The size to draw at on a display or in a view of `pixels`. PIPES stops at 1620
    /// lines and macOS enlarges it: on two 4K displays that saves about 87 MB of frames.
    func drawnSize(_ pixels: CGSize) -> CGSize {
        guard self == .pipes, pixels.height > 1620 else { return pixels }
        return CGSize(width: (pixels.width * 1620 / pixels.height / 2).rounded() * 2, height: 1620)
    }
}

struct FrameInfo {
    var time: CFTimeInterval
    /// Which of the in-flight frames this is; index per-frame buffers with it.
    var slot: Int
}

let framesInFlight = 3
let displayFormat = MTLPixelFormat.bgra8Unorm

/// Draws one display's slice. Shared simulation state belongs to the session.
protocol SaverScene: AnyObject {
    /// Everything the GPU touches that this scene owns.
    var allocations: [any MTLAllocation] { get }
    var framesPerSecond: Int { get }
    func draw(_ commands: any MTL4CommandBuffer, into target: any MTLTexture, frame: FrameInfo)
}
