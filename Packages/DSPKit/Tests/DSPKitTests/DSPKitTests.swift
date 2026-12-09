import DSPCore
@testable import DSPKit
import XCTest

final class BiquadTests: XCTestCase {
    func testPeakGainAtCentre() {
        let c = BiquadCoefficients.design(.peak, frequency: 1000, gainDB: 6, q: 1.41, sampleRate: 48000)
        XCTAssertEqual(c.magnitudeDB(at: 1000, sampleRate: 48000), 6, accuracy: 0.01)
        XCTAssertEqual(c.magnitudeDB(at: 20, sampleRate: 48000), 0, accuracy: 0.05)
    }

    func testShelves() {
        let ls = BiquadCoefficients.design(.lowShelf, frequency: 105, gainDB: 6.5, q: 0.7, sampleRate: 48000)
        XCTAssertEqual(ls.magnitudeDB(at: 15, sampleRate: 48000), 6.5, accuracy: 0.15)
        XCTAssertEqual(ls.magnitudeDB(at: 105, sampleRate: 48000), 3.25, accuracy: 0.1)
        XCTAssertEqual(ls.magnitudeDB(at: 5000, sampleRate: 48000), 0, accuracy: 0.05)
        let hs = BiquadCoefficients.design(.highShelf, frequency: 10000, gainDB: -3, q: 0.7, sampleRate: 48000)
        XCTAssertEqual(hs.magnitudeDB(at: 20000, sampleRate: 48000), -3, accuracy: 0.3)
    }

    func testCurvePeak() {
        let bands = [EQBand(type: .peak, frequency: 3000, gain: 5, q: 4),
                     EQBand(type: .peak, frequency: 100, gain: -3, q: 1)]
        XCTAssertEqual(EQCurve(bands: bands, sampleRate: 48000).peakDB, 5, accuracy: 0.05)
        XCTAssertEqual(EQCurve(bands: [], sampleRate: 48000).peakDB, 0)
    }
}

final class AutoEqTests: XCTestCase {
    let hd600 = """
    Preamp: -6.3 dB
    Filter 1: ON LSC Fc 105 Hz Gain 6.5 dB Q 0.70
    Filter 2: ON PK Fc 125 Hz Gain -2.7 dB Q 0.55
    Filter 3: ON PK Fc 8445 Hz Gain 3.3 dB Q 1.61
    Filter 4: ON PK Fc 522 Hz Gain 0.7 dB Q 1.02
    Filter 5: ON PK Fc 1298 Hz Gain -1.2 dB Q 2.14
    Filter 6: ON HSC Fc 10000 Hz Gain -3.1 dB Q 0.70
    Filter 7: ON PK Fc 3158 Hz Gain -1.8 dB Q 3.67
    Filter 8: ON PK Fc 2166 Hz Gain 0.9 dB Q 3.32
    Filter 9: ON PK Fc 6639 Hz Gain 2.2 dB Q 5.82
    Filter 10: ON PK Fc 5433 Hz Gain -1.2 dB Q 5.70
    """

    func testParseParametric() {
        let (pre, bands) = AutoEq.parseParametric(hd600)
        XCTAssertEqual(pre, -6.3)
        XCTAssertEqual(bands.count, 10)
        XCTAssertEqual(bands[0].type, .lowShelf)
        XCTAssertEqual(bands[5].type, .highShelf)
        XCTAssertEqual(bands[8].q, 5.82)
        // AutoEq's own preamp is the curve's peak (rounded) — ours should agree closely.
        let peak = EQCurve(bands: bands, sampleRate: 48000).peakDB
        XCTAssertEqual(peak, 6.3, accuracy: 0.4)
    }

    func testParseIndex() {
        let text = """
        # Index
        - [Sennheiser HD 600](./oratory1990/over-ear/Sennheiser%20HD%20600) by oratory1990
        - [AAW x Custom Art Project 4+2 (bass filter)](./crinacle/711%20in-ear/AAW%20x%20Custom%20Art%20Project%204+2%20(bass%20filter)) by crinacle on 711
        """
        let e = AutoEq.parseIndex(text)
        XCTAssertEqual(e.count, 2)
        XCTAssertEqual(e[0].name, "Sennheiser HD 600")
        XCTAssertEqual(e[0].source, "oratory1990")
        XCTAssertEqual(e[0].parametricURL?.absoluteString,
                       "https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/oratory1990/over-ear/Sennheiser%20HD%20600/Sennheiser%20HD%20600%20ParametricEQ.txt")
        XCTAssertEqual(e[1].name, "AAW x Custom Art Project 4+2 (bass filter)")
        XCTAssertEqual(e[1].source, "crinacle on 711")
        XCTAssertTrue(e[1].path.hasSuffix("(bass%20filter)"))
        XCTAssertEqual(AutoEq.search(e, query: "hd 600").map(\.name), ["Sennheiser HD 600"])
    }

