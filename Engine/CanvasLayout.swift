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

/// How several displays share the picture.
public enum Arrangement: String, CaseIterable, Sendable {
    /// One picture across all of them.
    case span
    /// The same picture on each.
    case mirror
    /// A different picture on each.
    case independent
}

/// Settings for the displays. The app writes them and the sandboxed savers read them.
public final class DisplayControls {
    public static let shared = DisplayControls()
    public var arrangement = Arrangement.span
    /// Width of the frame between two displays, for the picture to pass behind.
    public var gapMM: CGFloat = 12

    private init() { load() }

    func load() {
        arrangement = sharedSettings?.string(forKey: "displays.arrangement").flatMap(Arrangement.init) ?? .span
        gapMM = (sharedSettings?.object(forKey: "displays.gap") as? NSNumber).map { CGFloat($0.doubleValue) } ?? 12
    }

    /// Saves, and redraws any preview.
    public func save() {
        sharedSettings?.set(arrangement.rawValue, forKey: "displays.arrangement")
        sharedSettings?.set(Double(gapMM), forKey: "displays.gap")
        NotificationCenter.default.post(name: .displayControlsChanged, object: nil)
    }
}

extension Notification.Name { static let displayControlsChanged = Notification.Name("displayControlsChanged") }

/// In the app group, whose name the app and both savers carry in their Info.plist.
let sharedSettings = UserDefaults(suiteName: Bundle.main.object(forInfoDictionaryKey: "SaversGroup") as? String)

/// All displays joined into one canvas, with the physical bezel gap opened up
/// between neighbours.
public struct CanvasLayout: Equatable, Sendable {
    public var slices: [DisplaySlice]
    public var size: CGSize
    public var gapMM: CGFloat
    public var arrangement: Arrangement

    public static func current() -> CanvasLayout {
        let c = DisplayControls.shared
        return CanvasLayout(screens: NSScreen.screens.map(Self.describe), gapMM: c.arrangement == .span ? c.gapMM : 0, arrangement: c.arrangement)
    }

    /// One display with a canvas to itself.
    init(only slice: DisplaySlice) {
        (slices, size, gapMM, arrangement) = ([slice], slice.rect.size, 0, .span)
    }

    /// `screens` arrive with AppKit frames (y up) in `rect`.
    init(screens: [DisplaySlice], gapMM: CGFloat, arrangement: Arrangement = .span) {
        self.gapMM = gapMM
        self.arrangement = arrangement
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
            let columns = depth(i) { $0.maxX <= $1.minX + edge && $0.minX < $1.minX }
            let rows = depth(i) { $0.minY >= $1.maxY - edge && $0.maxY > $1.maxY }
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

    static func displayID(of screen: NSScreen) -> CGDirectDisplayID {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return (screen.deviceDescription[key] as? NSNumber)?.uint32Value ?? 0
    }

    static func describe(_ screen: NSScreen) -> DisplaySlice {
        let id = displayID(of: screen)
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
