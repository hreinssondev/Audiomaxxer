import DSPKit
import SwiftUI

/// The save button and ⋯ → Setups: saving the settings in use (the Auto-save over the setup it
/// started from, or as a new one), then the output in use and every output with saved setups.
/// Tap a setup of the output in use to load it as saved; tap another output's setup to use it on
/// the output in use (`useOnCurrentOutput`); swipe to rename, duplicate or delete.
struct OutputsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: ConfigRef?
    @State private var using: UseRequest?
    /// The name for "Save as new setup", while its prompt is up.
    @State private var newName: String?

    private static let help = "Every output starts on Default: flat, everything off. Changing anything leaves your setups as they are: the change goes into the output's “Last used”, which keeps every change from then on. Tap a setup to go back to it as saved; changing it then replaces Last used. Tap another output's setup to use it on the output in use: a saved setup is copied there, a Last used becomes its Last used. The other output keeps its own. When Last used sounds the same as a saved setup again, that setup is checked instead. Whenever an output is chosen, the last setup used on it loads. Swipe a setup to rename, duplicate or delete it."

    var body: some View {
        // The output in use first, then the others in the order they were saved.
        // Outputs with nothing but Default aren't listed, unless in use.
        let outputs = model.outputs.filter { $0.uid == model.outputUID }
            + model.outputs.filter { $0.uid != model.outputUID && $0.configs.count > 1 }
        List {
            Section {
                if model.outputUID.isEmpty {
                    Text("No output yet.").foregroundStyle(.secondary)
                } else {
                    if let o = model.currentOutput, o.isAutoSaveChecked, let source = o.autoSaveSource {
                        let differs = !model.active.sameSettings(as: source)
                        Button("Overwrite “\(source.name)”", systemImage: "square.and.arrow.down") {
                            model.overwriteAutoSaveSource()
                            saved()
                        }
                        .foregroundStyle(differs ? Theme.accent : Color.secondary)
                        .disabled(!differs)
                    }
                    Button("Save as new setup", systemImage: "plus.square.on.square") {
                        newName = model.nextConfigNameForCurrentOutput
                    }
                }
            } header: {
                Text("Save")
            } footer: {
                Text(saveFooter + (outputs.isEmpty ? "\n\n" + Self.help : ""))
            }
            ForEach(outputs) { o in
                ConfigRows(output: o, inUse: o.uid == model.outputUID, renaming: $renaming, using: $using,
                           footer: o.uid == outputs.last?.uid ? Self.help : nil)
            }
        }
        .navigationTitle("Your setups")
        .renameConfigAlert($renaming)
        .useSetupAlert($using)
        .alert("Save as new setup", isPresented: Binding(get: { newName != nil }, set: { if !$0 { newName = nil } })) {
            TextField("Name", text: Binding(get: { newName ?? "" }, set: { newName = $0 }))
            Button("Cancel", role: .cancel) { newName = nil }
            Button("Save") {
                if let n = newName { model.saveAsNewConfig(named: n) }
                newName = nil
                saved()
            }
        } message: {
            Text("For \(model.outputName). The current settings become this new setup; the others keep theirs.")
        }
    }

    private var saveFooter: String {
        guard !model.outputUID.isEmpty else { return "" }
        guard let o = model.currentOutput else { return "" }
        let checked = o.active
        if o.isAutoSaveChecked {
            let source = o.autoSaveSource.map { " “\($0.name)” keeps its saved version." } ?? ""
            return "Changes are saved in “\(checked.name)” as you make them.\(source)"
        }
        return "Changing anything saves it in “\(AppModel.autoSaveName)”; “\(checked.name)” stays as saved."
    }

    private func saved() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        dismiss()
    }
}

/// An output's name, its icon in the output's color, with "In use" for the current output.
private struct OutputHeader: View {
    @EnvironmentObject private var model: AppModel
    let uid: String
    let name: String
    let inUse: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: uid.hasPrefix("airplay:") ? "airplayaudio" : "hifispeaker")
                .foregroundStyle(model.color(ofOutput: uid) ?? Color.secondary)
            Text(name)
            if inUse { Text("· In use").foregroundStyle(Theme.accent) }
        }
    }
}

private struct ConfigRef: Identifiable {
    let uid: String
    let id: UUID
    var name: String
}

/// An output's configs, with "New config".
private struct ConfigRows: View {
    @EnvironmentObject private var model: AppModel
    let output: OutputConfigs
    let inUse: Bool
    @Binding var renaming: ConfigRef?
    @Binding var using: UseRequest?
    let footer: String?