    func testProfileLayering() {
        var p = Profile(name: "x")
        XCTAssertEqual(p.layers.map(\.kind), [.parametric, .graphic10, .autoEq, .crossfeed])
        XCTAssertEqual(p.layers[0].bands.count, 5)
        XCTAssertNil(p.layers[2].autoEq)
        XCTAssertTrue(p.activeBands.isEmpty, "five flat bands, a flat graphic EQ and no headphone yet")
        XCTAssertFalse(p.layers[3].enabled, "crossfeed starts off")
        XCTAssertEqual(p.layers[3].crossfeedPreset, .bs2bDefault)
        XCTAssertNil(p.activeCrossfeed)
        p.layers[3].enabled = true
        p.layers[3].crossfeedPreset = .bs2bRelax
        XCTAssertEqual(p.activeCrossfeed, .bs2bRelax)
        XCTAssertTrue(p.activeBands.isEmpty, "crossfeed adds no filters")
        p.layers[0].bands[2].gain = 2
        p.layers[1].gains[0] = 3
        p.layers[2] = .autoEq(AutoEqSource(headphone: "HD 600", source: "o", filePreampDB: -6.3),
                              bands: AutoEq.parseParametric(hd600).bands)
        XCTAssertEqual(p.layers[2].name, "AutoEq")
        XCTAssertEqual(p.activeBands.count, 12)
        p.layers[2].enabled = false
        XCTAssertEqual(p.activeBands.count, 2)
        p.layers[0].enabled = false
        p.layers[1].enabled = false
        p.layers[2].enabled = true
        XCTAssertEqual(p.activeBands.count, 10)
    }

    func testGraphicKindSwitchKeepsTheCurve() {
        var l = EQLayer(kind: .graphic10)
        l.gains = [6, 6, 3, 0, 0, 0, -2, -4, -4, 0]
        l.setGraphicKind(.graphic32)
        XCTAssertEqual(l.kind, .graphic32)
        XCTAssertEqual(l.gains.count, 32)
        XCTAssertEqual(l.gains[0], 6, "below 32 Hz holds the first band")
        let fs = LayerKind.graphic32.graphicFrequencies
        let at1k = fs.indices.min { abs(fs[$0] - 1000) < abs(fs[$1] - 1000) }!
        XCTAssertEqual(l.gains[at1k], 0, accuracy: 0.5)
        let at6k = fs.indices.min { abs(fs[$0] - 6000) < abs(fs[$1] - 6000) }!
        XCTAssertEqual(l.gains[at6k], -4, accuracy: 0.5)
        l.setGraphicKind(.graphic10)
        for (a, b) in zip(l.gains, [6.0, 6, 3, 0, 0, 0, -2, -4, -4, 0]) {
            XCTAssertEqual(a, b, accuracy: 0.5, "there and back stays within one 0.5 dB step")
        }
    }

