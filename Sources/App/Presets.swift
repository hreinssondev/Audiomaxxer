import DSPKit
import Foundation

/// A saved EQ: a snapshot of one layer's settings under a name, from the per-EQ Save | Load that
/// was removed on 2026-12-16 (setups are the only saving now). Still read and written with
/// state.json, unused, so an older build finds them. `Group` tells EQ kinds apart for sameSettings.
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
}

extension Profile {
    /// Whether two setups sound the same: EQs (and their on/off), gain, guard and crossfeed.
    func sameSettings(as o: Profile) -> Bool {
        preamp == o.preamp && layers.count == o.layers.count
            && zip(layers, o.layers).allSatisfy { $0.enabled == $1.enabled && $0.sameSettings(as: $1) }
    }
}
