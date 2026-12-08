import DSPKit
import SwiftUI

struct ParametricView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showImport = false

    private var layer: Binding<ParametricLayer> { model.activeBinding.parametric }

    var body: some View {
        List {
            Section {
                CurveView(bands: layer.wrappedValue.enabled ? layer.wrappedValue.bands.filter(\.enabled) : [],
                          sampleRate: model.outputRate)
                    .frame(height: 150)
                Toggle("Enabled", isOn: layer.enabled)
            }
            Section {
                ForEach(layer.bands) { $band in
                    NavigationLink { BandEditor(band: $band) } label: { BandSummary(band: band) }
                }
                .onDelete { layer.wrappedValue.bands.remove(atOffsets: $0) }
                .onMove { layer.wrappedValue.bands.move(fromOffsets: $0, toOffset: $1) }
                Button("Add band", systemImage: "plus") {
                    layer.wrappedValue.bands.append(EQBand(type: .peak, frequency: 1000, gain: 0, q: 1))
                }
            } header: {
                Text("Bands")
            } footer: {
                Text("Applied after AutoEq. Swipe to delete.")
            }
            Section {
                Button("Import Equalizer APO text…") { showImport = true }
                if let auto = model.active.autoEq {
                    Button("Copy AutoEq filters here") {
                        layer.wrappedValue.bands += auto.bands.map {
                            EQBand(type: $0.type, frequency: $0.frequency, gain: $0.gain, q: $0.q, enabled: $0.enabled)
                        }
                    }
                }
                if !layer.wrappedValue.bands.isEmpty {
                    Button("Remove all", role: .destructive) { layer.wrappedValue.bands.removeAll() }
                }
            }
        }
        .navigationTitle("Parametric EQ")
        .toolbar { EditButton() }
        .sheet(isPresented: $showImport) {
            ImportSheet { bands in layer.wrappedValue.bands += bands }
        }
    }
}

struct BandEditor: View {
    @EnvironmentObject private var model: AppModel
    @Binding var band: EQBand

    var body: some View {
        Form {
            Section {
                CurveView(bands: [band], sampleRate: model.outputRate).frame(height: 140)
            }
            Section {
                Toggle("Enabled", isOn: $band.enabled)
                Picker("Type", selection: $band.type) {
                    ForEach(FilterType.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                LogSlider(title: "Frequency", value: $band.frequency, range: 20...20000, text: freq(band.frequency))
                if band.type.hasGain {
                    VStack(alignment: .leading) {
                        HStack { Text("Gain"); Spacer(); Text(String(format: "%+.1f dB", band.gain)).monospacedDigit() }
                        Slider(value: $band.gain, in: -15...15, step: 0.1)
                    }
                }
                LogSlider(title: "Q", value: $band.q, range: 0.1...10, text: String(format: "%.2f", band.q))
            }
            Section {
                Stepper("Frequency ±1 Hz", onIncrement: { band.frequency = min(20000, band.frequency + 1) },
                        onDecrement: { band.frequency = max(20, band.frequency - 1) })
                if band.type.hasGain {
                    Stepper("Gain ±0.1 dB", onIncrement: { band.gain = min(15, band.gain + 0.1) },
                            onDecrement: { band.gain = max(-15, band.gain - 0.1) })
                }
            }
        }
        .navigationTitle(band.type.label)
    }
}

struct LogSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let text: String

    var body: some View {
        VStack(alignment: .leading) {
            HStack { Text(title); Spacer(); Text(text).monospacedDigit() }
            Slider(value: Binding(
                get: { log(value / range.lowerBound) / log(range.upperBound / range.lowerBound) },
                set: { t in
                    let v = range.lowerBound * pow(range.upperBound / range.lowerBound, t)
                    value = v >= 100 ? v.rounded() : (v * 100).rounded() / 100
                }), in: 0...1)
        }
    }
}

struct ImportSheet: View {
    var onImport: ([EQBand]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text).font(.system(.footnote, design: .monospaced)).frame(minHeight: 220)
                } footer: {
                    Text("Paste Equalizer APO / AutoEq ParametricEQ.txt lines, e.g.\nFilter 1: ON PK Fc 1000 Hz Gain -2.0 dB Q 1.41")
                }
                let parsed = AutoEq.parseParametric(text).bands
                Section { Text("\(parsed.count) filters found").foregroundStyle(.secondary) }
            }
            .navigationTitle("Import")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") {
                        onImport(AutoEq.parseParametric(text).bands)
                        dismiss()
                    }
                    .disabled(AutoEq.parseParametric(text).bands.isEmpty)
                }
            }
            .onAppear { if let s = UIPasteboard.general.string, s.contains("Fc") { text = s } }
        }
    }
}