    func testNormalizeLayers() throws {
        var p = Profile(name: "x")
        let hd = EQLayer.autoEq(AutoEqSource(headphone: "HD 600", source: "o", filePreampDB: -6.3),
                                bands: AutoEq.parseParametric(hd600).bands)
        var extraParametric = EQLayer(kind: .parametric, name: "Parametric 2")
        extraParametric.bands[1].gain = -3
        var g32 = EQLayer(kind: .graphic32)
        g32.gains[10] = 2
        var g10 = EQLayer(kind: .graphic10)
        g10.gains[5] = 1
        // As an earlier build could save it: layers added freely, in any order.
        p.layers = [EQLayer(kind: .parametric), EQLayer(kind: .autoEq), g10, extraParametric, hd, g32]
        p.normalizeLayers()
        XCTAssertEqual(p.layers.map(\.kind), [.parametric, .graphic32, .autoEq, .crossfeed])
        XCTAssertEqual(p.layers.map(\.name), ["Parametric", "Graphic EQ", "AutoEq", "Crossfeed"])
        XCTAssertEqual(p.layers[0].bands.count, 6, "the extra layer's audible band joined")
        XCTAssertEqual(p.layers[2].autoEq?.headphone, "HD 600", "the AutoEq layer with a headphone wins")
        XCTAssertEqual(p.layers[1].gains[10], 2)
        let fs = LayerKind.graphic32.graphicFrequencies
        let at1k = fs.indices.min { abs(fs[$0] - 1000) < abs(fs[$1] - 1000) }!
        XCTAssertEqual(p.layers[1].gains[at1k], 1, accuracy: 0.5, "the 10-band layer's 1 kHz boost was added in")

        // A saved profile from before the graphic EQ was fixed gets one.
        p.layers = [EQLayer(kind: .parametric), EQLayer(kind: .autoEq)]
        let decoded = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(decoded.layers.map(\.kind), [.parametric, .graphic10, .autoEq, .crossfeed])
    }

    func testGraphic32() {
        let k = LayerKind.graphic32
        XCTAssertEqual(k.graphicFrequencies.count, 32)
        XCTAssertEqual(k.graphicFrequencies.first!, 20, accuracy: 1e-9)
        XCTAssertEqual(k.graphicFrequencies.last!, 20000, accuracy: 1e-6)
        var l = EQLayer(kind: k)
        XCTAssertEqual(l.gains.count, 32)
        XCTAssertTrue(l.isFlat)
        l.gains[17] = 4
        let curve = EQCurve(bands: l.filters, sampleRate: 48000)
        XCTAssertEqual(curve.gainDB(at: k.graphicFrequencies[17]), 4, accuracy: 0.01)
        // Third-octave-ish: the neighbouring band centres are down to about a quarter of the boost.
        XCTAssertLessThan(curve.gainDB(at: k.graphicFrequencies[18]), 1.5)
    }

    func testCurveMatchesSectionSum() {
        let bands = AutoEq.parseParametric(hd600).bands
        let curve = EQCurve(bands: bands, sampleRate: 44100)
        for f in [20.0, 105, 1000, 5433, 18000] {
            let sum = curve.coefficients.reduce(0) { $0 + $1.magnitudeDB(at: f, sampleRate: 44100) }
            XCTAssertEqual(curve.gainDB(at: f), sum, accuracy: 1e-9)
        }
    }

    func testReadsVersion01Profiles() throws {
        let json = """
        {"id":"6F1C5A3E-2B7C-4D5E-9F10-1A2B3C4D5E6F","name":"Old",
         "autoEq":{"enabled":false,"headphone":"HD 600","source":"oratory1990","filePreampDB":-6.3,
                   "bands":[{"id":"7F1C5A3E-2B7C-4D5E-9F10-1A2B3C4D5E6F","type":"PK","frequency":100,"gain":3,"q":1,"enabled":true}]},
         "parametric":{"enabled":true,"bands":[{"id":"8F1C5A3E-2B7C-4D5E-9F10-1A2B3C4D5E6F","type":"HSC","frequency":9000,"gain":-2,"q":0.7,"enabled":true}]},
         "graphic":{"enabled":true,"gains":[0,0,1.5,0,0,0,0,0,0,0]},
         "preamp":{"mode":"manual","strategy":"safe","manualDB":-4,"limiter":true},
         "pinnedOutputs":[{"uid":"x","name":"AirPods"}]}
        """
        let p = try JSONDecoder().decode(Profile.self, from: Data(json.utf8))
        XCTAssertEqual(p.layers.map(\.kind), [.parametric, .graphic10, .autoEq, .crossfeed])
        XCTAssertEqual(p.layers[0].bands.map(\.type), [.highShelf])
        XCTAssertFalse(p.layers[2].enabled)
        XCTAssertEqual(p.layers[2].autoEq?.headphone, "HD 600")
        XCTAssertEqual(p.layers[1].gains[2], 1.5)
        XCTAssertEqual(p.preamp.manualDB, -4)
        XCTAssertEqual(p.preamp.strategy, .safe)
        XCTAssertTrue(p.preamp.distortionGuard)  // saved before the guard existed
        XCTAssertTrue(p.preamp.bassLimiter)      // and before the bass limiter
        XCTAssertEqual(p.pinnedOutputs.first?.name, "AirPods")

        // And the new format round-trips.
        let again = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(again, p)
    }
}