    var body: some View {
        Section {
            ForEach(output.configs) { p in
                Button {
                    if inUse || model.outputUID.isEmpty {
                        model.selectConfig(p.id, of: output.uid)
                    } else {
                        using = UseRequest(p, of: output)
                    }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(output.displayName(p)).foregroundStyle(.primary)
                            Text(p.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        if p.id == output.activeID { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                    }
                }
                .swipeActions {
                    // Default stays as it is; the Auto-save keeps its name.
                    if !output.isDefault(p.id) {
                        Button("Delete", role: .destructive) { model.deleteConfig(p.id, of: output.uid) }
                        if !output.isAutoSave(p.id) {
                            Button("Rename") { renaming = ConfigRef(uid: output.uid, id: p.id, name: p.name) }.tint(.blue)
                        }
                        Button("Duplicate") { model.duplicateConfig(p, of: output.uid) }.tint(.gray)
                    }
                }
                .accessibilityAddTraits(p.id == output.activeID ? .isSelected : [])
            }
        } header: {
            OutputHeader(uid: output.uid, name: output.name, inUse: inUse)
        } footer: {
            if let footer { Text(footer) }
        }
    }
}

private extension View {
    func renameConfigAlert(_ renaming: Binding<ConfigRef?>) -> some View {
        modifier(RenameConfigAlert(renaming: renaming))
    }
}

private struct RenameConfigAlert: ViewModifier {
    @EnvironmentObject private var model: AppModel
    @Binding var renaming: ConfigRef?

    func body(content: Content) -> some View {
        content.alert("Rename setup", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: Binding(get: { renaming?.name ?? "" }, set: { renaming?.name = $0 }))
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Save") {
                if let r = renaming { model.renameConfig(r.id, of: r.uid, to: r.name) }
                renaming = nil
            }
        }
    }
}

/// Opened from the status line: how to choose Audiomaxxer as the output, with a live status that
/// turns green once audio arrives. The status line normally opens iOS's own output picker
/// (RoutePicker.swift); this shows only when it can't (audio not running, or our output looped).
struct OutputGuideView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var io: AudioIO
    @Environment(\.dismiss) private var dismiss

    private var receiving: Bool { model.meters?.receiving ?? false }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Choose Audiomaxxer as the output in Control Center. Your music then plays through the EQ to your current headphones or speaker.")
                        .font(.subheadline).foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 14) {
                        step(1, "music.note", "Start music in any app", "Apple Music, Spotify, Tidal, podcasts…")
                        step(2, "switch.2", "Open Control Center", "Swipe down from the top-right corner.")
                        step(3, "hand.tap", "Long-press the music player", nil)
                        step(4, "airplay.audio", "Tap the AirPlay icon", "Or use the AirPlay button in the music app.")
                        step(5, "checkmark.circle", "Choose “Audiomaxxer”", nil)
                    }
                    .card(padding: 16)

                    status

                    Text("Leave Audiomaxxer running in the background. After restarting the iPhone, choose it again.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(16)
            }
            .background(Theme.background)
            .navigationTitle("Choose the output")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.large])
        .presentationBackground(Theme.background)
        .sensoryFeedback(.success, trigger: receiving) { _, now in now }
    }

    private func step(_ n: Int, _ icon: String, _ title: String, _ detail: String?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(.subheadline.weight(.bold)).foregroundStyle(Theme.accent)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Theme.accent.opacity(0.15)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            Image(systemName: icon).font(.title3).foregroundStyle(.secondary).frame(width: 28)
        }
    }

    private var status: some View {
        let (color, title, detail): (Color, String, String) =
            !io.running ? (.red, "Not running", io.status)
            : receiving ? (.green, "Working", "Sound goes through Audiomaxxer to \(io.routeName).")
            : io.extensionConnected ? (.yellow, "Audiomaxxer is chosen", "Waiting for audio: start playback.")
            : (.gray, "Waiting for you to choose Audiomaxxer", "This turns green when it's working.")
        return HStack(spacing: 12) {
            Circle().fill(color).frame(width: 10, height: 10)
                .shadow(color: color.opacity(0.8), radius: receiving ? 4 : 0)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if !receiving && io.running { ProgressView().controlSize(.small) }
        }
        .card(padding: 14)
        .animation(.snappy, value: receiving)
        .accessibilityElement(children: .combine)
    }
}

