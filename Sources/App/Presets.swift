import DSPKit
import Foundation

/// A saved EQ: a snapshot of one layer's settings under a name. Saved EQs are shared by every
/// config and kept per EQ kind (parametric, graphic, AutoEq): Load lists the selected EQ's kind.
struct EQPreset: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var layer: EQLayer

    enum Group: Hashable {
        case parametric, graphic, autoEq, crossfeed

        init(_ kind: LayerKind) {
            switch kind {
            case .parametric: self = .parametric
            case .graphic10, .graphic32: self = .graphic
            case .autoEq: self = .autoEq
            case .crossfeed: self = .crossfeed
            }
        }

        var label: String {
            switch self {
            case .parametric: "Parametric"
            case .graphic: "Graphic EQ"
            case .autoEq: "AutoEq"
            case .crossfeed: "Crossfeed"
            }
        }
    }

    var group: Group { Group(layer.kind) }

    /// "5 bands", "32 bands" or the headphone.
    var detail: String {
        switch layer.kind {
        case .parametric: "\(layer.bands.count) bands"
        case .graphic10: "10 bands"
        case .graphic32: "32 bands"
        case .autoEq: layer.autoEq?.headphone ?? "AutoEq"
        case .crossfeed: layer.crossfeedPreset.name
        }
    }
}

extension EQLayer {
    /// Whether two layers sound the same (ignores ids, name and on/off).
    func sameSettings(as o: EQLayer) -> Bool {
        guard EQPreset.Group(kind) == EQPreset.Group(o.kind) else { return false }
        func key(_ b: EQBand) -> [Double] {
            [Double(FilterType.allCases.firstIndex(of: b.type) ?? 0), b.frequency, b.gain, b.q, b.enabled ? 1 : 0]
        }
        switch kind {
        case .parametric: return bands.map(key) == o.bands.map(key)
        case .graphic10, .graphic32: return kind == o.kind && gains == o.gains
        case .autoEq: return autoEq == o.autoEq && bands.map(key) == o.bands.map(key)
        case .crossfeed: return crossfeedPreset == o.crossfeedPreset
        }
    }

    /// Takes `preset`'s settings, keeping this layer's id and name, and turns it on.
    mutating func load(_ preset: EQLayer) {
        switch kind {
        case .parametric:
            bands = preset.bands.map { var b = $0; b.id = UUID(); return b }
        case .graphic10, .graphic32:
            kind = preset.kind
            gains = preset.gains
        case .autoEq:
            bands = preset.bands
            autoEq = preset.autoEq
        case .crossfeed:
            crossfeed = preset.crossfeed
        }
        enabled = true
    }
}
