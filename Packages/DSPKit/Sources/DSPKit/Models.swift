import Foundation

public struct EQBand: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var type: FilterType
    public var frequency: Double
    public var gain: Double
    public var q: Double
    public var enabled = true

    public init(type: FilterType, frequency: Double, gain: Double, q: Double, enabled: Bool = true) {
        self.type = type
        self.frequency = frequency
        self.gain = gain
        self.q = q
        self.enabled = enabled
    }

    public static let frequencyRange: ClosedRange<Double> = 20...20000
    public static let gainRange: ClosedRange<Double> = -15...15
    public static let qRange: ClosedRange<Double> = 0.1...10
}

// MARK: - Layers

public enum LayerKind: String, Codable, CaseIterable, Sendable {
    case parametric
    case graphic10
    case graphic32
    case autoEq
    case crossfeed

    public var label: String {
        switch self {
        case .parametric: "Parametric"
        case .graphic10: "10-band"
        case .graphic32: "32-band"
        case .autoEq: "AutoEq"
        case .crossfeed: "Crossfeed"
        }
    }

    public var isGraphic: Bool { self == .graphic10 || self == .graphic32 }

    /// Band centres of a graphic layer.
    public var graphicFrequencies: [Double] {
        switch self {
        case .graphic10: return [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
        case .graphic32: return (0..<32).map { 20 * pow(1000, Double($0) / 31) }
        default: return []
        }
    }

    /// Bandwidth of each graphic band: one octave (10-band), 1/3.1 octave (32-band, 20 Hz–20 kHz).
    public var graphicQ: Double {
        switch self {
        case .graphic10: return 1.41
        case .graphic32:
            let r = pow(1000, 1.0 / 31)
            return sqrt(r) / (r - 1)
        default: return 1
        }
    }

    public static let graphicRange: ClosedRange<Double> = -12...12
}

/// BS2B crossfeed settings: the three the Luxsin X8 offers (as in EQmaster), which are libbs2b's
/// presets. `cutoffHz` is where the crossfed lowpass starts, `levelDB` how much quieter the
/// crossfed bass is than the direct sound.
public enum CrossfeedPreset: String, Codable, CaseIterable, Sendable {
    case bs2bDefault, bs2bPopular, bs2bRelax

    public var label: String {
        switch self {
        case .bs2bDefault: "BS2B default (700 Hz, 4.5 dB)"
        case .bs2bPopular: "BS2B popular (700 Hz, 6 dB)"
        case .bs2bRelax: "BS2B relax (650 Hz, 9.5 dB)"
        }
    }

    public var name: String {
        switch self {
        case .bs2bDefault: "BS2B default"
        case .bs2bPopular: "BS2B popular"
        case .bs2bRelax: "BS2B relax"
        }
    }

    public var cutoffHz: Double {
        switch self {
        case .bs2bDefault, .bs2bPopular: 700
        case .bs2bRelax: 650
        }
    }

    public var levelDB: Double {
        switch self {
        case .bs2bDefault: 4.5
        case .bs2bPopular: 6
        case .bs2bRelax: 9.5
        }
    }
}

/// Where an AutoEq layer came from.
public struct AutoEqSource: Codable, Hashable, Sendable {
    public var headphone: String
    /// Measurement source, e.g. "oratory1990" or "crinacle on 711".
    public var source: String
    /// The preamp the file suggests. Audiomaxxer computes its own, this is informational.
    public var filePreampDB: Double

    public init(headphone: String, source: String, filePreampDB: Double) {
        self.headphone = headphone
        self.source = source
        self.filePreampDB = filePreampDB
    }
}

/// One EQ in a profile. All enabled layers add up.
public struct EQLayer: Codable, Identifiable, Hashable, Sendable {
    public static let maxParametricBands = 16

    public var id = UUID()
    public var kind: LayerKind
    public var name: String
    public var enabled = true
    /// Parametric and AutoEq filters.
    public var bands: [EQBand] = []
    /// Graphic gains, one per `kind.graphicFrequencies`.
    public var gains: [Double] = []
    /// Set for AutoEq layers.
    public var autoEq: AutoEqSource?
    /// Set for the crossfeed layer (optional so layers saved before it still load).
    public var crossfeed: CrossfeedPreset?

