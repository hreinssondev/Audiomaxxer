import Foundation

/// Lowers the gain when it would make the sound distort, and gives it back once it doesn't.
///
/// Distortion here is what the gain itself causes: the EQ'd signal pushed past full scale.
/// With the limiter on, up to `allowedLimitingDB` of peak limiting is accepted (it is hard to
/// hear, and Loud deliberately uses 3 dB); past that the limiter audibly squashes the music.
/// Without the limiter, anything over the ceiling clips.
///
/// Each metering window says how far over that the loudest peak went with the gain before the
/// guard (`eqPeakDB + gainDB`). The guard drops at once by that much; after `hold` without
/// needing more it gives the gain back at `releasePerSecond`, never past what is still needed.
/// It can't hear distortion that is in the recording or in the headphones.
public struct DistortionGuard: Hashable, Sendable {
    public static let ceilingDB = -0.3
    public static let allowedLimitingDB = 4.0
    public static let hold: TimeInterval = 3
    public static let releasePerSecond = 0.5

    /// How much the guard is lowering the gain now, dB (≥ 0).
    public private(set) var reductionDB: Double = 0
    var sinceHit: TimeInterval = 0

    public init() {}

    /// Feed one metering window. `eqPeakDB` is the post-EQ, pre-gain peak (dBFS) and `gainDB`
    /// the gain before the guard. Returns the reduction to apply now.
    @discardableResult
    public mutating func update(eqPeakDB: Double, gainDB: Double, limiter: Bool,
                                dt: TimeInterval) -> Double {
        let allowed = Self.ceilingDB + (limiter ? Self.allowedLimitingDB : 0)
        let needed = max(0, eqPeakDB + gainDB - allowed)
        sinceHit += dt
        if needed > reductionDB {
            reductionDB = needed
            sinceHit = 0
        } else if sinceHit >= Self.hold {
            reductionDB = max(needed, reductionDB - Self.releasePerSecond * dt)
        }
        return reductionDB
    }

    public mutating func reset() {
        reductionDB = 0
        sinceHit = 0
    }
}
