import DSPKit
import SwiftUI

/// The second page: what actually leaves MobileDSP. The combined response of every layer (and with
/// the preamp), levels, preamp, output and the layers' on/off switches. Pull down at the top to go
/// back to the EQ page.
struct OutputView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var io: AudioIO
    /// How far past the bottom the EQ page is being pulled (0 = not); the page peeks this much.
    var peek: CGFloat
    var back: () -> Void
    /// Go back to the EQ page with this layer's tab selected.
    var edit: (UUID) -> Void

    static let threshold: CGFloat = 70
    @State private var pullBack: CGFloat = 0

    private var layers: [EQLayer] {
        let l = model.active.layers
        return l.filter { $0.kind != .autoEq } + l.filter { $0.kind == .autoEq }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                backHandle
                header
                CombinedGraph(layers: layers, preampDB: model.bypass ? 0 : model.preampDB,
                              sampleRate: model.outputRate, bypassed: model.bypass)
                    .equatable()
                    .frame(height: 270)
                legend
                stats
                LevelsCard()
                PreampPanel()
                OutputCard()
                layersCard
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 28)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.always, axes: .vertical)
        .onScrollGeometryChange(for: CGFloat.self) { g in
            -(g.contentOffset.y + g.contentInsets.top)
        } action: { _, v in
            pullBack = max(0, v)
        }
        .onScrollPhaseChange { old, new in
            if old == .interacting, new != .interacting, pullBack > Self.threshold { back() }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: pullBack > Self.threshold) { _, armed in armed }
        .background(alignment: .top) {
            UnevenRoundedRectangle(topLeadingRadius: peek > 0 ? 28 : 0, topTrailingRadius: peek > 0 ? 28 : 0,
                                   style: .continuous)
                .fill(Theme.background)
                .overlay(alignment: .top) {
                    Capsule().fill(.white.opacity(peek > 0 ? 0.25 : 0)).frame(width: 40, height: 5).padding(.top, 8)
                }
                .ignoresSafeArea()
        }
    }

    private var backHandle: some View {
        let armed = pullBack > Self.threshold
        return Button(action: back) {
            VStack(spacing: 2) {
                Image(systemName: "chevron.compact.down").font(.title2)
                Text(armed ? "Release for EQ" : "EQ").font(.caption.weight(.semibold))
            }
            .foregroundStyle(armed ? Theme.accent : .secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Back to EQ")
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Combined output").font(.title2.weight(.bold))
                Text("\(io.routeName) · \(String(format: "%g kHz", model.outputRate / 1000))")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button {
                model.bypass.toggle()
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(model.bypass ? Color.secondary : Color.black)
                    .frame(width: 42, height: 42)
                    .background(Circle().fill(model.bypass ? Theme.panel : Theme.accent))
                    .shadow(color: model.bypass ? .clear : Theme.accent.opacity(0.5), radius: 8)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.bypass ? "EQ off" : "EQ on")
        }
        .padding(.horizontal, 2)
    }

    private var legend: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                legendItem(Text("Combined"), line: Theme.accent, dashed: false, width: 3)
                if !model.bypass && abs(model.preampDB) > 0.05 {
                    legendItem(Text("With preamp"), line: .white, dashed: true, width: 1.5)
                }
                ForEach(Array(layers.enumerated()), id: \.element.id) { i, l in
                    if l.enabled && !l.isFlat {
                        legendItem(Text(l.name), line: CombinedGraph.color(i), dashed: false, width: 1.5)
                    }
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private func legendItem(_ label: Text, line: Color, dashed: Bool, width: CGFloat) -> some View {
        HStack(spacing: 6) {
            Canvas { ctx, size in
                var p = Path()
                p.move(to: CGPoint(x: 0, y: size.height / 2))
                p.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                ctx.stroke(p, with: .color(line), style: StrokeStyle(lineWidth: width, lineCap: .round, dash: dashed ? [4, 3] : []))
            }
            .frame(width: 18, height: 6)
            label.font(.caption).foregroundStyle(.secondary)
        }
    }

    private var stats: some View {
        HStack(spacing: 10) {
            stat("HIGHEST BOOST", dbText(model.bypass ? 0 : model.curvePeakDB))
            stat("PREAMP", dbText(model.bypass ? 0 : model.preampDB))
            stat("LATENCY", latency)
        }
    }

    private var latency: String {
        guard let d = io.dsp, let m = model.meters else { return "—" }
        return String(format: "%.0f ms", d.latencyMs(targetMs: m.targetMs))
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(value).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8)
        }
        .card(padding: 12)
    }

    private var layersCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("LAYERS").font(.caption2.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 6)
            ForEach(Array(layers.enumerated()), id: \.element.id) { i, l in
                HStack(spacing: 12) {
                    Button { edit(l.id) } label: {
                        HStack(spacing: 12) {
                            Capsule().fill(CombinedGraph.color(i).opacity(l.enabled && !l.isFlat ? 1 : 0.25))
                                .frame(width: 4, height: 28)
                            Image(systemName: Theme.icon(l.kind)).font(.subheadline).foregroundStyle(.secondary)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(l.name).font(.subheadline).lineLimit(1)
                                    .foregroundStyle(Color.primary.opacity(l.enabled ? 1 : 0.5))
                                Text(summary(l)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    MiniSwitch(isOn: model.layerBinding(l.id).enabled, label: "\(l.name) on")
                }
                .frame(minHeight: 44)
            }
        }
        .card(padding: 16)
    }

    private func summary(_ l: EQLayer) -> String {
        if l.kind == .autoEq { return l.autoEq?.headphone ?? "No headphone chosen" }
        if l.isFlat { return "Flat" }
        let n = l.filters.count
        return "\(n) active band\(n == 1 ? "" : "s")"
    }
}

