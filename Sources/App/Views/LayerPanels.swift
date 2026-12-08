import DSPKit
import SwiftUI

// MARK: - Parametric

struct ParametricPanel: View {
    @Binding var layer: EQLayer
    @Binding var selectedBand: Int
    var onImport: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            bandStrip
            if layer.bands.indices.contains(selectedBand) {
                BandCard(band: bandBinding(selectedBand), index: selectedBand,
                         canDelete: layer.bands.count > 1) {
                    layer.bands.remove(at: selectedBand)
                    selectedBand = min(selectedBand, layer.bands.count - 1)
                }
            }
            HStack {
                Button("Import Equalizer APO…", systemImage: "square.and.arrow.down", action: onImport)
                Spacer()
                Button("Reset", systemImage: "arrow.counterclockwise") {
                    layer.reset()
                    selectedBand = 0
                }
                .disabled(isDefault)
            }
            .font(.footnote)
            .padding(.horizontal, 4)
        }
    }

    private var bandStrip: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(layer.bands.enumerated()), id: \.element.id) { i, b in
                        Button { selectedBand = i } label: { chip(i, b) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 2)
            }
            if layer.bands.count < EQLayer.maxParametricBands {
                Button {
                    layer.bands.append(EQBand(type: .peak, frequency: freeFrequency, gain: 0, q: 1))
                    selectedBand = layer.bands.count - 1
                } label: {
                    Image(systemName: "plus")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 52)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.panel))
                }
                .buttonStyle(.plain)
                .padding(.leading, 6)
                .accessibilityLabel("Add band")
            }
        }
    }

    private func chip(_ i: Int, _ b: EQBand) -> some View {
        let sel = i == selectedBand
        let color = b.enabled ? Theme.band(i) : .gray
        return VStack(spacing: 4) {
            Text("\(i + 1)")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(.black.opacity(0.8))
                .frame(width: 24, height: 24)
                .background(Circle().fill(color))
            Text(freqShort(b.frequency))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(sel ? .primary : .secondary)
        }
        .frame(width: 50, height: 52)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(sel ? Theme.panelHighlight : Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(sel ? color.opacity(0.9) : .clear, lineWidth: 1.5))
        .accessibilityLabel("Band \(i + 1), \(freq(b.frequency))")
    }

    /// Survives the band being removed while a view still holds the binding.
    private func bandBinding(_ i: Int) -> Binding<EQBand> {
        let fallback = layer.bands.indices.contains(i) ? layer.bands[i] : EQBand(type: .peak, frequency: 1000, gain: 0, q: 1)
        return Binding(get: { layer.bands.indices.contains(i) ? layer.bands[i] : fallback },
                       set: { if layer.bands.indices.contains(i) { layer.bands[i] = $0 } })
    }

    private var isDefault: Bool {
        let d = EQLayer.defaultParametricBands
        return layer.bands.count == d.count && zip(layer.bands, d).allSatisfy {
            $0.type == $1.type && $0.frequency == $1.frequency && $0.gain == $1.gain && $0.q == $1.q
                && $0.enabled == $1.enabled
        }
    }

    /// A frequency for a new band, in the widest gap between the existing ones.
    private var freeFrequency: Double {
        let logs = ([20.0, 20000] + layer.bands.map(\.frequency)).map { log($0) }.sorted()
        var best = (gap: 0.0, mid: log(1000.0))
        for (a, b) in zip(logs, logs.dropFirst()) where b - a > best.gap { best = (b - a, (a + b) / 2) }
        return Snap.frequency(exp(best.mid))
    }
}

struct BandCard: View {
    @Binding var band: EQBand
    let index: Int
    let canDelete: Bool
    var onDelete: () -> Void

    var body: some View {
        let color = Theme.band(index)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Circle().fill(band.enabled ? color : .gray).frame(width: 10, height: 10)
                Text("Band \(index + 1)").font(.headline)
                Spacer()
                Toggle("Band on", isOn: $band.enabled).labelsHidden().tint(color)
            }

            FilterTypePicker(type: $band.type, tint: color)

            ParamSlider(title: "Frequency", value: $band.frequency, range: EQBand.frequencyRange, logScale: true,
                        text: freq(band.frequency), tint: color,
                        nudge: { v, d in Snap.frequency(v * pow(2, Double(d) / 24)) },
                        snap: Snap.frequency)
            ParamSlider(title: "Gain", value: $band.gain, range: EQBand.gainRange,
                        text: band.type.hasGain ? dbText(band.gain) : "—", tint: color,
                        nudge: { v, d in Snap.gain(v + 0.1 * Double(d)) },
                        snap: { Snap.gain($0) })
                .disabled(!band.type.hasGain)
                .opacity(band.type.hasGain ? 1 : 0.4)
            ParamSlider(title: "Q", value: $band.q, range: EQBand.qRange, logScale: true,
                        text: String(format: "%.2f", band.q), tint: color,
                        nudge: { v, d in Snap.q(v * pow(1.05, Double(d))) },
                        snap: Snap.q)