final class EngineTests: XCTestCase {
    func sine(_ f: Double, amp: Float, n: Int, sr: Double) -> [Float] {
        (0..<n).map { amp * Float(sin(2 * .pi * f * Double($0) / sr)) }
    }

    func peak(_ x: ArraySlice<Float>) -> Float { x.reduce(0) { max($0, abs($1)) } }

    func testFiltersGainAndFade() {
        let eng = DSPEngine(outputRate: 48000)!
        eng.apply(bands: [EQBand(type: .peak, frequency: 1000, gain: 6, q: 1)], preampDB: -2, limiter: false)
        var l = sine(1000, amp: 0.25, n: 48000, sr: 48000), r = l
        amx_process(eng.pointer, &l, &r, UInt32(l.count))
        // +6 dB filter, −2 dB preamp => +4 dB
        XCTAssertEqual(Double(peak(l[24000...])), 0.25 * pow(10, 4.0 / 20), accuracy: 0.003)
        let m = eng.readMeters()
        XCTAssertEqual(m.eqPeakDB, 20 * log10(0.5), accuracy: 0.1)
    }

    func testBassMeterSeesBassNotTreble() {
        func bassDB(_ f: Double) -> Double {
            let eng = DSPEngine(outputRate: 48000)!
            eng.apply(bands: [], preampDB: 0, limiter: false)
            var l = sine(f, amp: 0.5, n: 48000, sr: 48000), r = l
            // Warm up first: an abruptly starting sine rings the low-pass once.
            var wl = Array(l[..<24000]), wr = wl
            amx_process(eng.pointer, &wl, &wr, UInt32(wl.count))
            _ = eng.readMeters(reset: true)
            l = Array(l[24000...]); r = l
            amx_process(eng.pointer, &l, &r, UInt32(l.count))
            return eng.readMeters().eqBassPeakDB
        }
        XCTAssertEqual(bassDB(50), 20 * log10(0.5), accuracy: 0.5)   // passes
        XCTAssertLessThan(bassDB(2000), 20 * log10(0.5) - 40)         // well below
    }

    /// Amplitude of the `f` Hz component of `x` (whole cycles in `x` for an exact bin).
    func amplitude(_ x: ArraySlice<Float>, _ f: Double, sr: Double) -> Double {
        var re = 0.0, im = 0.0
        for (k, v) in x.enumerated() {
            let ph = 2 * .pi * f * Double(k) / sr
            re += Double(v) * cos(ph)
            im -= Double(v) * sin(ph)
        }
        return 2 * (re * re + im * im).squareRoot() / Double(x.count)
    }

    func testBassLimiterKeepsBassCleanAndTheRestAsLoud() {
        let sr = 48000.0
        // A bass note 6 dB over full scale with a quiet 2 kHz tone on top, 3 s.
        let bass = sine(50, amp: 2.0, n: 3 * 48000, sr: sr), tone = sine(2000, amp: 0.1, n: 3 * 48000, sr: sr)
        let input = zip(bass, tone).map { $0 + $1 }
        func run(bassLimiter: Bool, limiter: Bool = true) -> (bass: Double, harmonic: Double, tone: Double) {
            let eng = DSPEngine(outputRate: sr)!
            eng.apply(bands: [], preampDB: 0, limiter: limiter, bassLimiter: bassLimiter)
            var l = input, r = input
            amx_process(eng.pointer, &l, &r, UInt32(l.count))
            let s = l[96000..<144000]  // the last second, settled
            return (amplitude(s, 50, sr: sr), amplitude(s, 150, sr: sr), amplitude(s, 2000, sr: sr))
        }
        let on = run(bassLimiter: true), off = run(bassLimiter: false)
        let ceiling = pow(10, DSPEngine.bassCeilingDB / 20)
        // The crossover lets x⁴/(1+x⁴) of 50 Hz through the upper band (x = 50/120), unlimited.
        let x4: Double = pow(50.0 / 120.0, 4.0), leak = 2.0 * x4 / (1 + x4)
        // On: the bass band is held at its ceiling, cleanly, and the tone keeps its level.
        XCTAssertEqual(on.bass, ceiling + leak, accuracy: 0.01)
        XCTAssertLessThan(20 * log10(on.harmonic / on.bass), -40)
        XCTAssertEqual(on.tone, 0.1, accuracy: 0.005)
        // Off: the fast limiter squashes everything: more distortion, the tone turned down too.
        XCTAssertGreaterThan(off.harmonic / off.bass, 3 * on.harmonic / on.bass)
        XCTAssertLessThan(off.tone, 0.07)
        // It works without the limiter too.
        let alone = run(bassLimiter: true, limiter: false)
        XCTAssertEqual(alone.bass, ceiling + leak, accuracy: 0.01)
        XCTAssertLessThan(20 * log10(alone.harmonic / alone.bass), -40)
        XCTAssertEqual(alone.tone, 0.1, accuracy: 0.005)
    }