/// ⋯ → How to use: choose Audiomaxxer once, each output loads its last used setup, a new output
/// is bypassed by default (nothing applied), and lower the gain so EQ boosts don't clip (volume is the
/// only thing traded).
struct HowToUseView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                topic(1, "Choose Audiomaxxer once") {
                    Text("Select “Audiomaxxer” as the output in Control Center. That's it: the app takes care of the rest and plays everything through the EQ to your headphones or speaker.")
                }
                topic(2, "Every output keeps its own EQ") {
                    Text("Switch between headphones, speakers, the car or AirPlay, and Audiomaxxer changes to the EQ and settings you last used on that output, automatically.")
                }
                topic(3, "New outputs are bypassed by default") {
                    Text("When a new output connects for the first time, Audiomaxxer applies nothing to it: it is **bypassed by default**. Set it up once and it's remembered.")
                }
                topic(4, "Lower the gain to avoid distortion") {
                    Text("An EQ boost can push the sound past the loudest level your iPhone can play. The peaks get cut off (clipping), which sounds harsh and distorted.")
                    HStack(spacing: 10) {
                        ClipSketch(amplitude: 1.6, setting: "+6 dB boost", result: "Clips")
                        ClipSketch(amplitude: 0.8, setting: "+6 dB, Gain −6 dB", result: "Clean")
                    }
                    Text("So lower the **Gain** above the graph by about as much as your biggest boost, the highest point of the curve: for a +6 dB bass boost, about −6 dB.")
                    Label("Volume is the only thing you trade: lower gain plays quieter, so turn your volume up to make up for it.",
                          systemImage: "speaker.wave.2")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.accent)
                }
            }
            .padding(16)
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("How to use")
        .presentationBackground(Theme.background)
    }

    private func topic(_ n: Int, _ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("\(n)").font(.subheadline.weight(.bold)).foregroundStyle(Theme.accent)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Theme.accent.opacity(0.15)))
                Text(title).font(.headline)
            }
            VStack(alignment: .leading, spacing: 12, content: content)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .card(padding: 16)
    }
}

/// A sine wave against the loudest level the iPhone can play (dashed lines). Past it the peaks are
/// cut off: drawn flat in orange, with the lost part faint beyond them.
private struct ClipSketch: View {
    /// Peak level; 1 is the loudest the iPhone can play.
    let amplitude: Double
    let setting: String
    let result: String

    private var clips: Bool { amplitude > 1 }

    var body: some View {
        VStack(spacing: 4) {
            Canvas { ctx, size in
                let mid = size.height / 2
                let limit = size.height * 0.3   // room for the cut-off peaks
                func y(_ v: Double) -> CGFloat { mid - CGFloat(v) * limit }
                var lost = Path(), wave = Path(), cut = Path()
                var cutting = false
                let n = max(Int(size.width), 2)
                for i in 0...n {
                    let x = size.width * CGFloat(i) / CGFloat(n)
                    let v = sin(Double(i) / Double(n) * 4 * .pi) * amplitude   // two cycles
                    let p = CGPoint(x: x, y: y(min(max(v, -1), 1)))
                    if i == 0 {
                        lost.move(to: CGPoint(x: x, y: y(v))); wave.move(to: p)
                    } else {
                        lost.addLine(to: CGPoint(x: x, y: y(v))); wave.addLine(to: p)
                    }
                    if abs(v) > 1 {
                        if cutting { cut.addLine(to: p) } else { cut.move(to: p) }
                        cutting = true
                    } else {
                        cutting = false
                    }
                }
                var lines = Path()
                for v in [1.0, -1.0] {
                    lines.move(to: CGPoint(x: 0, y: y(v)))
                    lines.addLine(to: CGPoint(x: size.width, y: y(v)))
                }
                ctx.stroke(lines, with: .color(.white.opacity(0.3)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                if clips {
                    ctx.stroke(lost, with: .color(.orange.opacity(0.35)), style: StrokeStyle(lineWidth: 1.5, dash: [2, 3]))
                }
                ctx.stroke(wave, with: .color(clips ? .white.opacity(0.7) : Theme.accent), lineWidth: 2)
                ctx.stroke(cut, with: .color(.orange), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
            }
            .frame(height: 64)
            Text(setting).font(.caption).foregroundStyle(.secondary)
            Text(result).font(.caption.weight(.semibold)).foregroundStyle(clips ? Color.orange : Theme.accent)
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.04)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(setting): \(result)")
    }
}
