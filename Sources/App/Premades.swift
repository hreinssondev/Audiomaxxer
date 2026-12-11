import DSPKit
import Foundation

/// Built-in setups in the ⋯ menu. Loading one replaces the active group's EQs (with their on/off
/// switches), gain settings and crossfeed; the group keeps its name and its outputs.
struct Premade: Identifiable, Hashable {
    let name: String
    let layers: [EQLayer]
    let preamp: PreampSettings

    var id: String { name }

    static let all: [Premade] = [premade1]

    /// The user's own setup as of 2026-12-11 ("Group 1").
    static let premade1: Premade = {
        var parametric = EQLayer(kind: .parametric)
        parametric.bands = [
            EQBand(type: .peak, frequency: 148, gain: 0.4, q: 0.7),
            EQBand(type: .peak, frequency: 45, gain: 5.9, q: 0.6),
            EQBand(type: .peak, frequency: 1000, gain: 0, q: 1),
            EQBand(type: .peak, frequency: 3600, gain: 0, q: 1),
            EQBand(type: .highShelf, frequency: 6060, gain: 0, q: 0.7),
        ]

        var graphic = EQLayer(kind: .graphic10, name: Profile.graphicName)
        graphic.gains = [0, 0, 0, 4, 2.5, 4, -4.5, 1, -1.5, 0]
        graphic.enabled = false

        var autoEq = EQLayer(kind: .autoEq)
        autoEq.enabled = false

        var crossfeed = EQLayer(kind: .crossfeed)
        crossfeed.crossfeedPreset = .bs2bDefault
        crossfeed.enabled = true

        var preamp = PreampSettings()
        preamp.mode = .manual
        preamp.manualDB = 3.5
        preamp.strategy = .loud
        preamp.limiter = false
        preamp.bassLimiter = false
        preamp.distortionGuard = false

        return Premade(name: "Pre-made 1", layers: [parametric, graphic, autoEq, crossfeed], preamp: preamp)
    }()
}
