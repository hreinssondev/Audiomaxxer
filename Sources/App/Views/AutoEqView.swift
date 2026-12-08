import DSPKit
import SwiftUI

struct AutoEqView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List {
            Section {
                CurveView(bands: model.active.autoEq?.bands.filter(\.enabled) ?? [], sampleRate: model.outputRate)
                    .frame(height: 150)
            }
            if let layer = model.active.autoEq {
                Section {
                    Toggle("Enabled", isOn: Binding(get: { model.active.autoEq?.enabled ?? false },
                                                   set: { model.active.autoEq?.enabled = $0 }))
                    LabeledContent("Headphone", value: layer.headphone)
                    LabeledContent("Measured by", value: layer.source)
                    LabeledContent("File preamp", value: String(format: "%+.1f dB", layer.filePreampDB))
                    NavigationLink("Choose another headphone") { AutoEqSearchView() }
                    Button("Remove", role: .destructive) { model.active.autoEq = nil }
                } footer: {
                    Text("MobileDSP computes its own preamp for all layers together, so the file's preamp is only shown for reference.")
                }
                Section("Filters") {
                    ForEach(layer.bands) { b in BandSummary(band: b) }
                }
            } else {
                Section {
                    NavigationLink("Choose your headphone") { AutoEqSearchView() }
                } footer: {
                    Text("Corrections from AutoEq (github.com/jaakkopasanen/AutoEq) bring your headphone to a neutral target. Over 8,000 models measured by oratory1990, crinacle, Rtings and others.")
                }
            }
        }
        .navigationTitle("AutoEq")
    }
}

struct AutoEqSearchView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var catalog = AutoEqCatalog.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var fetching: String?
    @State private var error: String?

    var body: some View {
        List {
            if catalog.loading && catalog.entries.isEmpty {
                HStack { ProgressView(); Text("Loading catalogue…").foregroundStyle(.secondary) }
            }
            if let e = catalog.error ?? error {
                Text(e).foregroundStyle(.red).font(.footnote)
            }
            ForEach(AutoEq.search(catalog.entries, query: query)) { entry in
                Button {
                    Task { await choose(entry) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name).foregroundStyle(.primary)
                            Text(entry.source).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if fetching == entry.id { ProgressView() }
                    }
                }
                .disabled(fetching != nil)
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Headphone model")
        .navigationTitle("Headphones")
        .task { await catalog.load() }
        .refreshable { await catalog.load(force: true) }
    }

    private func choose(_ entry: AutoEq.Entry) async {
        fetching = entry.id
        defer { fetching = nil }
        do {
            let layer = try await catalog.preset(for: entry)
            model.active.autoEq = layer
            dismiss()
        } catch {
            self.error = "Could not load \(entry.name): \(error.localizedDescription)"
        }
    }
}

struct BandSummary: View {
    let band: EQBand
    var body: some View {
        HStack {
            Text(band.type.label).frame(width: 80, alignment: .leading)
            Text(freq(band.frequency)).monospacedDigit().frame(width: 70, alignment: .trailing)
            if band.type.hasGain {
                Text(String(format: "%+.1f dB", band.gain)).monospacedDigit().frame(width: 70, alignment: .trailing)
            } else {
                Spacer().frame(width: 70)
            }
            Text(String(format: "Q %.2f", band.q)).monospacedDigit().foregroundStyle(.secondary)
        }
        .font(.callout)
        .opacity(band.enabled ? 1 : 0.4)
    }
}

func freq(_ f: Double) -> String {
    f >= 1000 ? String(format: f >= 10000 ? "%.1f kHz" : "%.2f kHz", f / 1000) : String(format: "%.0f Hz", f)
}
