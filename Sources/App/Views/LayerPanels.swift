import DSPKit
import SwiftUI

// MARK: - Parametric

struct ParametricPanel: View {
    @Binding var layer: EQLayer
    @Binding var selectedBand: Int
    /// The iPhone is on its side: everything in two low rows.
    var wide = false
    @State private var confirmReset = false

    var body: some View {
        Group {
            if wide { rows } else { column }
        }
        .alert("Reset the parametric EQ?", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) {
                layer.reset()
                selectedBand = 0
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All bands go back to the five flat starting bands. This can't be undone.")
        }
    }

    private var column: some View {
        VStack(spacing: 12) {
            bandStrip
            if layer.bands.indices.contains(selectedBand) {
                BandCard(band: bandBinding(selectedBand), index: selectedBand,
                         canDelete: layer.bands.count > 1, onDelete: removeBand)
            }
            HStack {
                Spacer()
                Button("Reset", systemImage: "arrow.counterclockwise") { confirmReset = true }
                    .disabled(isDefault)
            }
            .font(.footnote)
            .padding(.horizontal, 4)
        }
    }

    /// Bands, filter type and a menu; under them Q, frequency and gain side by side.
    @ViewBuilder private var rows: some View {
        let color = Theme.band(selectedBand)
        if layer.bands.indices.contains(selectedBand) {
            let band = bandBinding(selectedBand)
            VStack(spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    bandStrip
                    FilterTypePicker(type: band.type, tint: color).frame(width: 290, height: 52)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.panel))
                    Menu {
                        Button("Flat", systemImage: "minus") { band.wrappedValue.gain = 0 }
                            .disabled(!band.wrappedValue.type.hasGain || band.wrappedValue.gain == 0)
                        Button("Remove band", systemImage: "trash", role: .destructive, action: removeBand)
                            .disabled(layer.bands.count <= 1)
                        Divider()
                        Button("Reset", systemImage: "arrow.counterclockwise") { confirmReset = true }
                            .disabled(isDefault)
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 52)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.panel))
                    }
                    .accessibilityLabel("Band options")
                }
                HStack(spacing: 8) {
                    Group {
                        QSlider(band: band, tint: color)
                        FrequencySlider(band: band, tint: color)
                        BandGainSlider(band: band, tint: color)
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                    .padding(.bottom, 4)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.panel))
                }
            }
        }
    }

    private func removeBand() {
        layer.bands.remove(at: selectedBand)
        selectedBand = min(selectedBand, layer.bands.count - 1)
    }

    /// The band buttons share the width up to the + button. When they no longer fit at
    /// `minChip` wide the row scrolls, and a new band is scrolled into view at the right.
    private var bandStrip: some View {
        HStack(alignment: .top, spacing: 6) {
            GeometryReader { g in
                let n = CGFloat(max(layer.bands.count, 1))
                let fit = (g.size.width - 6 * (n - 1)) / n
                let w = max(fit, Self.minChip)
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 6) {
                            ForEach(Array(layer.bands.enumerated()), id: \.element.id) { i, b in
                                chip(i, b, width: w).id(b.id)
                            }
                        }
                        .animation(.snappy(duration: 0.25), value: selectedBand)
                        .animation(.snappy(duration: 0.25), value: layer.bands.count)
                    }
                    .scrollDisabled(fit >= Self.minChip)
                    .onChange(of: layer.bands.count) { old, new in
                        guard new > old, let last = layer.bands.last?.id else { return }
                        withAnimation(.snappy) { proxy.scrollTo(last, anchor: .trailing) }
                    }
                }
            }
            .frame(height: 52)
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
                .accessibilityLabel("Add band")
            }
        }
    }

    private static let minChip: CGFloat = 46

    /// Number and frequency. On the selected band the number turns into its on/off switch.
    private func chip(_ i: Int, _ b: EQBand, width: CGFloat) -> some View {
        let sel = i == selectedBand
        let color = b.enabled ? Theme.band(i) : .gray
        let label = Text(freqShort(b.frequency))
            .font(.caption2.monospacedDigit())
            .foregroundStyle(sel ? Color.primary.opacity(b.enabled ? 1 : 0.5) : .secondary)
        return ZStack {
            if sel {
                VStack(spacing: 4) {
                    MiniSwitch(isOn: bandBinding(i).enabled, label: "Band \(i + 1) on", tint: Theme.band(i), height: 24)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                    label
                }
            } else {
                Button { selectedBand = i } label: {
                    VStack(spacing: 4) {
                        Text("\(i + 1)")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(.black.opacity(0.8))
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(color))
                            .transition(.scale(scale: 0.5).combined(with: .opacity))
                        label
                    }
                    .frame(width: width, height: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Band \(i + 1), \(freq(b.frequency))")
                .accessibilityValue(b.enabled ? "On" : "Off")
            }
        }
        .frame(width: width, height: 52)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(sel ? Theme.panelHighlight : Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(sel ? color.opacity(0.9) : .clear, lineWidth: 1.5))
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
    /// Frequency and gain sliders under Q, opened with the arrow beside "Q". Kept for all bands.
    @AppStorage(Self.slidersOpenKey) private var slidersOpen = false

    static let slidersOpenKey = "bandSlidersOpen"
    /// The opened sliders, for scrolling to them.
    static let slidersID = "bandSliders"

    var body: some View {
        let color = Theme.band(index)
        VStack(alignment: .leading, spacing: 14) {
            FilterTypePicker(type: $band.type, tint: color)

            QSlider(band: $band, tint: color, more: $slidersOpen)

            if slidersOpen {
                VStack(spacing: 14) {
                    FrequencySlider(band: $band, tint: color)
                    BandGainSlider(band: $band, tint: color)
                }
                .id(Self.slidersID)
                .transition(.opacity)
            }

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

/// A band's Q; `more` adds the arrow that opens the other two sliders.
struct QSlider: View {
    @Binding var band: EQBand
    var tint: Color
    var more: Binding<Bool>?

    var body: some View {
        ParamSlider(title: "Q", value: $band.q, range: EQBand.qRange, logScale: true,
                    text: String(format: "%.2f", band.q), tint: tint,
                    nudge: { v, d in Snap.q(v * pow(1.05, Double(d))) },
                    snap: Snap.q, more: more, moreLabel: "Frequency and gain sliders")
    }
}

struct FrequencySlider: View {
    @Binding var band: EQBand
    var tint: Color

    var body: some View {
        ParamSlider(title: "Frequency", value: $band.frequency, range: EQBand.frequencyRange, logScale: true,
                    text: freq(band.frequency), tint: tint,
                    nudge: { v, d in Snap.frequency(v * pow(2, Double(d) / 24)) },
                    snap: Snap.frequency)
    }
}

/// Greyed out for pass filters, which have no gain.
struct BandGainSlider: View {
    @Binding var band: EQBand
    var tint: Color

    var body: some View {
        ParamSlider(title: "Gain", value: $band.gain, range: EQBand.gainRange,
                    text: band.type.hasGain ? dbText(band.gain) : "—", tint: tint,
                    nudge: { v, d in Snap.gain(v + 0.1 * Double(d)) },
                    snap: { Snap.gain($0) })
            .disabled(!band.type.hasGain)
            .opacity(band.type.hasGain ? 1 : 0.4)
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
    /// Makes the title row a button that opens and closes more sliders below.
    var more: Binding<Bool>?
    var moreLabel = ""

    var body: some View {
        VStack(spacing: 4) {
            if let more {
                Button { withAnimation(.snappy(duration: 0.25)) { more.wrappedValue.toggle() } } label: {
                    titleRow(open: more.wrappedValue)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, -8)  // a taller tap area, the same layout
                .sensoryFeedback(.selection, trigger: more.wrappedValue)
                .accessibilityLabel(moreLabel)
                .accessibilityValue(more.wrappedValue ? "Shown" : "Hidden")
            } else {
                titleRow(open: nil)
            }
            HStack(spacing: 8) {
                step("minus", -1)
                SmallSlider(value: position, tint: tint)
                    .accessibilityElement()
                    .accessibilityLabel(title)
                    .accessibilityValue(text)
                    .accessibilityAdjustableAction { dir in
                        let d = dir == .increment ? 1 : dir == .decrement ? -1 : 0
                        guard d != 0 else { return }
                        value = min(max(nudge(value, d), range.lowerBound), range.upperBound)
                    }
                step("plus", 1)
            }
        }
    }

    /// `open` nil: no arrow.
    private func titleRow(open: Bool?) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            if let open {
                Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            Spacer()
            Text(text).font(.subheadline.monospacedDigit().weight(.semibold))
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
    /// The iPhone is on its side: all faders in one row, the buttons beside them.
    var wide = false
    @State private var confirmReset = false

    private var rows: [[Int]] {
        let n = layer.kind.graphicFrequencies.count
        return n > 16 ? [Array(0..<(n / 2)), Array((n / 2)..<n)] : [Array(0..<n)]
    }

    var body: some View {
        Group {
            if wide { row } else { column }
        }
        .alert("Reset the graphic EQ?", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) { layer.reset() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All bands go back to 0 dB. This can't be undone.")
        }
    }

    private var resetButton: some View {
        Button("Reset", systemImage: "arrow.counterclockwise") { confirmReset = true }
            .font(.footnote)
            .disabled(layer.isFlat)
    }

    private var row: some View {
        let n = layer.kind.graphicFrequencies.count
        return HStack(spacing: 10) {
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(0..<n, id: \.self) { i in fader(i, compact: n > 16, height: n > 16 ? 124 : 108) }
            }
            VStack(alignment: .trailing) {
                GraphicSizePicker(layer: $layer)
                Spacer(minLength: 0)
                resetButton
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .card(padding: 10)
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Compact, close to the card's top, so the faders sit higher.
            HStack {
                Text("BANDS").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                GraphicSizePicker(layer: $layer)
            }
            .padding(.top, -10)
            .padding(.bottom, -6)
            ForEach(rows, id: \.self) { row in
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(row, id: \.self) { i in
                        fader(i, compact: rows.count > 1, height: rows.count > 1 ? 110 : 150)
                    }
                }
            }
            HStack {
                Text("Use the faders. ±12 dB.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                resetButton
            }
        }
        .card(padding: 16)
    }

    private func fader(_ i: Int, compact: Bool, height: CGFloat) -> some View {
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
                .frame(height: height)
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
    var choose: () -> Void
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
                    Button("Remove", systemImage: "xmark.circle", role: .destructive, action: remove)
                }
                .font(.footnote)
                VStack(spacing: 6) {
                    ForEach(layer.bands) { BandSummary(band: $0) }
                }
                Text("The Gain slider sets the gain for all EQs together; the file’s preamp is only shown for reference.")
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

/// BS2B crossfeed, set up like the Luxsin X8's in EQmaster: a switch and one of three types.
struct CrossfeedPanel: View {
    @Binding var layer: EQLayer

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: $layer.enabled) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Crossfeed").font(.subheadline)
                    Text("Feeds some of each channel to the other ear, as speakers do")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .tint(Theme.accent)

            VStack(alignment: .leading, spacing: 6) {
                Text("TYPE").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(CrossfeedPreset.allCases, id: \.self) { p in
                    let sel = p == layer.crossfeedPreset
                    Button { layer.crossfeedPreset = p } label: {
                        HStack {
                            Text(p.label).font(.subheadline)
                            Spacer()
                            if sel { Image(systemName: "checkmark").font(.subheadline.weight(.semibold)) }
                        }
                        .foregroundStyle(sel ? Theme.accent : .primary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(sel ? Theme.accent.opacity(0.16) : Color.white.opacity(0.04)))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(sel ? Theme.accent.opacity(0.6) : .clear, lineWidth: 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(sel ? .isSelected : [])
                }
            }
            // As in EQmaster: the type can be chosen while crossfeed is on.
            .disabled(!layer.enabled)
            .opacity(layer.enabled ? 1 : 0.45)
            .sensoryFeedback(.selection, trigger: layer.crossfeedPreset)

            Text("BS2B: the other channel's bass reaches each ear, lowered by the level shown and rolled off above the cut-off frequency. Relax is the strongest.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .card(padding: 16)
    }
}

/// A slider with a small round thumb (the system one is a large capsule). Drag anywhere on it:
/// the value moves with the finger from where it was, so a touch alone never jumps it.
struct SmallSlider: View {
    /// 0...1
    @Binding var value: Double
    var tint: Color
    var thumb: CGFloat = 18
    var track: CGFloat = 4

    @State private var start: Double?

    var body: some View {
        GeometryReader { g in
            let w = max(g.size.width - thumb, 1)
            let x = CGFloat(min(max(value, 0), 1)) * w
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12)).frame(height: track)
                Capsule().fill(tint).frame(width: x + thumb / 2, height: track)
                Circle().fill(.white)
                    .frame(width: thumb, height: thumb)
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    .scaleEffect(start == nil ? 1 : 1.25)
                    .offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { v in
                    if start == nil { start = value }
                    value = min(max((start ?? value) + Double(v.translation.width / w), 0), 1)
                }
                .onEnded { _ in start = nil })
        }
        .frame(height: 30)
        .animation(.easeOut(duration: 0.12), value: start == nil)
    }
}
