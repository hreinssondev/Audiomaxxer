import Foundation

/// Automatic preamp.
///
/// **Safe** reserves the curve's full boost: −(highest point of the EQ curve). Nothing can clip,
/// but a narrow +8 dB bass boost costs 8 dB of loudness on everything.
///
/// **Adaptive** measures what your music actually does through this EQ. Real music rarely
/// has full-scale energy exactly where the curve peaks, so far less headroom is needed in practice:
///
/// - `learnedPeakDB` is the highest level the EQ'd signal (before the preamp) has reached, in dBFS.
///   It starts at the safe value and rises instantly when the music goes higher.
/// - It decays slowly (1 dB/min) only while *loud* material plays (input peaks above −6 dBFS) without
///   reaching it, and only after a 60 s hold, so quiet tracks never erode the headroom.
/// - The preamp puts that peak at −0.5 dBFS, clamped between the safe value and 0 dB.
/// - It drops immediately when more headroom is needed (the lookahead limiter catches the few
///   milliseconds before that), and rises only slowly (0.1 dB/s) or in a gap between tracks,
///   so you never hear it pump.
/// - When the EQ changes, the learned level is shifted by the change in the curve's peak.
///
/// **Loud** (the default) is the same learning with riskier settings: the learned peak is
/// driven 3 dB *into* the limiter, quiet music is raised by up to +12 dB, and it relaxes and
/// rises faster. Louder, at the cost of audible limiting on dense music and some pumping
/// between quiet and loud sections. The limiter is always on with Loud.
public struct AdaptivePreamp: Codable, Hashable, Sendable {
    /// How aggressively the learned peak is turned into gain.
    public struct Tuning: Hashable, Sendable {
        /// Where the learned peak should land after the preamp, dBFS (above 0 = into the limiter).
        public var peakTargetDB: Double
        /// Highest gain it may apply.
        public var maxGainDB: Double
        /// No decay for this long after the learned peak was last reached or raised.
        public var hold: TimeInterval
        public var decayPerSecond: Double
        public var risePerSecond: Double
        /// Decay only while the input peaks at least this loud.
        public var loudInputDB: Double

        public static let adaptive = Tuning(peakTargetDB: -0.5, maxGainDB: 0, hold: 60,
                                            decayPerSecond: 1.0 / 60, risePerSecond: 0.1,
                                            loudInputDB: -6)
        public static let loud = Tuning(peakTargetDB: 3, maxGainDB: 12, hold: 10,
                                        decayPerSecond: 6.0 / 60, risePerSecond: 0.3,
                                        loudInputDB: -30)
    }

    public static let silenceDB = -60.0
    public static let gapSeconds = 0.5

    public private(set) var learnedPeakDB: Double
    public private(set) var curvePeakDB: Double
    public private(set) var appliedDB: Double
    var sinceRaise: TimeInterval = 0
    var silentFor: TimeInterval = 0

    public init(curvePeakDB: Double, tuning: Tuning = .adaptive) {
        self.curvePeakDB = curvePeakDB
        learnedPeakDB = curvePeakDB
        appliedDB = 0
        appliedDB = targetDB(tuning)
    }

    public static func safeDB(_ curvePeakDB: Double) -> Double { -max(0, curvePeakDB) }

    public var safeDB: Double { Self.safeDB(curvePeakDB) }

    public func targetDB(_ tuning: Tuning) -> Double {
        min(tuning.maxGainDB, max(safeDB, tuning.peakTargetDB - learnedPeakDB))
    }

    /// Jump to the target at once (the EQ or the strategy changed, which is audible anyway).
    public mutating func settle(_ tuning: Tuning) {
        appliedDB = targetDB(tuning)
    }

    public mutating func curveChanged(to newPeakDB: Double, tuning: Tuning = .adaptive) {
        guard abs(newPeakDB - curvePeakDB) > 1e-6 else { return }
        learnedPeakDB += newPeakDB - curvePeakDB
        curvePeakDB = newPeakDB
        learnedPeakDB = min(learnedPeakDB, max(curvePeakDB, 0))
        settle(tuning)
    }

    /// Feed one metering window. `eqPeakDB` is the post-filter, pre-preamp peak (dBFS),
    /// `inputPeakDB` the peak entering the EQ. Returns the preamp to apply now.
    @discardableResult
    public mutating func update(eqPeakDB: Double, inputPeakDB: Double, dt: TimeInterval,
                                tuning: Tuning = .adaptive) -> Double {
        sinceRaise += dt
        silentFor = inputPeakDB < Self.silenceDB ? silentFor + dt : 0

        if eqPeakDB > learnedPeakDB {
            learnedPeakDB = min(eqPeakDB, max(curvePeakDB, 0) + 1)
            sinceRaise = 0
        } else if inputPeakDB >= tuning.loudInputDB && sinceRaise >= tuning.hold {
            // No lower than needed to reach the gain limit (with 1 dB to spare).
            let floor = max(eqPeakDB, tuning.peakTargetDB - tuning.maxGainDB - 1)
            learnedPeakDB = max(floor, learnedPeakDB - tuning.decayPerSecond * dt)
        }

        let target = targetDB(tuning)
        if target < appliedDB {
            appliedDB = target
        } else if silentFor >= Self.gapSeconds {
            appliedDB = target
        } else {
            appliedDB = min(target, appliedDB + tuning.risePerSecond * dt)
        }
        return appliedDB
    }
}
