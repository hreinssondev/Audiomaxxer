import Foundation

/// Lowers the gain when it would make the sound distort badly, and gives it back once it doesn't.
///
/// Distortion here is what the gain itself causes: the EQ'd signal pushed past full scale.
/// Only big, lasting distortion counts; small and short overs are left alone:
///
/// - **Bass** (below ~120 Hz) driving the limiter is what is heard: the limiter's gain then
///   follows the bass waveform and it turns fuzzy. Up to `allowedBassDB` is accepted (more
///   than Loud's 3 dB push). With the bass limiter the bass is turned down on its own and
///   cleanly instead, so it may go much further (`allowedBassWithBassLimiterDB`) before the
///   guard lowers everything.
/// - **Everything together** may go `allowedPeakDB` into the limiter: short treble and drum
///   peaks limited that much are hard to hear.
/// - Without the limiter it clips instead, so the allowances are small
///   (`allowedBassClipDB`, `allowedPeakClipDB`). The bass limiter works without the limiter
///   too, so with it the bass keeps `allowedBassWithBassLimiterDB`.
/// - A single 0.1 s spike is ignored: it acts on the second-highest of the last `window`
///   metering windows, so it needs two of them within half a second.
///
/// It drops at once by what is needed; after `hold` without needing more it gives the gain
/// back at `releasePerSecond`, never past what is still needed. It can't hear distortion that
/// is in the recording or in the headphones.
public struct DistortionGuard: Hashable, Sendable {
    public static let ceilingDB = -0.3
    public static let allowedBassDB = 6.0
    public static let allowedBassWithBassLimiterDB = 15.0
    public static let allowedPeakDB = 12.0
    public static let allowedBassClipDB = 0.5
    public static let allowedPeakClipDB = 2.0
    public static let window = 5
    public static let hold: TimeInterval = 3
    public static let releasePerSecond = 0.5

    /// How much the guard is lowering the gain now, dB (≥ 0).
    public private(set) var reductionDB: Double = 0
    var sinceHit: TimeInterval = 0
    /// What each of the last `window` metering windows needed, oldest first.
    var recent: [Double] = []

    public init() {}

    /// Feed one metering window. `eqPeakDB` and `bassPeakDB` are the post-EQ, pre-gain peaks
    /// (dBFS) of everything and of the bass alone; `gainDB` is the gain before the guard.
    /// Returns the reduction to apply now.
    @discardableResult
    public mutating func update(eqPeakDB: Double, bassPeakDB: Double, gainDB: Double,
                                limiter: Bool, bassLimiter: Bool = false, dt: TimeInterval) -> Double {
        let over = gainDB - Self.ceilingDB  // how far a 0 dBFS peak would go over the ceiling
        let bassAllowed = bassLimiter ? Self.allowedBassWithBassLimiterDB
            : limiter ? Self.allowedBassDB : Self.allowedBassClipDB
        let needed = max(0,
                         bassPeakDB + over - bassAllowed,
                         eqPeakDB + over - (limiter ? Self.allowedPeakDB : Self.allowedPeakClipDB))
        recent.append(needed)
        if recent.count > Self.window { recent.removeFirst() }
        let sustained = recent.count < 2 ? 0 : recent.sorted(by: >)[1]

        sinceHit += dt
        if sustained > reductionDB {
            reductionDB = sustained
            sinceHit = 0
        } else if sinceHit >= Self.hold {
            reductionDB = max(sustained, reductionDB - Self.releasePerSecond * dt)
        }
        return reductionDB
    }

    public mutating func reset() {
        reductionDB = 0
        sinceHit = 0
        recent.removeAll()
    }
}
