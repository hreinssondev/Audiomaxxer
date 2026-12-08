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
                Text("Swipe a profile to rename, duplicate or delete it. Pin a profile to an output on the main screen to switch automatically.")
            }
            Section {
                Button("New profile", systemImage: "plus") { model.addProfile(named: "Profile \(model.profiles.count + 1)") }
            }
        }
        .navigationTitle("Profiles")
        .alert("Rename profile", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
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
        var parts: [String] = []
        if let a = p.autoEq { parts.append("AutoEq: \(a.headphone)\(a.enabled ? "" : " (off)")") }
        if !p.parametric.bands.isEmpty { parts.append("\(p.parametric.bands.count) parametric") }
        if !p.graphic.isFlat { parts.append("graphic") }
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
                    LabeledContent("Output peak", value: dbfs(m.outputPeakDB))
                    LabeledContent("Limiter", value: String(format: "−%.1f dB", m.limiterReductionDB))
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
                    step(1, "Open MobileDSP once. It keeps running in the background — leave it there (don't swipe it away).")
                    step(2, "Start music in any app (Apple Music, Spotify, Tidal, podcasts…).")
                    step(3, "Open Control Center, long-press the music player, tap the AirPlay icon and choose “MobileDSP”. Or use the AirPlay button inside the music app.")
                    step(4, "Sound now plays through MobileDSP to your current output (speaker, AirPods, USB DAC). The status card turns green.")
                }
                Section("Good to know") {
                    note("The volume buttons work as usual: they set the volume of your headphones or speaker.")
                    note("To switch headphones, change MobileDSP's own output: it follows the normal iPhone output (connect AirPods, plug in a DAC).")
                    note("After restarting the iPhone, choose MobileDSP again in step 3.")
                    note("Audio is processed at 48 kHz. Hi-res sources are resampled.")
                    note("Apps showing video (YouTube, Spotify Canvas) may refuse the output; turn Canvas off in Spotify.")
                    note("If MobileDSP isn't running, iOS falls back to your previous output after a few seconds.")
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