    /// The crossfeed layer's preset; BS2B default until one is chosen.
    public var crossfeedPreset: CrossfeedPreset {
        get { crossfeed ?? .bs2bDefault }
        set { crossfeed = newValue }
    }

    public init(kind: LayerKind, name: String? = nil) {
        self.kind = kind
        self.name = name ?? kind.label
        switch kind {
        case .parametric: bands = Self.defaultParametricBands
        case .graphic10, .graphic32: gains = Array(repeating: 0, count: kind.graphicFrequencies.count)
        case .autoEq: break
        case .crossfeed:
            crossfeed = .bs2bDefault
            enabled = false  // changes the stereo image, so only when asked for
        }
    }

    public static func autoEq(_ source: AutoEqSource, bands: [EQBand]) -> EQLayer {
        var l = EQLayer(kind: .autoEq)
        l.autoEq = source
        l.bands = bands
        return l
    }

    /// Five flat bands spread over the spectrum, ready to drag.
    public static var defaultParametricBands: [EQBand] {
        [EQBand(type: .lowShelf, frequency: 80, gain: 0, q: 0.7),
         EQBand(type: .peak, frequency: 250, gain: 0, q: 1),
         EQBand(type: .peak, frequency: 1000, gain: 0, q: 1),
         EQBand(type: .peak, frequency: 4000, gain: 0, q: 1),
         EQBand(type: .highShelf, frequency: 10000, gain: 0, q: 0.7)]
    }

    /// Back to the layer's starting state (keeps name, kind, on/off; AutoEq layers keep their filters).
    public mutating func reset() {
        switch kind {
        case .parametric: bands = Self.defaultParametricBands
        case .graphic10, .graphic32: gains = Array(repeating: 0, count: kind.graphicFrequencies.count)
        case .autoEq: break
        case .crossfeed: crossfeed = .bs2bDefault
        }
    }

    /// Switches a graphic layer between 10 and 32 bands, carrying the curve over: each new band
    /// gets the old gains interpolated (in log frequency) at its centre.
    public mutating func setGraphicKind(_ new: LayerKind) {
        guard kind.isGraphic, new.isGraphic, new != kind else { return }
        let oldF = kind.graphicFrequencies.map { log($0) }
        let old = gains.count == oldF.count ? gains : Array(repeating: 0, count: oldF.count)
        gains = new.graphicFrequencies.map { f in
            let x = log(f)
            guard let hi = oldF.firstIndex(where: { $0 >= x }) else { return old[old.count - 1] }
            guard hi > 0 else { return old[0] }
            let t = (x - oldF[hi - 1]) / (oldF[hi] - oldF[hi - 1])
            let g = old[hi - 1] + (old[hi] - old[hi - 1]) * t
            let snapped = (g * 2).rounded() / 2
            return snapped == 0 ? 0 : snapped
        }
        kind = new
    }

    public var isFlat: Bool { filters.allSatisfy { $0.type.hasGain && abs($0.gain) < 0.01 } }

    /// The filters this layer contributes when enabled (flat graphic bands left out).
    public var filters: [EQBand] {
        switch kind {
        case .parametric, .autoEq:
            return bands.filter(\.enabled)
        case .graphic10, .graphic32:
            let fs = kind.graphicFrequencies, q = kind.graphicQ
            return gains.indices.compactMap { i in
                guard i < fs.count, abs(gains[i]) >= 0.05 else { return nil }
                return EQBand(type: .peak, frequency: fs[i], gain: gains[i], q: q)
            }
        case .crossfeed:
            return []  // not a filter: the engine runs it after the EQ
        }
    }
}

// MARK: - Preamp

public enum PreampMode: String, Codable, CaseIterable, Sendable {
    case auto, manual
}

public enum AutoPreampStrategy: String, Codable, CaseIterable, Sendable {
    /// Reserves the full boost of the curve. Can never clip, quietest.
    case safe
    /// Learns how much headroom your music actually needs with this EQ; limiter as backstop.
    case adaptive
    /// Adaptive, but drives the peaks into the limiter and raises quiet music. Loudest.
    case loud

