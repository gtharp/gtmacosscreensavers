import AppKit

/// One display's place on the shared canvas. Canvas units are points, with the
/// origin at the top left and y pointing down.
public struct DisplaySlice: Equatable, Sendable {
    public var id: CGDirectDisplayID
    public var name: String
    public var rect: CGRect
    /// The panel's own pixels, which can differ from the size macOS draws at.
    public var nativePixels: CGSize
    public var backingPixels: CGSize
    public var refreshRate: Int
    public var pointsPerMM: CGFloat
    public var hasLeftNeighbour = false
    public var hasRightNeighbour = false
}

/// All displays joined into one canvas, with the physical bezel gap opened up
/// between neighbours.
public struct CanvasLayout: Equatable, Sendable {
    public var slices: [DisplaySlice]
    public var size: CGSize
    public var gapMM: CGFloat

    public static func current(gapMM: CGFloat) -> CanvasLayout {
        CanvasLayout(screens: NSScreen.screens.map(Self.describe), gapMM: gapMM)
    }

    /// `screens` arrive with AppKit frames (y up) in `rect`.
    init(screens: [DisplaySlice], gapMM: CGFloat) {
        self.gapMM = gapMM
        let frames = screens.map(\.rect)
        let bounds = frames.reduce(CGRect.null) { $0.union($1) }
        let edge: CGFloat = 2 // tolerance, in points

        // How many displays sit fully before this one along an axis, end to end.
        func depth(_ i: Int, _ before: (CGRect, CGRect) -> Bool) -> Int {
            let earlier = frames.indices.filter { $0 != i && before(frames[$0], frames[i]) }
            return earlier.map { depth($0, before) + 1 }.max() ?? 0
        }
        let overlapsY = { (a: CGRect, b: CGRect) in min(a.maxY, b.maxY) - max(a.minY, b.minY) > edge }

        slices = screens.indices.map { i in
            var s = screens[i]
            let f = frames[i]
            let gap = gapMM * s.pointsPerMM
            let columns = depth(i) { $0.maxX <= $1.minX + edge }
            let rows = depth(i) { $0.minY >= $1.maxY - edge }
            s.rect = CGRect(x: f.minX - bounds.minX + CGFloat(columns) * gap,
                            y: bounds.maxY - f.maxY + CGFloat(rows) * gap,
                            width: f.width, height: f.height)
            s.hasLeftNeighbour = frames.contains { abs($0.maxX - f.minX) <= edge && overlapsY($0, f) }
            s.hasRightNeighbour = frames.contains { abs($0.minX - f.maxX) <= edge && overlapsY($0, f) }
            return s
        }
        let all = slices.reduce(CGRect.null) { $0.union($1.rect) }
        size = all.isNull ? .zero : all.size
    }

    static func describe(_ screen: NSScreen) -> DisplaySlice {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        let id = (screen.deviceDescription[key] as? NSNumber)?.uint32Value ?? 0
        let backing = screen.convertRectToBacking(screen.frame).size
        let mm = CGDisplayScreenSize(id)
        return DisplaySlice(id: id, name: screen.localizedName, rect: screen.frame,
                            nativePixels: nativePixels(id) ?? backing, backingPixels: backing,
                            refreshRate: screen.maximumFramesPerSecond,
                            pointsPerMM: mm.width > 0 ? screen.frame.width / mm.width : 4.27)
    }

    /// The largest mode macOS flags as native to the panel.
    private static func nativePixels(_ id: CGDirectDisplayID) -> CGSize? {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
        return modes.filter { $0.ioFlags & UInt32(kDisplayModeNativeFlag) != 0 }
            .max { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }
            .map { CGSize(width: $0.pixelWidth, height: $0.pixelHeight) }
    }
}
