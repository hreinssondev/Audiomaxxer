import Foundation

/// Automatic preamp.
///
/// **Safe** reserves the curve's full boost: −(highest point of the EQ curve). Nothing can clip,
/// but a narrow +8 dB bass boost costs 8 dB of loudness on everything.
///
/// **Adaptive** (default) measures what your music actually does through this EQ. Real music rarely
/// has full-scale energy exactly where the curve peaks, so far less headroom is needed in practice:
///
/// - `learnedPeakDB` is the highest level the EQ'd signal (before the preamp) has reached, in dBFS.
///   It starts at the safe value and rises instantly when the music goes higher.
/// - It decays slowly (1 dB/min) only while *loud* material plays (input peaks above −6 dBFS) without
///   reaching it, and only after a 60 s hold, so quiet tracks never erode the headroom.
/// - The preamp is −(learned + 0.5 dB margin), clamped between 0 dB and the safe value.
/// - It drops immediately when more headroom is needed (the lookahead limiter catches the few
///   milliseconds before that), and rises only slowly (0.1 dB/s) or in a gap between tracks,
///   so you never hear it pump.
/// - When the EQ changes, the learned level is shifted by the change in the curve's peak.
public struct AdaptivePreamp: Codable, Hashable, Sendable {
    public static let margin = 0.5
    public static let hold: TimeInterval = 60
    public static let decayPerSecond = 1.0 / 60
    public static let risePerSecond = 0.1
    public static let loudInputDB = -6.0
    public static let silenceDB = -60.0
    public static let gapSeconds = 0.5

    public private(set) var learnedPeakDB: Double
    public private(set) var curvePeakDB: Double
    public private(set) var appliedDB: Double
    var sinceRaise: TimeInterval = 0
    var silentFor: TimeInterval = 0

    public init(curvePeakDB: Double) {
        self.curvePeakDB = curvePeakDB
        learnedPeakDB = curvePeakDB
        appliedDB = AdaptivePreamp.safeDB(curvePeakDB)
    }

    public static func safeDB(_ curvePeakDB: Double) -> Double { -max(0, curvePeakDB) }

    public var safeDB: Double { Self.safeDB(curvePeakDB) }

    public var targetDB: Double {
        let need = learnedPeakDB + Self.margin
        return min(0, max(safeDB, -need))
    }

    public mutating func curveChanged(to newPeakDB: Double) {
        guard abs(newPeakDB - curvePeakDB) > 1e-6 else { return }
        learnedPeakDB += newPeakDB - curvePeakDB
        curvePeakDB = newPeakDB
        learnedPeakDB = min(learnedPeakDB, max(curvePeakDB, 0))
        appliedDB = max(appliedDB, safeDB)
        // The curve change is audible anyway; settle the preamp at once.
        appliedDB = targetDB
    }

    /// Feed one metering window. `eqPeakDB` is the post-filter, pre-preamp peak (dBFS),
    /// `inputPeakDB` the peak entering the EQ. Returns the preamp to apply now.
    @discardableResult
    public mutating func update(eqPeakDB: Double, inputPeakDB: Double, dt: TimeInterval) -> Double {
        sinceRaise += dt
        silentFor = inputPeakDB < Self.silenceDB ? silentFor + dt : 0

        if eqPeakDB > learnedPeakDB {
            learnedPeakDB = min(eqPeakDB, max(curvePeakDB, 0) + 1)
            sinceRaise = 0
        } else if inputPeakDB >= Self.loudInputDB && sinceRaise >= Self.hold {
            let floor = max(eqPeakDB, -Self.margin - 1)
            learnedPeakDB = max(floor, learnedPeakDB - Self.decayPerSecond * dt)
        }

        let target = targetDB
        if target < appliedDB {
            appliedDB = target
        } else if silentFor >= Self.gapSeconds {
            appliedDB = target
        } else {
            appliedDB = min(target, appliedDB + Self.risePerSecond * dt)
        }
        return appliedDB
    }
}
