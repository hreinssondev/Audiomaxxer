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
}

/// A headphone correction from AutoEq.
public struct AutoEqLayer: Codable, Hashable, Sendable {
    public var enabled = true
    public var headphone: String
    /// Measurement source, e.g. "oratory1990" or "crinacle on 711".
    public var source: String
    public var bands: [EQBand]
    /// The preamp the file suggests. MobileDSP computes its own, this is informational.
    public var filePreampDB: Double

    public init(headphone: String, source: String, bands: [EQBand], filePreampDB: Double) {
        self.headphone = headphone
        self.source = source
        self.bands = bands
        self.filePreampDB = filePreampDB
    }
}

public struct ParametricLayer: Codable, Hashable, Sendable {
    public var enabled = true
    public var bands: [EQBand] = []
    public init() {}
}

public struct GraphicLayer: Codable, Hashable, Sendable {
    /// ISO octave centres.
    public static let frequencies: [Double] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    /// One-octave bandwidth.
    public static let q = 1.41
    public static let range: ClosedRange<Double> = -12...12

    public var enabled = true
    public var gains: [Double] = Array(repeating: 0, count: GraphicLayer.frequencies.count)
    public init() {}

    public var isFlat: Bool { gains.allSatisfy { abs($0) < 0.05 } }
}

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

public struct Profile: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var name: String
    public var autoEq: AutoEqLayer?
    public var parametric = ParametricLayer()
    public var graphic = GraphicLayer()
    public var preamp = PreampSettings()
    /// Outputs that switch to this profile when they connect.
    public var pinnedOutputs: [PinnedOutput] = []

    public init(name: String) {
        self.name = name
    }

    /// Every filter that is currently audible, in processing order.
    public var activeBands: [EQBand] {
        var out: [EQBand] = []
        if let a = autoEq, a.enabled { out += a.bands.filter(\.enabled) }
        if parametric.enabled { out += parametric.bands.filter(\.enabled) }
        if graphic.enabled {
            for (i, g) in graphic.gains.enumerated() where abs(g) >= 0.05 {
                out.append(EQBand(type: .peak, frequency: GraphicLayer.frequencies[i], gain: g,
                                  q: GraphicLayer.q))
            }
        }
        return out.filter { !$0.type.hasGain || abs($0.gain) >= 0.01 }
    }
}
