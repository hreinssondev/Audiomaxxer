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

    public var label: String {
        switch self {
        case .parametric: "Parametric"
        case .graphic10: "10-band"
        case .graphic32: "32-band"
        case .autoEq: "AutoEq"
        }
    }

    public var isGraphic: Bool { self == .graphic10 || self == .graphic32 }

    /// Band centres of a graphic layer.
    public var graphicFrequencies: [Double] {
        switch self {
        case .graphic10: return [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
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

/// Where an AutoEq layer came from.
public struct AutoEqSource: Codable, Hashable, Sendable {
    public var headphone: String
    /// Measurement source, e.g. "oratory1990" or "crinacle on 711".
    public var source: String
    /// The preamp the file suggests. MobileDSP computes its own, this is informational.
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

    public init(kind: LayerKind, name: String? = nil) {
        self.kind = kind
        self.name = name ?? kind.label
        switch kind {
        case .parametric: bands = Self.defaultParametricBands
        case .graphic10, .graphic32: gains = Array(repeating: 0, count: kind.graphicFrequencies.count)
        case .autoEq: break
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
        }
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
        }
    }
}

// MARK: - Preamp

public enum PreampMode: String, Codable, CaseIterable, Sendable {
    case auto, manual
}

public enum AutoPreampStrategy: String, Codable, CaseIterable, Sendable {
    /// Learns how much headroom your music actually needs with this EQ; limiter as backstop.
    case adaptive
    /// Reserves the full boost of the curve. Can never clip, quietest.
    case safe

    public var label: String {
        switch self {
        case .adaptive: "Adaptive"
        case .safe: "Safe"
        }
    }
}

public struct PreampSettings: Codable, Hashable, Sendable {
    public var mode: PreampMode = .auto
    public var strategy: AutoPreampStrategy = .adaptive
    public var manualDB: Double = 0
    public var limiter = true
    public init() {}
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
    public static let maxLayers = 8

    public var id = UUID()
    public var name: String
    /// Layer 1 is the main parametric EQ, layer 2 the profile's AutoEq tab (empty until a headphone
    /// is chosen). Neither can be removed; any number of parametric and graphic layers follow.
    public var layers: [EQLayer]
    public var preamp = PreampSettings()
    /// Outputs that switch to this profile when they connect.
    public var pinnedOutputs: [PinnedOutput] = []

    public init(name: String) {
        self.name = name
        layers = [EQLayer(kind: .parametric), EQLayer(kind: .autoEq)]
    }

    /// Puts the layers in the shape described at `layers`: a parametric first, exactly one AutoEq
    /// layer second. Extra AutoEq layers (from earlier builds) become parametric layers, so they
    /// sound the same.
    public mutating func normalizeLayers() {
        if layers.first?.kind != .parametric { layers.insert(EQLayer(kind: .parametric), at: 0) }
        let autoIndices = layers.indices.filter { layers[$0].kind == .autoEq }
        for i in autoIndices.dropFirst() {
            layers[i].kind = .parametric
            layers[i].name = (layers[i].autoEq?.headphone ?? "AutoEq") + " (edited)"
            layers[i].autoEq = nil
        }
        var auto = EQLayer(kind: .autoEq)
        if let first = autoIndices.first { auto = layers.remove(at: first) }
        auto.name = LayerKind.autoEq.label
        layers.insert(auto, at: 1)
    }

    /// The AutoEq layer (index 1 once normalized).
    public var autoEqIndex: Int? { layers.firstIndex { $0.kind == .autoEq } }

    /// Every filter that is currently audible, in processing order.
    public var activeBands: [EQBand] {
        layers.filter(\.enabled).flatMap(\.filters).filter { !$0.type.hasGain || abs($0.gain) >= 0.01 }
    }

    /// A name for a new layer of `kind` that no other layer has.
    public func newLayerName(_ kind: LayerKind) -> String {
        let taken = Set(layers.map(\.name))
        if !taken.contains(kind.label) { return kind.label }
        var n = 2
        while taken.contains("\(kind.label) \(n)") { n += 1 }
        return "\(kind.label) \(n)"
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
