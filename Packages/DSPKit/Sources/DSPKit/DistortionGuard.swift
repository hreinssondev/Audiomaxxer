import Foundation

/// Turns the bass down a little when the gain would make it distort badly, and back up once it
/// wouldn't. The gain itself stays as set.
///
/// Distortion here is bass (below ~120 Hz) that the gain pushes past full scale: clipped, or
/// driving the limiter so hard that its gain follows the bass waveform and turns fuzzy. Some of
/// that is allowed, so only big bass overs are touched:
///
/// - With the limiter the bass may go `allowedBassDB` into it; with the bass limiter, which turns
///   the bass down cleanly itself, `allowedBassWithBassLimiterDB`.
/// - Without either it clips; `allowedBassClipDB` of that is accepted.
/// - A single 0.1 s spike is ignored: it acts on the second-highest of the last `window`
///   metering windows, so it needs two of them within half a second.
///
/// What goes beyond is taken off the bass with a low shelf at `shelfHz` after the EQ, by at most
/// `maxCutDB`: past that, the rest is allowed to distort. Mid and treble peaks are left to the
/// limiter (or clip). It cuts at once; after `hold` without needing more it gives the bass back at
/// `releasePerSecond`. It can't hear distortion in the recording or in the headphones.
public struct DistortionGuard: Hashable, Sendable {
    public static let ceilingDB = -0.3
    public static let allowedBassDB = 9.0
    public static let allowedBassWithBassLimiterDB = 15.0
    public static let allowedBassClipDB = 2.5
    public static let maxCutDB = 6.0
    public static let shelfHz = 120.0
    public static let window = 5
    public static let hold: TimeInterval = 3
    public static let releasePerSecond = 0.5

    /// How far the guard wants the bass down now, dB (0...`maxCutDB`).
    public private(set) var bassCutDB: Double = 0
    var sinceHit: TimeInterval = 0
    /// What each of the last `window` metering windows needed, oldest first.
    var recent: [Double] = []

    public init() {}

    /// The cut as applied: in 0.25 dB steps, so the EQ is only updated now and then.
    public var appliedCutDB: Double { (bassCutDB * 4).rounded() / 4 }

    /// The low shelf that makes the cut; nil while there is none.
    public var shelf: EQBand? {
        appliedCutDB > 0 ? EQBand(type: .lowShelf, frequency: Self.shelfHz, gain: -appliedCutDB, q: 0.7) : nil
    }

    /// Feed one metering window. `bassPeakDB` is the bass peak (dBFS) after the EQ, before the
    /// gain, measured with `appliedCutDB` in place (the guard adds it back); `gainDB` is the gain.
    /// `bassLimiter` counts with or without `limiter`. Returns the cut to apply now.
    @discardableResult
    public mutating func update(bassPeakDB: Double, gainDB: Double, limiter: Bool, bassLimiter: Bool = false,
                                dt: TimeInterval) -> Double {
        let uncut = bassPeakDB + appliedCutDB
        let over = uncut + gainDB - Self.ceilingDB  // how far the bass would go past the ceiling
        let allowed = bassLimiter ? Self.allowedBassWithBassLimiterDB
            : limiter ? Self.allowedBassDB : Self.allowedBassClipDB
        let needed = min(Self.maxCutDB, max(0, over - allowed))
        recent.append(needed)
        if recent.count > Self.window { recent.removeFirst() }
        let sustained = recent.count < 2 ? 0 : recent.sorted(by: >)[1]

        sinceHit += dt
        if sustained > bassCutDB {
            bassCutDB = sustained
            sinceHit = 0
        } else if sinceHit >= Self.hold {
            bassCutDB = max(sustained, bassCutDB - Self.releasePerSecond * dt)
        }
        return bassCutDB
    }

    public mutating func reset() {
        bassCutDB = 0
        sinceHit = 0
        recent.removeAll()
    }
}
