import SaverEngine
import SwiftUI

/// The whole app: a live preview, a few settings, and getting the savers into macOS.
struct SettingsView: View {
    let installer: Installer
    let updater: Updater

    @State private var saver = SceneKind.rain
    @State private var mode = RainControls.shared.mode
    @State private var strength = Double(RainControls.shared.strength)
    @State private var arrangement = DisplayControls.shared.arrangement
    @State private var gap = Double(DisplayControls.shared.gapMM)
    @State private var screens = NSScreen.screens.count
    @State private var confirmsUninstall = false

    var body: some View {
        VStack(spacing: 0) {
            previews
            Form {
                if saver == .rain { rain }
                if screens > 1 { displays }
                updates
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            footer
        }
        .frame(width: 720)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screens = NSScreen.screens.count
        }
        .confirmationDialog("Uninstall GT Savers?", isPresented: $confirmsUninstall) {
            Button("Uninstall", role: .destructive) { Task { await installer.uninstall() } }
        } message: {
            Text("This removes RAIN, PIPES and their settings, and moves the app to the Trash. If one of them is your screen saver, macOS goes back to its own.")
        }
        .alert("GT Savers", isPresented: Binding(get: { installer.problem != nil }, set: { if !$0 { installer.problem = nil } })) {
            Button("OK") { installer.problem = nil }
        } message: { Text(installer.problem ?? "") }
    }

    // MARK: - Preview

    private var previews: some View {
        VStack(spacing: 14) {
            HStack(spacing: 4) {
                ForEach(0..<max(screens, 1), id: \.self) { i in
                    EnginePreview(kind: saver, slice: i)
                        .aspectRatio(aspect(i), contentMode: .fit)
                        .clipShape(.rect(cornerRadius: 4))
                        .id("\(saver.rawValue) \(i)")
                }
            }
            .frame(height: screens > 1 ? 190 : 280)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isImage)
            .accessibilityLabel("Preview of \(saver == .rain ? "RAIN" : "PIPES")")

            Picker("Saver", selection: $saver) {
                Text("RAIN").tag(SceneKind.rain)
                Text("PIPES").tag(SceneKind.pipes)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
        .padding(.top, 20)
        .padding(.horizontal, 20)
    }

    private func aspect(_ i: Int) -> CGFloat {
        guard NSScreen.screens.indices.contains(i) else { return 16 / 9 }
        let f = NSScreen.screens[i].frame
        return f.width / max(f.height, 1)
    }

    // MARK: - Settings

    private var rain: some View {
        Section {
            Toggle(isOn: Binding { mode == .time } set: { mode = $0 ? .time : .plain }) {
                Text("Show the time in the rain")
                Text("Now and then with the New York skyline or a machine beside it")
            }
            if mode == .time {
                Slider(value: $strength, in: 0.2...1) { Text("How clearly") } minimumValueLabel: { Text("Faint") } maximumValueLabel: { Text("Clear") }
                    .accessibilityValue("\(Int((strength * 100).rounded())) percent")
                LabeledContent("See it now") {
                    HStack {
                        Button("Time") { RainControls.shared.showNow(.none) }
                        Button("Skyline") { RainControls.shared.showNow(.city) }
                        Button("Machine") { RainControls.shared.showNow(.machine) }
                    }
                }
            }
        }
        .onChange(of: mode) { RainControls.shared.mode = mode; RainControls.shared.save() }
        .onChange(of: strength) { RainControls.shared.strength = Float(strength); RainControls.shared.save() }
    }

    private var displays: some View {
        Section {
            Picker("On \(screens) displays", selection: $arrangement) {
                Text("One wide picture").tag(Arrangement.span)
                Text("The same on each").tag(Arrangement.mirror)
                Text("Different on each").tag(Arrangement.independent)
            }
            if arrangement == .span {
                LabeledContent {
                    HStack {
                        // Saved on release: each change draws the previews afresh.
                        Slider(value: $gap, in: 0...60) { Text("Frame between displays") } onEditingChanged: { if !$0 { saveDisplays() } }
                            .labelsHidden()
                            .accessibilityValue("\(Int(gap.rounded())) millimeters")
                            .frame(width: 200)
                        Text("\(Int(gap)) mm").monospacedDigit().foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
                    }
                } label: {
                    Text("Frame between displays")
                    Text("The picture passes behind it, so lines meet up")
                }
            }
        }
        .onChange(of: arrangement) { saveDisplays() }
    }

    private func saveDisplays() {
        DisplayControls.shared.arrangement = arrangement
        DisplayControls.shared.gapMM = gap.rounded()
        DisplayControls.shared.save()
    }

    private var updates: some View {
        @Bindable var updater = updater
        return Section {
            Picker("Check for updates", selection: $updater.schedule) {
                Text("Weekly").tag(UpdateSchedule.weekly)
                Text("Monthly").tag(UpdateSchedule.monthly)
                Text("Never").tag(UpdateSchedule.never)
            }
            LabeledContent {
                if case .available(let release) = updater.state {
                    Button("Update to \(release.version)") { Task { await updater.install(release) } }.buttonStyle(.borderedProminent)
                } else {
                    Button("Check Now") { Task { await updater.check() } }
                        .disabled(updater.state == .checking || updater.state == .installing)
                }
            } label: {
                Text("Version \(Updater.version)")
                switch updater.state {
                case .idle: EmptyView()
                case .checking: Text("Checking…")
                case .upToDate: Text("Up to date")
                case .available: Text("A new version is ready")
                case .installing: Text("Installing…")
                case .failed(let why): Text(why)
                }
            }
        }
    }

    // MARK: - Getting it into macOS

    private var footer: some View {
        HStack(spacing: 12) {
            Menu("More") {
                Button("Repair") { Task { await installer.register() } }.disabled(installer.state == .elsewhere)
                Divider()
                Button("Uninstall…") { confirmsUninstall = true }.disabled(installer.state == .elsewhere)
            }
            .fixedSize()
            Spacer()
            if installer.busy { ProgressView().controlSize(.small) }
            switch installer.state {
            case .unknown: EmptyView()
            case .elsewhere:
                Text("The savers work once the app is in Applications.").foregroundStyle(.secondary)
                Button("Move to Applications") { Task { await installer.moveToApplications() } }.buttonStyle(.borderedProminent)
            case .missing:
                Text("macOS has lost track of the savers.").foregroundStyle(.secondary)
                Button("Repair") { Task { await installer.register() } }.buttonStyle(.borderedProminent)
            case .ready:
                Text("Click Screen Saver there, then choose RAIN or PIPES.").foregroundStyle(.secondary)
                Button("Open System Settings") { installer.openSystemSettings() }.buttonStyle(.borderedProminent)
            }
        }
        .disabled(installer.busy)
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        .padding(.top, 4)
    }
}

struct EnginePreview: NSViewRepresentable {
    var kind: SceneKind
    var slice: Int
    func makeNSView(context: Context) -> EngineView { EngineView(scene: kind, bundle: shaders(kind), fixedSlice: slice) }
    func updateNSView(_ view: EngineView, context: Context) {}
}