            HStack {
                Button("Flat", systemImage: "minus") { band.gain = 0 }
                    .disabled(!band.type.hasGain || band.gain == 0)
                Spacer()
                if canDelete {
                    Button("Remove band", systemImage: "trash", role: .destructive, action: onDelete)
                }
            }
            .font(.footnote)
        }
        .card(padding: 16)
    }
}

struct FilterTypePicker: View {
    @Binding var type: FilterType
    var tint: Color

    var body: some View {
        HStack(spacing: 6) {
            ForEach(FilterType.allCases, id: \.self) { t in
                let sel = t == type
                Button { type = t } label: {
                    VStack(spacing: 5) {
                        FilterShapeIcon(type: t).frame(width: 34, height: 16)
                        Text(t.shortLabel).font(.system(size: 10, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(sel ? tint : .secondary)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(sel ? tint.opacity(0.16) : Color.white.opacity(0.04)))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(sel ? tint.opacity(0.6) : .clear, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t.label)
                .accessibilityAddTraits(sel ? .isSelected : [])
            }
        }
        .sensoryFeedback(.selection, trigger: type)
    }
}

/// Label, value, and a slider between − and + buttons (hold to repeat).
struct ParamSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var logScale = false
    let text: String
    var tint: Color
    /// New value one step up (+1) or down (−1).
    let nudge: (Double, Int) -> Double
    let snap: (Double) -> Double

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(title).font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Text(text).font(.subheadline.monospacedDigit().weight(.semibold))
            }
            HStack(spacing: 8) {
                step("minus", -1)
                Slider(value: position, in: 0...1).tint(tint)
                step("plus", 1)
            }
        }
    }

    private var position: Binding<Double> {
        Binding(
            get: {
                let v = min(max(value, range.lowerBound), range.upperBound)
                return logScale ? log(v / range.lowerBound) / log(range.upperBound / range.lowerBound)
                                : (v - range.lowerBound) / (range.upperBound - range.lowerBound)
            },
            set: { t in
                let v = logScale ? range.lowerBound * pow(range.upperBound / range.lowerBound, t)
                                 : range.lowerBound + t * (range.upperBound - range.lowerBound)
                value = snap(v)
            })
    }

    private func step(_ symbol: String, _ dir: Int) -> some View {
        Button {
            value = min(max(nudge(value, dir), range.lowerBound), range.upperBound)
        } label: {
            Image(systemName: symbol)
                .font(.caption.weight(.bold))
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.white.opacity(0.07)))
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel("\(title) \(dir > 0 ? "up" : "down")")
    }
}

// MARK: - Graphic

struct GraphicPanel: View {
    @Binding var layer: EQLayer

