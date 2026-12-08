@_exported import DSPCore
import Foundation

/// Owns one C engine. Create a new one when the output sample rate changes.
public final class DSPEngine: @unchecked Sendable {
    public let pointer: OpaquePointer
    public let inputRate: Double
    public let outputRate: Double

    public init?(inputRate: Double = 48000, outputRate: Double, maxFrames: UInt32 = 8192) {
        guard let p = syseq_create(inputRate, outputRate, maxFrames) else { return nil }
        pointer = p
        self.inputRate = inputRate
        self.outputRate = outputRate
    }

    deinit { syseq_destroy(pointer) }

    public typealias Pull = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<Float>?, UInt32) -> UInt32
    public typealias Avail = @convention(c) (UnsafeMutableRawPointer?) -> UInt32
    public typealias Discard = @convention(c) (UnsafeMutableRawPointer?, UInt32) -> Void

    public func setSource(pull: Pull, available: Avail, discard: Discard) {
        syseq_set_source(pointer, pull, available, discard, nil)
    }

    public func setMuted(_ muted: Bool) { syseq_set_muted(pointer, muted ? 1 : 0) }

    /// Pushes a filter set. `bands` are designed at this engine's output rate.
    public func apply(bands: [EQBand], preampDB: Double, limiter: Bool, ceilingDB: Double = -0.3) {
        var p = syseq_params()
        let coeffs = EQCurve(bands: Array(bands.prefix(Int(SYSEQ_MAX_BIQUADS))), sampleRate: outputRate).coefficients
        p.count = UInt32(coeffs.count)
        withUnsafeMutableBytes(of: &p.sections) { raw in
            let s = raw.bindMemory(to: syseq_biquad.self)
            for (i, c) in coeffs.enumerated() {
                s[i] = syseq_biquad(b0: c.b0, b1: c.b1, b2: c.b2, a1: c.a1, a2: c.a2)
            }
        }
        p.gain = Float(pow(10, preampDB / 20))
        p.limiter = limiter ? 1 : 0
        p.ceiling = Float(pow(10, ceilingDB / 20))
        syseq_set_params(pointer, &p)
    }

    public struct Meters: Sendable {
        public var inputPeakDB: Double
        public var eqPeakDB: Double
        public var outputPeakDB: Double
        public var limiterReductionDB: Double
        public var underruns: UInt32
        public var bufferedMs: Double
        public var targetMs: Double
        public var driftPPM: Double
        public var receiving: Bool
    }

    public func readMeters(reset: Bool = true) -> Meters {
        var m = syseq_meters()
        syseq_read_meters(pointer, &m, reset ? 1 : 0)
        func db(_ x: Float) -> Double { x > 1e-9 ? 20 * log10(Double(x)) : -180 }
        return Meters(inputPeakDB: db(m.inPeak), eqPeakDB: db(m.eqPeak), outputPeakDB: db(m.outPeak),
                      limiterReductionDB: -db(max(m.minGain, 1e-9)), underruns: m.underruns,
                      bufferedMs: Double(m.bufferedMs), targetMs: Double(m.targetMs),
                      driftPPM: Double(m.driftPPM), receiving: m.receiving != 0)
    }

    /// Total added latency in ms (jitter buffer target + resampler + limiter), for display.
    public func latencyMs(targetMs: Double) -> Double {
        targetMs + 32 / inputRate * 1000 + Double(syseq_limiter_latency(pointer)) / outputRate * 1000
    }
}