    func testCrossfeedPresets() {
        XCTAssertEqual(CrossfeedPreset.allCases.map(\.label),
                       ["BS2B default (700 Hz, 4.5 dB)", "BS2B popular (700 Hz, 6 dB)", "BS2B relax (650 Hz, 9.5 dB)"])
        XCTAssertEqual(CrossfeedPreset.allCases.map(\.cutoffHz), [700, 700, 650])
        XCTAssertEqual(CrossfeedPreset.allCases.map(\.levelDB), [4.5, 6, 9.5])
    }

    func testCrossfeed() {
        let sr = 48000.0, n = 48000
        /// Output amplitudes (left, right) at `f` for a sine in the left (or both) channel(s).
        func run(_ preset: CrossfeedPreset?, f: Double, mono: Bool = false) -> (l: Double, r: Double) {
            let eng = DSPEngine(outputRate: sr)!
            eng.apply(bands: [], preampDB: 0, limiter: false, crossfeed: preset)
            let x = sine(f, amp: 0.25, n: n, sr: sr)
            var l = x, r = mono ? x : [Float](repeating: 0, count: n)
            amx_process(eng.pointer, &l, &r, UInt32(n))
            return (amplitude(l[24000..<48000], f, sr: sr), amplitude(r[24000..<48000], f, sr: sr))
        }
        // Off: nothing crosses over.
        let off = run(nil, f: 60)
        XCTAssertEqual(off.l, 0.25, accuracy: 0.002)
        XCTAssertLessThan(off.r, 1e-4)
        for p in CrossfeedPreset.allCases {
            // Bass: the other ear gets it `levelDB` quieter (a little more at 60 Hz than at DC).
            let bass = run(p, f: 60)
            XCTAssertEqual(20 * log10(bass.l / bass.r), p.levelDB, accuracy: 0.4, "\(p)")
            // Highs barely cross over.
            let high = run(p, f: 10000)
            XCTAssertLessThan(20 * log10(high.r / high.l), -20, "\(p)")
            // Mono bass keeps its level.
            let mono = run(p, f: 60, mono: true)
            XCTAssertEqual(mono.l, 0.25, accuracy: 0.01, "\(p)")
            XCTAssertEqual(mono.r, 0.25, accuracy: 0.01, "\(p)")
        }
    }

    func testLimiterHoldsCeiling() {
        let eng = DSPEngine(outputRate: 48000)!
        eng.apply(bands: [], preampDB: 0, limiter: true, ceilingDB: -0.3)
        var l = sine(200, amp: 2.0, n: 48000, sr: 48000), r = l
        // Sharp transient too.
        l[30000] = 4; r[30000] = -4
        amx_process(eng.pointer, &l, &r, UInt32(l.count))
        let ceiling = Float(pow(10, -0.3 / 20))
        XCTAssertLessThanOrEqual(peak(l[1500...]), ceiling + 1e-4)
        XCTAssertLessThanOrEqual(peak(r[1500...]), ceiling + 1e-4)
        XCTAssertGreaterThan(eng.readMeters().limiterReductionDB, 6)
    }