    public var label: String {
        switch self {
        case .safe: "Safe"
        case .adaptive: "Adaptive"
        case .loud: "Loud"
        }
    }

    /// The learning settings, for the strategies that learn.
    public var tuning: AdaptivePreamp.Tuning? {
        switch self {
        case .safe: nil
        case .adaptive: .adaptive
        case .loud: .loud
        }
    }
}

public struct PreampSettings: Codable, Hashable, Sendable {
    /// Manual pre-gain range, dB.
    public static let manualRange: ClosedRange<Double> = -24...24

    public var mode: PreampMode = .auto
    public var strategy: AutoPreampStrategy = .loud
    public var manualDB: Double = 0
    public var limiter = true
    /// Turn loud bass down on its own, slowly and cleanly (with or without the limiter).
    public var bassLimiter = true
    /// Lower the gain while it would distort (see `DistortionGuard`).
    public var distortionGuard = true
    public init() {}

    private enum CodingKeys: String, CodingKey {
        case mode, strategy, manualDB, limiter, bassLimiter, distortionGuard
    }

    /// Settings saved before a field existed get its default.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PreampSettings()
        mode = try c.decodeIfPresent(PreampMode.self, forKey: .mode) ?? d.mode
        strategy = try c.decodeIfPresent(AutoPreampStrategy.self, forKey: .strategy) ?? d.strategy
        manualDB = try c.decodeIfPresent(Double.self, forKey: .manualDB) ?? d.manualDB
        limiter = try c.decodeIfPresent(Bool.self, forKey: .limiter) ?? d.limiter
        bassLimiter = try c.decodeIfPresent(Bool.self, forKey: .bassLimiter) ?? d.bassLimiter
        distortionGuard = try c.decodeIfPresent(Bool.self, forKey: .distortionGuard) ?? d.distortionGuard
    }

    /// Loud relies on the limiter, so it is always on there.
    public var limiterOn: Bool { limiter || (mode == .auto && strategy == .loud) }
}

public struct PinnedOutput: Codable, Hashable, Sendable {
    public var uid: String
    public var name: String
    public init(uid: String, name: String) {
        self.uid = uid
        self.name = name
    }
}

// MARK: - Profile

public struct Profile: Codable, Identifiable, Hashable, Sendable {
    public static let graphicName = "Graphic EQ"

    public var id = UUID()
    public var name: String
    /// Always four, in this order: the parametric EQ, the graphic EQ (10 or 32 bands), AutoEq
    /// (empty until a headphone is chosen) and crossfeed (off until switched on). All enabled
    /// EQs add up; crossfeed runs after them.
    public var layers: [EQLayer]
    public var preamp = PreampSettings()
    /// Outputs that switch to this profile when they connect.
    public var pinnedOutputs: [PinnedOutput] = []

    public init(name: String) {
        self.name = name
        layers = [EQLayer(kind: .parametric), EQLayer(kind: .graphic10, name: Self.graphicName),
                  EQLayer(kind: .autoEq), EQLayer(kind: .crossfeed)]
    }

