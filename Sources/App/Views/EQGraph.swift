import DSPKit
import SwiftUI

/// Maps frequency (log, 20 Hz–20 kHz) and gain (linear, ±range) to the plot area.
struct GraphGeometry {
    static let range = 18.0
    let size: CGSize
    let plot: CGRect

    init(size: CGSize) {
        self.size = size
        plot = CGRect(x: 18, y: 16, width: max(size.width - 36, 1), height: max(size.height - 38, 1))
    }

    func x(_ f: Double) -> CGFloat { plot.minX + CGFloat(log(f / 20) / log(1000)) * plot.width }
    func f(_ x: CGFloat) -> Double { 20 * pow(1000, Double((x - plot.minX) / plot.width)) }
    func y(_ db: Double) -> CGFloat {
        plot.minY + CGFloat(0.5 - min(max(db, -Self.range), Self.range) / (2 * Self.range)) * plot.height
    }
    func db(_ y: CGFloat) -> Double { (0.5 - Double((y - plot.minY) / plot.height)) * 2 * Self.range }

    private static let gridF: [Double] = [20, 30, 40, 50, 60, 70, 80, 90, 100, 200, 300, 400, 500, 600, 700, 800, 900,
                                          1000, 2000, 3000, 4000, 5000, 6000, 7000, 8000, 9000, 10000, 20000]
    private static let majorF: Set<Double> = [100, 1000, 10000]
    private static let labelF: [(Double, String)] = [(50, "50"), (100, "100"), (200, "200"), (500, "500"),
                                                     (1000, "1k"), (2000, "2k"), (5000, "5k"), (10000, "10k")]