/// Combined response of all enabled layers (accent), the same with the preamp (white, dashed) and
/// each layer on its own (thin, coloured). Not interactive.
struct CombinedGraph: View, Equatable {
    let layers: [EQLayer]
    let preampDB: Double
    let sampleRate: Double
    let bypassed: Bool

    private static let colors: [Color] = [
        Color(red: 1.00, green: 0.58, blue: 0.26), Color(red: 0.33, green: 0.76, blue: 1.00),
        Color(red: 1.00, green: 0.83, blue: 0.30), Color(red: 0.74, green: 0.52, blue: 1.00),
        Color(red: 0.45, green: 0.88, blue: 0.42), Color(red: 1.00, green: 0.45, blue: 0.68),
    ]

    static func color(_ i: Int) -> Color { colors[i % colors.count] }

    var body: some View {
        Canvas { ctx, size in
            let geo = GraphGeometry(size: size)
            geo.drawBackground(&ctx)
            var plot = ctx
            plot.clip(to: Path(geo.plot.insetBy(dx: 0, dy: -2)))
            let dim = bypassed ? 0.3 : 1.0

            for (i, l) in layers.enumerated() where l.enabled && !l.isFlat {
                plot.stroke(geo.curve(l.filters, sampleRate: sampleRate, count: 160),
                            with: .color(Self.color(i).opacity(0.75 * dim)),
                            style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
            }
            let all = layers.filter(\.enabled).flatMap(\.filters)
            let combined = geo.curve(all, sampleRate: sampleRate)
            plot.fill(geo.filled(combined), with: .linearGradient(
                Gradient(colors: [Theme.accent.opacity(0.2 * dim), Theme.accent.opacity(0.02 * dim)]),
                startPoint: CGPoint(x: 0, y: geo.plot.minY), endPoint: CGPoint(x: 0, y: geo.y(0))))
            plot.stroke(combined, with: .color(Theme.accent.opacity(dim)),
                        style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            if abs(preampDB) > 0.05 {
                plot.stroke(geo.curve(all, sampleRate: sampleRate, offsetDB: preampDB), with: .color(.white.opacity(0.85 * dim)),
                            style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round, dash: [5, 3]))
            }
        }
        .overlay {
            if bypassed {
                Label("EQ off", systemImage: "power")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Capsule().fill(.black.opacity(0.7)))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Combined frequency response of all layers")
    }
}

/// Live peak levels through the chain.
struct LevelsCard: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let m = model.meters
        let on = m?.receiving ?? false
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("LEVELS").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if model.limiterActive {
                    Label("Limiting", systemImage: "waveform.badge.exclamationmark")
                        .font(.caption.weight(.semibold)).foregroundStyle(.orange)
                } else if !on {
                    Text("No audio").font(.caption).foregroundStyle(.secondary)
                }
            }
            row("Input", on ? m?.inputPeakDB : nil)
            row("After EQ", on ? m?.eqPeakDB : nil)
            row("Output", on ? m?.outputPeakDB : nil)
            HStack {
                Text("Limiter").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Text(on ? String(format: "−%.1f dB", m?.limiterReductionDB ?? 0) : "—")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(model.limiterActive ? .orange : .primary)
            }
        }
        .card(padding: 16)
    }

    private func row(_ title: String, _ db: Double?) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.subheadline).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
            LevelMeter(db: db ?? -180).frame(height: 6)
                .animation(.linear(duration: 0.1), value: db ?? -180)
            Text(db.map { $0 < -150 ? "−∞" : String(format: "%+.1f", $0) } ?? "—")
                .font(.subheadline.monospacedDigit()).frame(width: 52, alignment: .trailing)
        }
    }
}
