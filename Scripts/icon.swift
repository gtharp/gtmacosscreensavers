// swift Scripts/icon.swift <folder>: draws the app icon, rain behind two pipes.
import AppKit

let folder = URL(filePath: CommandLine.arguments[1])

func draw(_ size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext, space = CGColorSpaceCreateDeviceRGB()
    func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(red: r, green: g, blue: b, alpha: a) }
    c.scaleBy(x: Double(size) / 1024, y: Double(size) / 1024)
    c.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil))
    c.clip()
    c.drawLinearGradient(CGGradient(colorsSpace: space, colors: [rgb(0.03, 0.10, 0.08), rgb(0.01, 0.02, 0.03)] as CFArray, locations: nil)!,
                         start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])

    // Rain: a few columns, each brightest at its lowest character.
    let letters = Array("ｦｱｳｴｵｶｷｹｺｻｼｽｾｿﾀﾂﾃﾅﾆﾇﾈﾊﾋﾎﾏﾐﾑﾒﾓﾔﾕﾗﾘﾜ")
    let font = NSFont.systemFont(ofSize: 74, weight: .semibold)
    for (i, lowest) in [5, 9, 3, 7, 10, 4, 8].enumerated() {
        for row in 0...lowest {
            let t = Double(row) / Double(lowest), lit = row == lowest
            let colour = lit ? NSColor(red: 0.85, green: 1, blue: 0.93, alpha: 1) : NSColor(red: 0.10, green: 0.85, blue: 0.55, alpha: 0.10 + 0.75 * t * t)
            NSAttributedString(string: String(letters[(i * 11 + row * 5) % letters.count]), attributes: [.font: font, .foregroundColor: colour])
                .draw(at: CGPoint(x: 138 + Double(i) * 112, y: 842 - Double(row) * 78))
        }
    }

    // A pipe is one path stroked ever thinner and brighter, towards the light.
    func pipe(_ points: [CGPoint], _ dark: (Double, Double, Double), _ bright: (Double, Double, Double)) {
        let path = CGMutablePath()
        path.move(to: points[0])
        for i in 1..<points.count - 1 { path.addArc(tangent1End: points[i], tangent2End: points[i + 1], radius: 105) }
        path.addLine(to: points.last!)
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -14 * Double(size) / 1024), blur: 40 * Double(size) / 1024, color: rgb(0, 0, 0, 0.9))
        c.setLineWidth(132); c.setStrokeColor(rgb(dark.0, dark.1, dark.2)); c.addPath(path); c.strokePath()
        c.restoreGState()
        for i in 0..<40 {
            let t = Double(i) / 39, k = t * t
            c.saveGState()
            c.translateBy(x: -26 * t, y: 26 * t)
            c.setLineWidth(128 * (1 - t) + 10)
            c.setStrokeColor(rgb(dark.0 + (bright.0 - dark.0) * k, dark.1 + (bright.1 - dark.1) * k, dark.2 + (bright.2 - dark.2) * k))
            c.addPath(path); c.strokePath()
            c.restoreGState()
        }
    }
    pipe([CGPoint(x: 40, y: 330), CGPoint(x: 640, y: 330), CGPoint(x: 640, y: 1000)], (0.05, 0.06, 0.08), (0.93, 0.96, 1.0))
    pipe([CGPoint(x: 380, y: 20), CGPoint(x: 380, y: 560), CGPoint(x: 1000, y: 560)], (0.30, 0.05, 0.02), (1.0, 0.62, 0.42))
    return rep.representation(using: .png, properties: [:])!
}

for (name, size) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512)] {
    try draw(size).write(to: folder.appending(path: "icon_\(name).png"))
}
