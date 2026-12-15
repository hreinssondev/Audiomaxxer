import DSPKit
import SwiftUI

/// ⋯ → Configs: the current output's saved configs, the same way groups worked (tap one to switch
/// to it; swipe to rename, duplicate or delete), and the other outputs with saved configs. Whenever
/// an output is chosen, its checked config is loaded.
struct ConfigsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var renaming: ConfigRef?

    var body: some View {
        List {
            if let o = model.currentOutput {
                ConfigRows(output: o, renaming: $renaming)
            } else if model.outputUID.isEmpty {
                Section { Text("No output yet.").foregroundStyle(.secondary) }
            } else {
                Section {
                    Button("Save current settings for \(model.outputName)", systemImage: "square.and.arrow.down") {
                        model.saveForCurrentOutput()
                    }
                } header: {
                    Text(model.outputName)
                } footer: {
                    Text("\(model.outputName) then switches to them whenever it's chosen.")
                }
            }
            let others = model.outputs.filter { $0.uid != model.outputUID }
            if !others.isEmpty {
                Section {
                    ForEach(others) { o in
                        NavigationLink {
                            OutputConfigsView(uid: o.uid)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(o.name)
                                Text(o.configs.count == 1 ? o.active.name : "\(o.active.name) · \(o.configs.count) configs")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions {
                            Button("Forget", role: .destructive) { model.forgetOutput(o.uid) }
                        }
                    }
                } header: {
                    Text("Other outputs")
                } footer: {
                    Text("Swipe an output to forget its configs.")
                }
            }
        }
        .navigationTitle("Configs")
        .renameConfigAlert($renaming)
    }
}

/// Another output's configs: the checked one is loaded the next time it is chosen.
private struct OutputConfigsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let uid: String
    @State private var renaming: ConfigRef?

    var body: some View {
        let output = model.outputs.first { $0.uid == uid }
        List {
            if let output { ConfigRows(output: output, renaming: $renaming) }
        }
        .navigationTitle(output?.name ?? "")
        .renameConfigAlert($renaming)
        // Its last config deleted: the output is forgotten.
        .onChange(of: output == nil) { _, gone in if gone { dismiss() } }
    }
}

private struct ConfigRef: Identifiable {
    let uid: String
    let id: UUID
    var name: String
}

/// An output's configs, the checked one first in use, and "New config".
private struct ConfigRows: View {
    @EnvironmentObject private var model: AppModel
    let output: OutputConfigs
    @Binding var renaming: ConfigRef?

    var body: some View {
        Section {
            ForEach(output.configs) { p in
                Button {
                    model.selectConfig(p.id, of: output.uid)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).foregroundStyle(.primary)
                            Text(summary(p)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        if p.id == output.activeID { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                    }
                }
                .swipeActions {
                    Button("Delete", role: .destructive) { model.deleteConfig(p.id, of: output.uid) }
                    Button("Rename") { renaming = ConfigRef(uid: output.uid, id: p.id, name: p.name) }.tint(.blue)
                    Button("Duplicate") { model.addConfig(to: output.uid, copying: p) }.tint(.gray)
                }
            }
        } header: {
            Text(output.name)
        } footer: {
            Text("\(output.name) switches to the checked config whenever it's chosen. Swipe a config to rename, duplicate or delete it.")
        }
        Section {
            Button("New config", systemImage: "plus") { model.addConfig(to: output.uid) }
        }
    }

    private func summary(_ p: Profile) -> String {
        let parts = p.layers.filter { !$0.isFlat }.map {
            ($0.autoEq.map { "AutoEq: \($0.headphone)" } ?? $0.name) + ($0.enabled ? "" : " (off)")
        }
        return parts.isEmpty ? "Flat" : parts.joined(separator: " · ")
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
        content.alert("Rename config", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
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
