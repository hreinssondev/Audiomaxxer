import DSPKit
import SwiftUI

enum Theme {
    static let accent = Color(red: 0.30, green: 0.86, blue: 0.76)
    /// Blue-tinted near-black (RGB 10, 13, 18), as in the user's favourite early screenshot.
    static let background = Color(red: 10 / 255, green: 13 / 255, blue: 18 / 255)
    static let panel = Color(white: 0.105)
    static let panelHighlight = Color(white: 0.16)
    static let graphTop = Color(red: 0.075, green: 0.085, blue: 0.10)
    static let graphBottom = Color(red: 0.045, green: 0.05, blue: 0.06)

    private static let bands: [Color] = [
        Color(red: 1.00, green: 0.58, blue: 0.26),  // orange
        Color(red: 1.00, green: 0.83, blue: 0.30),  // yellow
        Color(red: 0.45, green: 0.88, blue: 0.42),  // green
        Color(red: 0.33, green: 0.76, blue: 1.00),  // blue
        Color(red: 0.74, green: 0.52, blue: 1.00),  // violet
        Color(red: 1.00, green: 0.45, blue: 0.68),  // pink
    ]

    static func band(_ i: Int) -> Color { bands[((i % bands.count) + bands.count) % bands.count] }

    static func icon(_ kind: LayerKind) -> String {
        switch kind {
        case .parametric: "point.topleft.down.to.point.bottomright.curvepath"
        case .graphic10, .graphic32: "slider.vertical.3"
        case .autoEq: "headphones"
        case .crossfeed: "arrow.left.arrow.right"
        }
    }
}

extension View {
    /// The rounded panel every section of the main screen sits on.
    func card(padding: CGFloat = 14) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.panel))
    }
}

func freq(_ f: Double) -> String {
    f >= 1000 ? String(format: f >= 10000 ? "%.1f kHz" : "%.2f kHz", f / 1000) : String(format: "%.0f Hz", f)
}

/// Short frequency label for axes and faders: 31, 250, 1k, 2.5k, 16k.
func freqShort(_ f: Double) -> String {
    if f < 1000 { return String(format: "%.0f", f) }
    let k = f / 1000
    if k >= 10 { return String(format: "%.0fk", k) }
    let s = String(format: "%.1f", k)
    return (s.hasSuffix(".0") ? String(s.dropLast(2)) : s) + "k"
}

func dbText(_ v: Double) -> String { String(format: "%+.1f dB", abs(v) < 0.05 ? 0 : v) }

enum Snap {
    static func frequency(_ f: Double) -> Double {
        let c = min(max(f, EQBand.frequencyRange.lowerBound), EQBand.frequencyRange.upperBound)
        let step: Double = c < 1000 ? 1 : c < 10000 ? 10 : 100
        return (c / step).rounded() * step
    }

    static func gain(_ g: Double, range: ClosedRange<Double> = EQBand.gainRange, step: Double = 0.1) -> Double {
        let v = (min(max(g, range.lowerBound), range.upperBound) / step).rounded() * step
        return abs(v) < step / 2 ? 0 : v
    }

    static func q(_ q: Double) -> Double {
        let c = min(max(q, EQBand.qRange.lowerBound), EQBand.qRange.upperBound)
        return (c * 100).rounded() / 100
    }
}

extension FilterType {
    /// Short name for the type picker.
    var shortLabel: String {
        switch self {
        case .peak: "Peak"
        case .lowShelf: "Low shelf"
        case .highShelf: "High shelf"
        case .lowPass: "Low pass"
        case .highPass: "High pass"
        }
    }
}