    private var rows: [[Int]] {
        let n = layer.kind.graphicFrequencies.count
        return n > 16 ? [Array(0..<(n / 2)), Array((n / 2)..<n)] : [Array(0..<n)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(rows, id: \.self) { row in
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(row, id: \.self) { i in fader(i, compact: rows.count > 1) }
                }
            }
            HStack {
                Text("Draw on the graph or use the faders. ±12 dB.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Flat", systemImage: "arrow.counterclockwise") { layer.reset() }
                    .font(.footnote)
                    .disabled(layer.isFlat)
            }
        }
        .card(padding: 16)
    }

    private func fader(_ i: Int, compact: Bool) -> some View {
        let f = layer.kind.graphicFrequencies[i]
        return VStack(spacing: 5) {
            if !compact {
                Text(String(format: "%+.1f", layer.gains[i]))
                    .font(.system(size: 9, weight: .medium).monospacedDigit())
                    .foregroundStyle(abs(layer.gains[i]) < 0.05 ? .secondary : .primary)
            }
            VerticalSlider(value: Binding(get: { layer.gains.indices.contains(i) ? layer.gains[i] : 0 },
                                          set: { if layer.gains.indices.contains(i) { layer.gains[i] = $0 } }),
                           range: LayerKind.graphicRange, knob: compact ? 14 : 20)
                .frame(height: compact ? 110 : 150)
            Text(freqShort(f))
                .font(.system(size: compact ? 7.5 : 9, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(freq(f))
        .accessibilityValue(dbText(layer.gains[i]))
        .accessibilityAdjustableAction { dir in
            let step = dir == .increment ? 0.5 : -0.5
            layer.gains[i] = Snap.gain(layer.gains[i] + step, range: LayerKind.graphicRange, step: 0.5)
        }
    }
}

struct VerticalSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var knob: CGFloat = 20

    var body: some View {
        GeometryReader { g in
            let h = g.size.height - knob
            let t = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            let y = knob / 2 + h * (1 - t)
            let mid = knob / 2 + h / 2
            ZStack(alignment: .top) {
                Capsule().fill(Color.white.opacity(0.08)).frame(width: 3)
                    .padding(.vertical, knob / 2)
                    .frame(maxWidth: .infinity)
                Rectangle().fill(Theme.accent)
                    .frame(width: 3, height: abs(y - mid))
                    .offset(y: min(y, mid))
                    .frame(maxWidth: .infinity)
                Circle().fill(Color(white: 0.92))
                    .overlay(Circle().stroke(Theme.accent, lineWidth: 2))
                    .frame(width: knob, height: knob)
                    .offset(y: y - knob / 2)
                    .frame(maxWidth: .infinity)
            }
            .contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { d in
                let tt = 1 - min(max((d.location.y - knob / 2) / max(h, 1), 0), 1)
                let v = range.lowerBound + tt * (range.upperBound - range.lowerBound)
                value = Snap.gain(v, range: range, step: 0.5)
            })
        }
    }
}

// MARK: - AutoEq

struct AutoEqPanel: View {
    let layer: EQLayer
    let canEdit: Bool
    var choose: () -> Void
    var editAsParametric: () -> Void
    var remove: () -> Void

    var body: some View {
        if let a = layer.autoEq {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: "headphones").font(.title2).foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.headphone).font(.headline)
                        Text("Measured by \(a.source) · file preamp \(dbText(a.filePreampDB))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("Other headphone", systemImage: "magnifyingglass", action: choose)
                    Spacer()
                    Button("Edit as parametric", systemImage: "slider.horizontal.3", action: editAsParametric)
                        .disabled(!canEdit)
                }
                .font(.footnote)
                VStack(spacing: 6) {
                    ForEach(layer.bands) { BandSummary(band: $0) }
                }
                Button("Remove headphone", systemImage: "xmark.circle", role: .destructive, action: remove)
                    .font(.footnote)
                Text("MobileDSP sets its own preamp for all layers together; the file's preamp is only shown for reference. Edit as parametric moves the filters into a new parametric layer.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .card(padding: 16)
        } else {
            VStack(spacing: 14) {
                Image(systemName: "headphones")
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .padding(.top, 6)
                Text("Correct your headphones").font(.headline)
                Text("AutoEq brings your headphone to a neutral target. More than 8,000 models, measured by oratory1990, crinacle, Rtings and others.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button(action: choose) {
                    Label("Choose your headphone", systemImage: "magnifyingglass")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 46)
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.black)
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .card(padding: 18)
        }
    }
}

struct BandSummary: View {
    let band: EQBand
    var body: some View {
        HStack {
            Text(band.type.shortLabel).frame(width: 72, alignment: .leading)
            Text(freq(band.frequency)).monospacedDigit().frame(width: 72, alignment: .trailing)
            Text(band.type.hasGain ? dbText(band.gain) : "").monospacedDigit().frame(width: 70, alignment: .trailing)
            Spacer()
            Text(String(format: "Q %.2f", band.q)).monospacedDigit().foregroundStyle(.secondary)
        }
        .font(.footnote)
        .opacity(band.enabled ? 1 : 0.4)
    }
}

// MARK: - Import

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
                    Text("Paste Equalizer APO / AutoEq ParametricEQ.txt lines, e.g.\nFilter 1: ON PK Fc 1000 Hz Gain -2.0 dB Q 1.41\nThe filters replace this layer's bands (up to \(EQLayer.maxParametricBands)).")
                }
                let parsed = AutoEq.parseParametric(text).bands
                Section { Text("\(parsed.count) filters found").foregroundStyle(.secondary) }
            }
            .navigationTitle("Import")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") {
                        onImport(Array(AutoEq.parseParametric(text).bands.prefix(EQLayer.maxParametricBands)))
                        dismiss()
                    }
                    .disabled(AutoEq.parseParametric(text).bands.isEmpty)
                }
            }
            .onAppear { if let s = UIPasteboard.general.string, s.contains("Fc") { text = s } }
        }
    }
}
