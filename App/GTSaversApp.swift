import SaverEngine
import SwiftUI

@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--still") { return still() }
        if CommandLine.arguments.contains("--clip") { return clip() }
        GTSaversApp.main()
    }
}

private func value(_ name: String) -> String? {
    let args = CommandLine.arguments
    return args.firstIndex(of: "--" + name).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
}

/// `--show none|city|machine`: the time, with that beside it.
private func companion() -> Companion? { value("show").flatMap(Companion.init) }

private func number(_ name: String, _ other: Double) -> Double { value(name).flatMap(Double.init) ?? other }

/// `GT Savers --clip out.mp4 --saver rain --show city --seconds 20` writes a 1080p movie and quits.
private func clip() {
    PipeControls.shared.palette = Int(number("palette", 0))
    do {
        guard let path = value("clip"), let kind = SceneKind(rawValue: value("saver") ?? "rain") else { exit(2) }
        try StillRenderer.clip(kind, bundle: .main, time: number("time", 60), seconds: number("seconds", 12), companion: companion(),
                               strength: Float(number("strength", 0.55)), seed: UInt32(number("seed", 24301)),
                               display: Int(number("display", 0)), size: CGSize(width: 1920, height: 1080), to: URL(filePath: path))
        print(path)
    } catch {
        print("clip failed: \(error)")
        exit(1)
    }
}

/// `GT Savers --still <folder> --saver rain --time 60 --show city --into 5 --strength 0.6 --seed 7`
/// writes one PNG per display and quits.
private func still() {
    PipeControls.shared.palette = Int(number("palette", 0))
    do {
        guard let folder = value("still"), let kind = SceneKind(rawValue: value("saver") ?? "rain") else {
            print("unknown saver or folder")
            exit(2)
        }
        let files = try StillRenderer.render(kind, bundle: .main, time: number("time", 60), companion: companion(),
                                             into: number("into", 5), strength: Float(number("strength", 0.55)),
                                             seed: UInt32(number("seed", 24301)),
                                             frames: Int(number("frames", 1)), to: URL(filePath: folder))
        files.forEach { print($0.path) }
    } catch {
        print("still failed: \(error)")
        exit(1)
    }
}

struct GTSaversApp: App {
    var body: some Scene {
        Window("GT Savers", id: "look-check") { LookCheck() }
            .defaultSize(width: 1500, height: 540)
            .windowResizability(.contentMinSize)
    }
}

/// Step 1: see both savers in a window. Nothing here touches the real screens.
/// `--saver pipes` and `--show city` choose what it opens with.
struct LookCheck: View {
    private enum Shown: Hashable { case both, one(Int) }
    @State private var saver = SceneKind(rawValue: value("saver") ?? "") ?? .rain
    @State private var shown = Shown.both
    @State private var mode = RainControls.shared.mode
    @State private var strength = Double(RainControls.shared.strength)
    @State private var palette = value("palette").flatMap(Int.init) ?? 0

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 6) {
                ForEach(slices, id: \.self) { slice in
                    EnginePreview(kind: saver, slice: slice)
                        .aspectRatio(aspect(slice), contentMode: .fit)
                        .id("\(saver.rawValue) \(slice)")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 20) {
                Picker("Saver", selection: $saver) {
                    Text("RAIN").tag(SceneKind.rain)
                    Text("PIPES").tag(SceneKind.pipes)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()

                Picker("Monitor", selection: $shown) {
                    Text("Both").tag(Shown.both)
                    ForEach(NSScreen.screens.indices, id: \.self) { Text("Monitor \($0 + 1)").tag(Shown.one($0)) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()

                Spacer()
                if saver == .rain {
                    if mode == .time {
                        Slider(value: $strength, in: 0...1) { Text("Strength") } minimumValueLabel: { Text("Faint") } maximumValueLabel: { Text("Clear") }
                            .frame(width: 280)
                            .onChange(of: strength) {
                                RainControls.shared.strength = Float(strength)
                                RainControls.shared.save()
                            }
                        Menu("Show one now") {
                            Button("Time") { RainControls.shared.showNow(.none) }
                            Button("Time and city") { RainControls.shared.showNow(.city) }
                            Button("Time and machine") { RainControls.shared.showNow(.machine) }
                        }
                        .fixedSize()
                    }
                    Picker("Mode", selection: $mode) {
                        Text("Plain").tag(RainMode.plain)
                        Text("Time").tag(RainMode.time)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    .onChange(of: mode) {
                        RainControls.shared.mode = mode
                        RainControls.shared.save()
                    }
                } else {
                    Picker("Palette", selection: $palette) {
                        ForEach(PipeControls.paletteNames.indices, id: \.self) { Text(PipeControls.paletteNames[$0]).tag($0) }
                    }
                    .pickerStyle(.segmented).fixedSize()
                    .onChange(of: palette, initial: true) { PipeControls.shared.palette = palette }
                }
            }
            .frame(height: 28)
        }
        .padding(16)
        .frame(minWidth: 860, minHeight: 320)
        .onAppear { if let c = companion() { RainControls.shared.showNow(c) } }
    }

    private var slices: [Int] {
        if case .one(let i) = shown { [i] } else { Array(NSScreen.screens.indices) }
    }

    private func aspect(_ i: Int) -> CGFloat {
        guard NSScreen.screens.indices.contains(i) else { return 16 / 9 }
        let f = NSScreen.screens[i].frame
        return f.width / f.height
    }
}

struct EnginePreview: NSViewRepresentable {
    var kind: SceneKind
    var slice: Int
    func makeNSView(context: Context) -> EngineView { EngineView(scene: kind, bundle: .main, fixedSlice: slice) }
    func updateNSView(_ view: EngineView, context: Context) {}
}
