import Foundation

/// Combined response of a set of filters.
public struct EQCurve: Sendable {
    public let sampleRate: Double
    public let coefficients: [BiquadCoefficients]

    public init(bands: [EQBand], sampleRate: Double) {
        self.sampleRate = sampleRate
        coefficients = bands.map {
            BiquadCoefficients.design($0.type, frequency: $0.frequency, gainDB: $0.gain, q: $0.q,
                                      sampleRate: sampleRate)
        }
    }

    public func gainDB(at f: Double) -> Double {
        guard !coefficients.isEmpty else { return 0 }
        // Same as summing BiquadCoefficients.magnitudeDB, with the trig done once per frequency.
        let w = 2 * Double.pi * f / sampleRate
        let c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w)
        var product = 1.0, db = 0.0
        for c in coefficients {
            let nr = c.b0 + c.b1 * c1 + c.b2 * c2, ni = -(c.b1 * s1 + c.b2 * s2)
            let dr = 1 + c.a1 * c1 + c.a2 * c2, di = -(c.a1 * s1 + c.a2 * s2)
            let num = nr * nr + ni * ni, den = dr * dr + di * di
            guard num > 0, den > 0 else { return -200 }
            product *= num / den
            // Fold into dB now and then so the product can't overflow or underflow.
            if product > 1e100 || product < 1e-100 { db += 10 * log10(product); product = 1 }
        }
        return db + 10 * log10(product)
    }

    /// Log-spaced points for drawing.
    public func points(count: Int = 200, from lo: Double = 20, to hi: Double = 20000) -> [(f: Double, db: Double)] {
        let hi = min(hi, sampleRate * 0.49)
        return (0..<count).map { i in
            let f = lo * pow(hi / lo, Double(i) / Double(count - 1))
            return (f, gainDB(at: f))
        }
    }

    /// Highest gain anywhere in the audible band (dB, may be negative).
    /// Dense log grid, then a golden-section refinement around the best point.
    public var peakDB: Double {
        guard !coefficients.isEmpty else { return 0 }
        let lo = 10.0, hi = min(22000, sampleRate * 0.49)
        let n = 2048
        var bestI = 0
        var best = -Double.infinity
        var grid = [Double](repeating: 0, count: n)
        for i in 0..<n {
            grid[i] = lo * pow(hi / lo, Double(i) / Double(n - 1))
            let g = gainDB(at: grid[i])
            if g > best { best = g; bestI = i }
        }
        var a = grid[max(bestI - 1, 0)], b = grid[min(bestI + 1, n - 1)]
        let phi = (sqrt(5.0) - 1) / 2
        for _ in 0..<40 {
            let c = b - phi * (b - a), d = a + phi * (b - a)
            if gainDB(at: c) > gainDB(at: d) { b = d } else { a = c }
        }
        return max(best, gainDB(at: (a + b) / 2))
    }
}