    func testResamplerIdentityAndRate() {
        // 48k -> 48k: amplitude preserved
        do {
            let rs = amx_resampler_create(48000, 48000, 8192)!
            defer { amx_resampler_destroy(rs) }
            let x = sine(1000, amp: 0.5, n: 48000, sr: 48000)
            var inter = [Float](repeating: 0, count: x.count * 2)
            for i in x.indices { inter[2 * i] = x[i]; inter[2 * i + 1] = x[i] }
            var outL = [Float](), outR = [Float]()
            var off = 0
            while outL.count < 40000 {
                let need = Int(amx_resampler_needed(rs, 512, 1.0))
                inter.withUnsafeBufferPointer { amx_resampler_push(rs, $0.baseAddress! + off * 2, UInt32(need)) }
                off += need
                var l = [Float](repeating: 0, count: 512), r = l
                amx_resampler_pull(rs, &l, &r, 512, 1.0)
                outL += l; outR += r
            }
            XCTAssertEqual(Double(peak(outL[2000...])), 0.5, accuracy: 0.001)
        }
        // 48k -> 44.1k: 1 kHz stays 1 kHz (count zero crossings over one second of output)
        do {
            let rs = amx_resampler_create(48000, 44100, 8192)!
            defer { amx_resampler_destroy(rs) }
            let x = sine(1000, amp: 0.5, n: 96000, sr: 48000)
            var inter = [Float](repeating: 0, count: x.count * 2)
            for i in x.indices { inter[2 * i] = x[i]; inter[2 * i + 1] = x[i] }
            var out = [Float]()
            var off = 0
            let ratio = 48000.0 / 44100.0
            while out.count < 44100 + 1000 {
                let need = Int(amx_resampler_needed(rs, 441, ratio))
                inter.withUnsafeBufferPointer { amx_resampler_push(rs, $0.baseAddress! + off * 2, UInt32(need)) }
                off += need
                var l = [Float](repeating: 0, count: 441), r = l
                amx_resampler_pull(rs, &l, &r, 441, ratio)
                out += l
            }
            let seg = out[1000..<(1000 + 44100)]
            var crossings = 0
            var prev = seg.first!
            for v in seg.dropFirst() { if (prev < 0) != (v < 0) { crossings += 1 }; prev = v }
            XCTAssertEqual(crossings, 2000, accuracy: 2)
            XCTAssertEqual(Double(peak(seg)), 0.5, accuracy: 0.002)
        }
    }

    /// Source running 200 ppm fast relative to the output: the engine must lock on
    /// without underruns and keep the buffer near its target.
    func testDriftLock() {
        final class Src {
            var buf = [Float](), r = 0, phase = 0.0
            func produce(_ frames: Int) {
                for _ in 0..<frames {
                    let v = Float(0.3 * sin(phase)); phase += 2 * .pi * 440 / 48000
                    buf.append(v); buf.append(v)
                }
            }
            var available: Int { (buf.count - r) / 2 }
        }
        let src = Src()
        let ctx = Unmanaged.passUnretained(src).toOpaque()
        let eng = DSPEngine(outputRate: 48000)!
        amx_set_source(eng.pointer, { c, out, frames in
            let s = Unmanaged<Src>.fromOpaque(c!).takeUnretainedValue()
            let n = min(Int(frames), s.available)
            for i in 0..<(n * 2) { out![i] = s.buf[s.r + i] }
            for i in (n * 2)..<(Int(frames) * 2) { out![i] = 0 }
            s.r += n * 2
            return UInt32(n)
        }, { c in
            UInt32(Unmanaged<Src>.fromOpaque(c!).takeUnretainedValue().available)
        }, { c, frames in
            let s = Unmanaged<Src>.fromOpaque(c!).takeUnretainedValue()
            s.r = min(s.buf.count, s.r + Int(frames) * 2)
        }, ctx)
        eng.apply(bands: [], preampDB: 0, limiter: false)

        var produced = 0.0
        var l = [Float](repeating: 0, count: 256), r = l
        let blocks = 48000 * 120 / 256  // two minutes
        var underrunsAfterLock: UInt32 = 0
        for b in 0..<blocks {
            produced += 256 * 1.0002
            let due = Int(produced) - (src.buf.count / 2)
            if due > 0 { src.produce(due) }
            amx_render(eng.pointer, &l, &r, 256)
            if b == 48000 * 20 / 256 { underrunsAfterLock = eng.readMeters(reset: false).underruns }
        }
        let m = eng.readMeters(reset: false)
        XCTAssertTrue(m.receiving)
        XCTAssertEqual(m.underruns, underrunsAfterLock, "no underruns once locked")
        XCTAssertEqual(m.driftPPM, 200, accuracy: 60)
        XCTAssertEqual(m.bufferedMs, m.targetMs, accuracy: 15)
    }
}

