#if !SHIP // for looking and measuring; left out of what people download
import Foundation
import SaverEngine

private func value(_ name: String) -> String? {
    let args = CommandLine.arguments
    return args.firstIndex(of: "--" + name).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
}

/// `--show none|city|machine`: the time, with that beside it.
private func companion() -> Companion? { value("show").flatMap(Companion.init) }

/// `--arrangement span|mirror|independent`, without changing the saved setting.
private func arrange() {
    if let a = value("arrangement").flatMap(Arrangement.init) { DisplayControls.shared.arrangement = a }
}

private func number(_ name: String, _ other: Double) -> Double { value(name).flatMap(Double.init) ?? other }

/// `GT Savers --clip out.mp4 --saver rain --show city --seconds 20` writes a 1080p movie and quits.
func clip() {
    PipeControls.shared.palette = Int(number("palette", 0))
    arrange()
    do {
        guard let path = value("clip"), let kind = SceneKind(rawValue: value("saver") ?? "rain") else { exit(2) }
        try StillRenderer.clip(kind, bundle: shaders(kind), time: number("time", 60), seconds: number("seconds", 12), companion: companion(),
                               strength: Float(number("strength", 0.55)), seed: UInt32(number("seed", 24301)),
                               display: Int(number("display", 0)), size: CGSize(width: 1920, height: 1080), to: URL(filePath: path))
        print(path)
    } catch {
        print("clip failed: \(error)")
        exit(1)
    }
}

/// `GT Savers --try-update feed.json` checks a feed on this Mac and installs what it finds.
/// `GT Savers --verify <app>` only says whether an update would be accepted.
func tryUpdate() {
    if let path = value("verify") {
        do { try Updater.verify(URL(filePath: path), newerThan: Updater.version); print("accepted") } catch { print("refused: \(error.localizedDescription)") }
        return
    }
    Updater.latest = URL(filePath: value("try-update") ?? "")
    Task {
        let updater = Updater()
        await updater.check()
        print("\(Updater.version): \(updater.state)")
        if case .available(let release) = updater.state { await updater.install(release); print(updater.state) }
        exit(0)
    }
    RunLoop.main.run()
}

/// `GT Savers --still <folder> --saver rain --time 60 --show city --into 5 --strength 0.6 --seed 7`
/// writes one PNG per display and quits.
func still() {
    PipeControls.shared.palette = Int(number("palette", 0))
    arrange()
    do {
        guard let folder = value("still"), let kind = SceneKind(rawValue: value("saver") ?? "rain") else {
            print("unknown saver or folder")
            exit(2)
        }
        let files = try StillRenderer.render(kind, bundle: shaders(kind), time: number("time", 60), companion: companion(),
                                             into: number("into", 5), strength: Float(number("strength", 0.55)),
                                             seed: UInt32(number("seed", 24301)),
                                             frames: Int(number("frames", 1)), to: URL(filePath: folder))
        files.forEach { print($0.path) }
    } catch {
        print("still failed: \(error)")
        exit(1)
    }
}
#endif
