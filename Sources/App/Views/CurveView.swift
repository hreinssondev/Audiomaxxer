import DSPKit
import SwiftUI

/// Frequency response of the active filters (solid) and including the preamp (dashed).
struct CurveView: View {
    var bands: [EQBand]
    var sampleRate: Double
    var preampDB: Double = 0
    var range: Double = 15

    private static let gridF: [Double] = [20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000]

    var body: some View {
        Canvas { ctx, size in
            let curve = EQCurve(bands: bands, sampleRate: sampleRate)
            let pts = curve.points(count: 160)
            func x(_ f: Double) -> Double { log(f / 20) / log(1000) * size.width }
            func y(_ db: Double) -> Double { (0.5 - min(max(db, -range), range) / (2 * range)) * size.height }

            var grid = Path()
            for f in Self.gridF { grid.move(to: CGPoint(x: x(f), y: 0)); grid.addLine(to: CGPoint(x: x(f), y: size.height)) }
            for db in stride(from: -range + 5, through: range - 5, by: 5) {
                grid.move(to: CGPoint(x: 0, y: y(db))); grid.addLine(to: CGPoint(x: size.width, y: y(db)))
            }
            ctx.stroke(grid, with: .color(.secondary.opacity(0.18)), lineWidth: 0.5)
            var zero = Path()
            zero.move(to: CGPoint(x: 0, y: y(0))); zero.addLine(to: CGPoint(x: size.width, y: y(0)))
            ctx.stroke(zero, with: .color(.secondary.opacity(0.45)), lineWidth: 0.8)

            for (f, label) in [(100.0, "100"), (1000, "1k"), (10000, "10k")] {
                ctx.draw(Text(label).font(.system(size: 9)).foregroundStyle(.secondary),
                         at: CGPoint(x: x(f) + 2, y: size.height - 6), anchor: .leading)
            }
            for db in [-10.0, 10] {
                ctx.draw(Text("\(Int(db))").font(.system(size: 9)).foregroundStyle(.secondary),
                         at: CGPoint(x: 3, y: y(db)), anchor: .leading)
            }

            func path(offset: Double) -> Path {
                var p = Path()
                for (i, pt) in pts.enumerated() {
                    let c = CGPoint(x: x(pt.f), y: y(pt.db + offset))
                    if i == 0 { p.move(to: c) } else { p.addLine(to: c) }
                }
                return p
            }
            var fill = path(offset: 0)
            fill.addLine(to: CGPoint(x: size.width, y: y(0)))
            fill.addLine(to: CGPoint(x: 0, y: y(0)))
            fill.closeSubpath()
            ctx.fill(fill, with: .color(.accentColor.opacity(0.12)))
            ctx.stroke(path(offset: 0), with: .color(.accentColor), lineWidth: 2)
            if abs(preampDB) > 0.05 {
                ctx.stroke(path(offset: preampDB), with: .color(.secondary),
                           style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        .accessibilityLabel("EQ curve")
    }
}