final class AutoPreampTests: XCTestCase {
    func testStartsSafeAndLearns() {
        var a = AdaptivePreamp(curvePeakDB: 8)
        XCTAssertEqual(a.appliedDB, -8)
        // Loud music whose EQ'd peaks only reach +2 dBFS.
        for _ in 0..<(10 * 600) { a.update(eqPeakDB: 2, inputPeakDB: -1, dt: 0.1) }  // 10 min
        XCTAssertEqual(a.learnedPeakDB, 2, accuracy: 0.01)
        XCTAssertEqual(a.appliedDB, -2.5, accuracy: 0.01)
    }

    func testDropsInstantlyRisesSlowly() {
        var a = AdaptivePreamp(curvePeakDB: 8)
        for _ in 0..<(10 * 600) { a.update(eqPeakDB: 1, inputPeakDB: -1, dt: 0.1) }
        XCTAssertEqual(a.appliedDB, -1.5, accuracy: 0.01)
        a.update(eqPeakDB: 5, inputPeakDB: -0.5, dt: 0.1)
        XCTAssertEqual(a.appliedDB, -5.5, accuracy: 0.01)
        // Quiet passage: no decay, so no rise.
        for _ in 0..<(10 * 300) { a.update(eqPeakDB: -15, inputPeakDB: -20, dt: 0.1) }
        XCTAssertEqual(a.appliedDB, -5.5, accuracy: 0.01)
    }

    func testRisesInGap() {
        var a = AdaptivePreamp(curvePeakDB: 6)
        a.curveChanged(to: 2)  // EQ made flatter
        XCTAssertEqual(a.appliedDB, -2, accuracy: 0.01)
        a.curveChanged(to: 6)
        XCTAssertEqual(a.appliedDB, -6, accuracy: 0.01)
    }

    func testNeverAboveZeroOrBelowSafe() {
        var a = AdaptivePreamp(curvePeakDB: -2)  // pure cuts
        XCTAssertEqual(a.appliedDB, 0)
        a.update(eqPeakDB: 3, inputPeakDB: 3, dt: 0.1)  // hot source
        XCTAssertLessThanOrEqual(a.appliedDB, 0)
        XCTAssertGreaterThanOrEqual(a.appliedDB, a.safeDB)
    }

    func testLoudDrivesIntoLimiterAndRaisesQuietMusic() {
        let t = AdaptivePreamp.Tuning.loud
        var a = AdaptivePreamp(curvePeakDB: 0, tuning: t)  // flat EQ
        XCTAssertEqual(a.appliedDB, 3, accuracy: 0.01)    // peaks 3 dB into the limiter
        // A quiet master (peaks at −10 dBFS) for 5 minutes: raised up to the +12 dB cap.
        for _ in 0..<(10 * 300) { a.update(eqPeakDB: -10, inputPeakDB: -10, dt: 0.1, tuning: t) }
        XCTAssertEqual(a.appliedDB, 12, accuracy: 0.01)
        // A loud peak brings it down at once.
        a.update(eqPeakDB: 0, inputPeakDB: 0, dt: 0.1, tuning: t)
        XCTAssertEqual(a.appliedDB, 3, accuracy: 0.01)
    }

    func testLoudNeverBelowSafeAndLouderThanAdaptive() {
        let a = AdaptivePreamp(curvePeakDB: 8, tuning: .loud)
        XCTAssertEqual(a.appliedDB, -5, accuracy: 0.01)  // 3 − 8, above Safe's −8
        XCTAssertGreaterThan(a.targetDB(.loud), a.targetDB(.adaptive))
    }

    func testLoudKeepsLimiterOnAndManualRange() {
        var p = PreampSettings()
        XCTAssertEqual(p.strategy, .loud)
        p.limiter = false
        XCTAssertTrue(p.limiterOn)
        p.mode = .manual
        XCTAssertFalse(p.limiterOn)
        XCTAssertEqual(PreampSettings.manualRange, -24...24)
    }
}