    /// Brings any saved layer list into the shape described at `layers`. Earlier builds let you add
    /// layers freely; extras are merged so the profile sounds the same: further parametric layers'
    /// audible bands join the parametric EQ (up to its band limit), further graphic layers are added
    /// into the graphic EQ, and of several AutoEq layers the first with a headphone is kept.
    public mutating func normalizeLayers() {
        let all = layers

        let parametrics = all.filter { $0.kind == .parametric }
        var main = parametrics.first ?? EQLayer(kind: .parametric)
        for extra in parametrics.dropFirst() where extra.enabled {
            for var b in extra.bands where b.enabled && (!b.type.hasGain || abs(b.gain) >= 0.01) {
                guard main.bands.count < EQLayer.maxParametricBands else { break }
                b.id = UUID()
                main.bands.append(b)
            }
        }
        main.name = LayerKind.parametric.label

        let graphics = all.filter { $0.kind.isGraphic }
        let audible = graphics.filter { $0.enabled && !$0.isFlat }
        var graphic = audible.first ?? graphics.first ?? EQLayer(kind: .graphic10)
        for extra in audible.dropFirst() {
            var g = extra
            g.setGraphicKind(graphic.kind == .graphic32 || extra.kind == .graphic32 ? .graphic32 : .graphic10)
            graphic.setGraphicKind(g.kind)
            graphic.gains = zip(graphic.gains, g.gains).map {
                min(max($0 + $1, LayerKind.graphicRange.lowerBound), LayerKind.graphicRange.upperBound)
            }
        }
        graphic.name = Self.graphicName

        let autos = all.filter { $0.kind == .autoEq }
        var auto = autos.first { $0.autoEq != nil && $0.enabled } ?? autos.first { $0.autoEq != nil }
            ?? autos.first ?? EQLayer(kind: .autoEq)
        auto.name = LayerKind.autoEq.label

        // Profiles saved before crossfeed existed get it, switched off.
        var cross = all.first { $0.kind == .crossfeed } ?? EQLayer(kind: .crossfeed)
        cross.name = LayerKind.crossfeed.label

        layers = [main, graphic, auto, cross]
    }

    /// The crossfeed to run, if its layer is on.
    public var activeCrossfeed: CrossfeedPreset? {
        layers.first { $0.kind == .crossfeed && $0.enabled }?.crossfeedPreset
    }

    /// The AutoEq layer.
    public var autoEqIndex: Int? { layers.firstIndex { $0.kind == .autoEq } }

    /// Every filter that is currently audible, in processing order.
    public var activeBands: [EQBand] {
        layers.filter(\.enabled).flatMap(\.filters).filter { !$0.type.hasGain || abs($0.gain) >= 0.01 }
    }

    // MARK: Codable, reading the 0.1 format (fixed autoEq / parametric / graphic layers) too

    private enum CodingKeys: String, CodingKey {
        case id, name, layers, preamp, pinnedOutputs
        case autoEq, parametric, graphic
    }

    private struct LegacyAutoEq: Decodable {
        var enabled: Bool
        var headphone: String
        var source: String
        var bands: [EQBand]
        var filePreampDB: Double
    }

    private struct LegacyParametric: Decodable {
        var enabled: Bool
        var bands: [EQBand]
    }

    private struct LegacyGraphic: Decodable {
        var enabled: Bool
        var gains: [Double]
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        preamp = try c.decodeIfPresent(PreampSettings.self, forKey: .preamp) ?? PreampSettings()
        pinnedOutputs = try c.decodeIfPresent([PinnedOutput].self, forKey: .pinnedOutputs) ?? []
        if let layers = try c.decodeIfPresent([EQLayer].self, forKey: .layers), !layers.isEmpty {
            self.layers = layers
            normalizeLayers()
            return
        }
        var main = EQLayer(kind: .parametric)
        if let p = try c.decodeIfPresent(LegacyParametric.self, forKey: .parametric), !p.bands.isEmpty {
            main.bands = p.bands
            main.enabled = p.enabled
        }
        layers = [main]
        if let a = try c.decodeIfPresent(LegacyAutoEq.self, forKey: .autoEq) {
            var l = EQLayer.autoEq(AutoEqSource(headphone: a.headphone, source: a.source, filePreampDB: a.filePreampDB),
                                   bands: a.bands)
            l.enabled = a.enabled
            layers.append(l)
        }
        if let g = try c.decodeIfPresent(LegacyGraphic.self, forKey: .graphic), g.gains.contains(where: { abs($0) >= 0.05 }) {
            var l = EQLayer(kind: .graphic10)
            l.gains = Array((g.gains + Array(repeating: 0, count: 10)).prefix(10))
            l.enabled = g.enabled
            layers.append(l)
        }
        normalizeLayers()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(layers, forKey: .layers)
        try c.encode(preamp, forKey: .preamp)
        try c.encode(pinnedOutputs, forKey: .pinnedOutputs)
    }
}
