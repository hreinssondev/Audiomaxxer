import DSPKit
import SwiftUI

struct ProfilesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var renaming: Profile?
    @State private var newName = ""

    var body: some View {
        List {
            Section {
                ForEach(model.profiles) { p in
                    Button {
                        model.activeID = p.id
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).foregroundStyle(.primary)
                                Text(summary(p)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer()
                            if p.id == model.activeID { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                        }
                    }
                    .swipeActions {
                        if model.profiles.count > 1 {
                            Button("Delete", role: .destructive) { model.deleteProfile(p.id) }
                        }
                        Button("Rename") { newName = p.name; renaming = p }.tint(.blue)
                        Button("Duplicate") { model.addProfile(named: p.name + " copy", copying: p) }.tint(.gray)
                    }
                }
            } footer: {
                Text("Swipe a group to rename, duplicate or delete it. Pin a group to an output on the main screen to switch automatically.")
            }
            Section {
                Button("New group", systemImage: "plus") { model.addProfile(named: model.nextProfileName) }
            }
        }
        .navigationTitle("Groups")
        .alert("Rename group", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Save") {
                if let r = renaming, let i = model.profiles.firstIndex(where: { $0.id == r.id }),
                   !newName.trimmingCharacters(in: .whitespaces).isEmpty {
                    model.profiles[i].name = newName
                }
                renaming = nil
            }
        }
    }

    private func summary(_ p: Profile) -> String {
        var parts = p.layers.filter { !$0.isFlat }.map {
            ($0.autoEq.map { "AutoEq: \($0.headphone)" } ?? $0.name) + ($0.enabled ? "" : " (off)")
        }
        if !p.pinnedOutputs.isEmpty { parts.append("for " + p.pinnedOutputs.map(\.name).joined(separator: ", ")) }
        return parts.isEmpty ? "Flat" : parts.joined(separator: " · ")
    }
}

struct DiagnosticsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var io: AudioIO

    var body: some View {
        List {
            Section("Link") {
                LabeledContent("Listening", value: io.listening ? "127.0.0.1:\(MDP_LINK_PORT)" : "no")
                LabeledContent("Extension", value: io.extensionConnected ? "connected" : "not connected")
                LabeledContent("Audio", value: (model.meters?.receiving ?? false) ? "flowing" : "idle")
            }
            Section("Output") {
                LabeledContent("Engine", value: io.running ? "running" : io.status)
                LabeledContent("Route", value: io.routeName)
                LabeledContent("Sample rate", value: String(format: "%.0f Hz (link 48000 Hz)", io.sampleRate))
                LabeledContent("System volume", value: String(format: "%.0f %%", io.outputVolume * 100))
            }
            if let m = model.meters {
                Section("Buffer") {
                    LabeledContent("Buffered", value: String(format: "%.0f ms (target %.0f ms)", m.bufferedMs, m.targetMs))
                    LabeledContent("Clock drift correction", value: String(format: "%+.0f ppm", m.driftPPM))
                    LabeledContent("Dropouts", value: "\(m.underruns)")
                    if let d = io.dsp {
                        LabeledContent("Added latency", value: String(format: "≈ %.0f ms", d.latencyMs(targetMs: m.targetMs)))
                    }
                }
                Section("Levels (last 0.1 s)") {
                    LabeledContent("Input peak", value: dbfs(m.inputPeakDB))
                    LabeledContent("After EQ, before preamp", value: dbfs(m.eqPeakDB))
                    LabeledContent("Bass after EQ (< 120 Hz)", value: dbfs(m.eqBassPeakDB))
                    LabeledContent("Output peak", value: dbfs(m.outputPeakDB))
                    LabeledContent("Limiter", value: String(format: "−%.1f dB", m.limiterReductionDB))
                    LabeledContent("Bass limiter", value: String(format: "−%.1f dB", m.bassLimiterReductionDB))
                }
            }
            if let a = model.adaptiveState {
                Section("Adaptive preamp") {
                    LabeledContent("Learned peak", value: dbfs(a.learnedPeakDB))
                    LabeledContent("Curve peak", value: String(format: "%+.1f dB", a.curvePeakDB))
                    LabeledContent("Applied", value: String(format: "%+.1f dB", a.appliedDB))
                }
            }
        }
        .navigationTitle("Diagnostics")
    }

    private func dbfs(_ v: Double) -> String { v < -150 ? "−∞" : String(format: "%+.1f dBFS", v) }
}

struct SetupView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Turn it on") {
                    step(1, "Open Audiomaxxer once. It keeps running in the background — leave it there (don't swipe it away).")
                    step(2, "Start music in any app (Apple Music, Spotify, Tidal, podcasts…).")
                    step(3, "Open Control Center, long-press the music player, tap the AirPlay icon and choose “Audiomaxxer”. Or use the AirPlay button inside the music app.")
                    step(4, "Sound now plays through Audiomaxxer to your current output (speaker, AirPods, USB DAC). The status card turns green.")
                }
                Section("Good to know") {
                    note("The volume buttons work as usual: they set the volume of your headphones or speaker.")
                    note("To switch headphones, change Audiomaxxer's own output: it follows the normal iPhone output (connect AirPods, plug in a DAC).")
                    note("After restarting the iPhone, choose Audiomaxxer again in step 3.")
                    note("Audio is processed at 48 kHz. Hi-res sources are resampled.")
                    note("Apps showing video (YouTube, Spotify Canvas) may refuse the output; turn Canvas off in Spotify.")
                    note("If Audiomaxxer isn't running, iOS falls back to your previous output after a few seconds.")
                }
            }
            .navigationTitle("Setup")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(.headline).frame(width: 26, height: 26)
                .background(Circle().fill(Color.accentColor.opacity(0.15)))
            Text(text)
        }
    }

    private func note(_ text: String) -> some View {
        Label(text, systemImage: "info.circle").font(.callout)
    }
}

/// Opened from the status line: how to choose Audiomaxxer as the output, with a live status that
/// turns green once audio arrives. iOS only lets the output be picked in Control Center (an
/// in-app route picker drags Audiomaxxer's own audio onto its device and loops), so this guides.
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