final class DistortionGuardTests: XCTestCase {
    /// Feeds the same window `times` times.
    func feed(_ g: inout DistortionGuard, eq: Double, bass: Double, gain: Double,
              limiter: Bool = true, times: Int = 1) {
        for _ in 0..<times { g.update(eqPeakDB: eq, bassPeakDB: bass, gainDB: gain, limiter: limiter, dt: 0.1) }
    }

    func testIgnoresASingleSpike() {
        var g = DistortionGuard()
        feed(&g, eq: 0, bass: 0, gain: 24)              // one 0.1 s window far over
        feed(&g, eq: -40, bass: -40, gain: 24, times: 50)
        XCTAssertEqual(g.reductionDB, 0)
    }

    func testBassCountsMoreThanTreble() {
        // +14 dB gain, peaks at −3 dBFS after the EQ: 11.3 dB into the limiter.
        var treble = DistortionGuard()
        feed(&treble, eq: -3, bass: -20, gain: 14, times: 20)
        XCTAssertEqual(treble.reductionDB, 0)              // short peaks: left alone
        var bass = DistortionGuard()
        feed(&bass, eq: -3, bass: -3, gain: 14, times: 2)
        // Bass: down to what it allows.
        XCTAssertEqual(bass.reductionDB, 11.3 - DistortionGuard.allowedBassDB, accuracy: 0.01)
    }

    func testDropsHoldsThenGivesBack() {
        var g = DistortionGuard()
        // +24 dB manual gain on bassy music (bass at −8, everything at −6 dBFS after the EQ).
        let need = 16.3 - DistortionGuard.allowedBassDB
        feed(&g, eq: -6, bass: -8, gain: 24, times: 2)
        XCTAssertEqual(g.reductionDB, need, accuracy: 0.01)
        // Quiet passage: held for 3 s, then given back at 0.5 dB/s.
        feed(&g, eq: -40, bass: -40, gain: 24, times: 29)
        XCTAssertEqual(g.reductionDB, need, accuracy: 0.01)
        feed(&g, eq: -40, bass: -40, gain: 24, times: 10 * 40)
        XCTAssertEqual(g.reductionDB, 0, accuracy: 0.01)
    }

    func testWithoutLimiterSmallAllowances() {
        var g = DistortionGuard()
        feed(&g, eq: -1, bass: -1, gain: 2, limiter: false, times: 2)  // 1.3 dB of bass clipping
        XCTAssertEqual(g.reductionDB, 1.3 - 0.5, accuracy: 0.01)
    }

    func testBassLimiterGivesTheBassMoreRoom() {
        // +14 dB gain, bass at −3 dBFS after the EQ: 11.3 dB over.
        var plain = DistortionGuard(), withBass = DistortionGuard()
        for _ in 0..<2 {
            plain.update(eqPeakDB: -3, bassPeakDB: -3, gainDB: 14, limiter: true, dt: 0.1)
            withBass.update(eqPeakDB: -3, bassPeakDB: -3, gainDB: 14, limiter: true, bassLimiter: true, dt: 0.1)
        }
        XCTAssertGreaterThan(plain.reductionDB, 0)
        XCTAssertEqual(withBass.reductionDB, 0)  // the bass limiter handles it
        // Without the limiter the bass limiter still runs, so the bass keeps its room; only the
        // clipping allowance for everything together is left.
        var noLimiter = DistortionGuard(), neither = DistortionGuard()
        for _ in 0..<2 {
            noLimiter.update(eqPeakDB: -3, bassPeakDB: -3, gainDB: 14, limiter: false, bassLimiter: true, dt: 0.1)
            neither.update(eqPeakDB: -3, bassPeakDB: -3, gainDB: 14, limiter: false, dt: 0.1)
        }
        XCTAssertEqual(noLimiter.reductionDB, -3 + 14.3 - DistortionGuard.allowedPeakClipDB, accuracy: 1e-9)
        XCTAssertEqual(neither.reductionDB, -3 + 14.3 - DistortionGuard.allowedBassClipDB, accuracy: 1e-9)
    }

    func testLeavesLoudAlone() {
        var g = DistortionGuard()
        // Loud puts the learned peak at +3 dBFS, even when it is all bass.
        feed(&g, eq: -2, bass: -2, gain: 5, times: 100)
        XCTAssertEqual(g.reductionDB, 0)
    }
}