    /// Panel, grid and axis labels.
    func drawBackground(_ ctx: inout GraphicsContext) {
        let bg = RoundedRectangle(cornerRadius: 22, style: .continuous).path(in: CGRect(origin: .zero, size: size))
        ctx.fill(bg, with: .linearGradient(Gradient(colors: [Theme.graphTop, Theme.graphBottom]),
                                           startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
        ctx.stroke(bg, with: .color(.white.opacity(0.06)), lineWidth: 1)

        var minor = Path(), major = Path()
        for f in Self.gridF {
            let top = CGPoint(x: x(f), y: plot.minY), bottom = CGPoint(x: x(f), y: plot.maxY)
            if Self.majorF.contains(f) {
                major.move(to: top); major.addLine(to: bottom)
            } else {
                minor.move(to: top); minor.addLine(to: bottom)
            }
        }
        for db in stride(from: -Self.range, through: Self.range, by: 6) where db != 0 {
            major.move(to: CGPoint(x: plot.minX, y: y(db)))
            major.addLine(to: CGPoint(x: plot.maxX, y: y(db)))
        }
        ctx.stroke(minor, with: .color(.white.opacity(0.035)), lineWidth: 0.5)
        ctx.stroke(major, with: .color(.white.opacity(0.08)), lineWidth: 0.6)
        var zero = Path()
        zero.move(to: CGPoint(x: plot.minX, y: y(0)))
        zero.addLine(to: CGPoint(x: plot.maxX, y: y(0)))
        ctx.stroke(zero, with: .color(.white.opacity(0.22)), lineWidth: 0.8)

        for (f, label) in Self.labelF {
            ctx.draw(Text(label).font(.system(size: 9, weight: .medium)).foregroundStyle(.white.opacity(0.35)),
                     at: CGPoint(x: x(f), y: plot.maxY + 10), anchor: .center)
        }
        for db in [-12.0, -6, 6, 12] {
            ctx.draw(Text(db > 0 ? "+\(Int(db))" : "\(Int(db))").font(.system(size: 8, weight: .medium))
                        .foregroundStyle(.white.opacity(0.3)),
                     at: CGPoint(x: plot.minX + 2, y: y(db) - 6), anchor: .leading)
        }
    }

    /// Response of `bands` (plus `offsetDB`) as a line across the plot.
    func curve(_ bands: [EQBand], sampleRate: Double, offsetDB: Double = 0, count: Int = 220) -> Path {
        let pts = EQCurve(bands: bands, sampleRate: sampleRate).points(count: count)
        var p = Path()
        for (i, pt) in pts.enumerated() {
            let c = CGPoint(x: x(pt.f), y: y(pt.db + offsetDB))
            if i == 0 { p.move(to: c) } else { p.addLine(to: c) }
        }
        return p
    }

    /// `curve` closed down to the 0 dB line, for fills.
    func filled(_ curve: Path) -> Path {
        var p = curve
        let end = curve.currentPoint ?? CGPoint(x: plot.maxX, y: y(0))
        p.addLine(to: CGPoint(x: end.x, y: y(0)))
        p.addLine(to: CGPoint(x: plot.minX, y: y(0)))
        p.closeSubpath()
        return p
    }
}

/// The big frequency-response graph. Parametric layers: drag a numbered point to move its band
/// (left/right = frequency, up/down = gain), pinch to change its Q. Graphic layers: draw over the
/// graph to set the bands. AutoEq layers are shown but not edited here.
struct EQGraph: View {
    @Binding var layer: EQLayer
    /// All enabled EQs together; always drawn, as a dashed white line on top.
    var total: [EQBand]
    var sampleRate: Double
    var bypassed: Bool
    @Binding var selectedBand: Int

    private enum DragState {
        case band(index: Int, startFrequency: Double, startGain: Double)
        case graphic(last: (index: Int, gain: Double)?)
        case ignored
    }

    @State private var drag: DragState?
    @State private var pinchStartQ: Double?
    @State private var readout: String?

    var body: some View {
        GeometryReader { g in
            let geo = GraphGeometry(size: g.size)
            Canvas { ctx, _ in draw(&ctx, geo) }
                .contentShape(Rectangle())
                .gesture(dragGesture(geo))
                .simultaneousGesture(pinchGesture)
        }
        .overlay(alignment: .top) {
            if let readout {
                Text(readout)
                    .font(.footnote.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(.black.opacity(0.75)))
                    .overlay(Capsule().stroke(.white.opacity(0.12)))
                    .padding(.top, 8)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if bypassed {
                Label("EQ off", systemImage: "power")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Capsule().fill(.black.opacity(0.7)))
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.15), value: readout == nil)
        .sensoryFeedback(.selection, trigger: selectedBand)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(layer.name) frequency response")
    }

    // MARK: - Drawing

    private func curvePath(_ bands: [EQBand], _ geo: GraphGeometry, count: Int = 220) -> Path {
        geo.curve(bands, sampleRate: sampleRate, count: count)
    }

    private func filled(_ curve: Path, _ geo: GraphGeometry) -> Path { geo.filled(curve) }

    private func draw(_ ctx: inout GraphicsContext, _ geo: GraphGeometry) {
        geo.drawBackground(&ctx)

        var plotCtx = ctx
        plotCtx.clip(to: Path(geo.plot.insetBy(dx: 0, dy: -2)))
        let dim = bypassed ? 0.35 : 1.0
        let layerOn = layer.enabled
        let layerAlpha = (layerOn ? 1.0 : 0.35) * dim

        // Each band's own contribution, tinted (parametric / AutoEq).
        if !layer.kind.isGraphic {
            for (i, b) in layer.bands.enumerated() where b.enabled && (!b.type.hasGain || abs(b.gain) >= 0.05) {
                let sel = i == selectedBand && layer.kind == .parametric
                let color = layer.kind == .autoEq ? Theme.accent : Theme.band(i)
                plotCtx.fill(filled(curvePath([b], geo, count: 120), geo),
                             with: .color(color.opacity((sel ? 0.22 : 0.08) * layerAlpha)))
            }
        }

        // Graphic bars
        if layer.kind.isGraphic {
            let fs = layer.kind.graphicFrequencies
            let w: CGFloat = layer.kind == .graphic10 ? 7 : 3.5
            for (i, f) in fs.enumerated() where i < layer.gains.count {
                let y0 = geo.y(0), y1 = geo.y(layer.gains[i])
                let r = CGRect(x: geo.x(f) - w / 2, y: min(y0, y1), width: w, height: max(abs(y1 - y0), 1.5))
                plotCtx.fill(RoundedRectangle(cornerRadius: w / 2).path(in: r),
                             with: .color(Theme.accent.opacity(0.55 * layerAlpha)))
            }
        }

        // Layer curve
        let curve = curvePath(layer.filters, geo)
        plotCtx.fill(filled(curve, geo), with: .linearGradient(
            Gradient(colors: [Theme.accent.opacity(0.22 * layerAlpha), Theme.accent.opacity(0.02 * layerAlpha)]),
            startPoint: CGPoint(x: 0, y: geo.plot.minY), endPoint: CGPoint(x: 0, y: geo.y(0))))
        plotCtx.stroke(curve, with: .color(Theme.accent.opacity(layerAlpha)),
                       style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))

        // Everything together
        plotCtx.stroke(curvePath(total, geo), with: .color(.white.opacity(0.85 * dim)),
                       style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round, dash: [5, 3]))
        drawLegend(&ctx, geo, dim: dim)

        // Points
        guard layer.kind == .parametric else { return }
        for (i, b) in layer.bands.enumerated() {
            let c = point(b, geo)
            let sel = i == selectedBand
            let color = b.enabled ? Theme.band(i) : Color.gray
            let r: CGFloat = sel ? 12 : 10
            if sel {
                ctx.fill(Circle().path(in: CGRect(x: c.x - 20, y: c.y - 20, width: 40, height: 40)),
                         with: .color(color.opacity(0.25 * dim)))
            }
            let rect = CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
            ctx.fill(Circle().path(in: rect), with: .color(color.opacity(layerAlpha)))
            if sel { ctx.stroke(Circle().path(in: rect), with: .color(.white.opacity(dim)), lineWidth: 2) }
            ctx.draw(Text("\(i + 1)").font(.system(size: sel ? 12 : 11, weight: .bold, design: .rounded))
                        .foregroundStyle(.black.opacity(0.8)),
                     at: c, anchor: .center)
        }
    }

    /// "- - Combined" in the top right corner, naming the dashed line.
    private func drawLegend(_ ctx: inout GraphicsContext, _ geo: GraphGeometry, dim: Double) {
        let label = ctx.resolve(Text("Combined").font(.system(size: 9, weight: .medium))
            .foregroundStyle(.white.opacity(0.55 * dim)))
        let size = label.measure(in: CGSize(width: 200, height: 20))
        let right = geo.plot.maxX - 6, mid = geo.plot.minY + 9
        ctx.draw(label, at: CGPoint(x: right, y: mid), anchor: .trailing)
        var line = Path()
        line.move(to: CGPoint(x: right - size.width - 22, y: mid))
        line.addLine(to: CGPoint(x: right - size.width - 6, y: mid))
        ctx.stroke(line, with: .color(.white.opacity(0.85 * dim)),
                   style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [4, 3]))
    }

    private func point(_ b: EQBand, _ geo: GraphGeometry) -> CGPoint {
        CGPoint(x: geo.x(b.frequency), y: geo.y(b.type.hasGain ? b.gain : 0))
    }

    // MARK: - Gestures

    private func dragGesture(_ geo: GraphGeometry) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                guard pinchStartQ == nil else { return }
                if drag == nil { drag = begin(at: v.startLocation, geo) }
                switch drag {
                case let .band(i, f0, g0):
                    guard layer.bands.indices.contains(i) else { return }
                    var b = layer.bands[i]
                    b.frequency = Snap.frequency(geo.f(geo.x(f0) + v.translation.width))
                    if b.type.hasGain { b.gain = Snap.gain(geo.db(geo.y(g0) + v.translation.height)) }
                    layer.bands[i] = b
                    readout = bandReadout(i)
                case let .graphic(last):
                    paint(at: v.location, last: last, geo)
                default:
                    break
                }
            }
            .onEnded { _ in
                drag = nil
                readout = nil
            }
    }

    private func begin(at p: CGPoint, _ geo: GraphGeometry) -> DragState {
        switch layer.kind {
        case .parametric:
            func dist(_ i: Int) -> CGFloat {
                let c = point(layer.bands[i], geo)
                return hypot(c.x - p.x, c.y - p.y)
            }
            // The selected band wins ties, so overlapping points stay reachable.
            let order = layer.bands.indices.sorted { a, b in
                let da = dist(a) - (a == selectedBand ? 6 : 0), db = dist(b) - (b == selectedBand ? 6 : 0)
                return da < db
            }
            guard let i = order.first, dist(i) < 40 else { return .ignored }
            selectedBand = i
            readout = bandReadout(i)
            return .band(index: i, startFrequency: layer.bands[i].frequency, startGain: layer.bands[i].gain)
        case .graphic10, .graphic32:
            return .graphic(last: nil)
        case .autoEq:
            return .ignored
        }
    }

    /// Sets the graphic band under the finger, and every band crossed since the last event.
    private func paint(at p: CGPoint, last: (index: Int, gain: Double)?, _ geo: GraphGeometry) {
        let fs = layer.kind.graphicFrequencies
        guard !fs.isEmpty, layer.gains.count == fs.count else { return }
        let i = fs.indices.min { abs(geo.x(fs[$0]) - p.x) < abs(geo.x(fs[$1]) - p.x) } ?? 0
        let gain = Snap.gain(geo.db(p.y), range: LayerKind.graphicRange, step: 0.5)
        var gains = layer.gains
        if let last, last.index != i {
            let lo = min(last.index, i), hi = max(last.index, i)
            for k in lo...hi {
                let t = Double(k - last.index) / Double(i - last.index)
                gains[k] = Snap.gain(last.gain + (gain - last.gain) * t, range: LayerKind.graphicRange, step: 0.5)
            }
        } else {
            gains[i] = gain
        }
        if gains != layer.gains { layer.gains = gains }
        drag = .graphic(last: (i, gain))
        readout = "\(freq(fs[i]))   \(dbText(gain))"
    }

    private var pinchGesture: some Gesture {
        MagnifyGesture()
            .onChanged { v in
                guard layer.kind == .parametric, layer.bands.indices.contains(selectedBand) else { return }
                if pinchStartQ == nil {
                    pinchStartQ = layer.bands[selectedBand].q
                    drag = .ignored
                }
                // Spread the fingers for a wider band (lower Q).
                layer.bands[selectedBand].q = Snap.q((pinchStartQ ?? 1) / Double(v.magnification))
                readout = bandReadout(selectedBand)
            }
            .onEnded { _ in
                pinchStartQ = nil
                readout = nil
            }
    }

    private func bandReadout(_ i: Int) -> String {
        guard layer.bands.indices.contains(i) else { return "" }
        let b = layer.bands[i]
        var s = "\(i + 1)  \(b.type.shortLabel)   \(freq(b.frequency))"
        if b.type.hasGain { s += "   \(dbText(b.gain))" }
        return s + String(format: "   Q %.2f", b.q)
    }
}

/// A small drawing of a filter shape, for the type picker.
struct FilterShapeIcon: View {
    let type: FilterType

    var body: some View {
        Canvas { ctx, size in
            let band = EQBand(type: type, frequency: type == .lowShelf ? 200 : type == .highShelf ? 4000 : 1000,
                              gain: type.hasGain ? 9 : 0, q: type == .peak ? 1.4 : 0.9)
            let pts = EQCurve(bands: [band], sampleRate: 48000).points(count: 40)
            var p = Path()
            for (i, pt) in pts.enumerated() {
                let x = CGFloat(log(pt.f / 20) / log(1000)) * size.width
                let y = size.height * CGFloat(0.62 - min(max(pt.db, -14), 12) / 30)
                if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.stroke(p, with: .foreground, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
    }
}
