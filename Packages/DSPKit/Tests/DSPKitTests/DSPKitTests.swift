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
        XCTAssertEqual(p.preamp.gainDB, -4)
        XCTAssertTrue(p.preamp.distortionGuard)  // saved before the guard existed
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
        eng.apply(bands: [EQBand(type: .peak, frequency: 1000, gain: 6, q: 1)], preampDB: -2)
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
            eng.apply(bands: [], preampDB: 0)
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

    func testNoLimiting() {
        // Over full scale it is passed on as is (the output clips it), without any added delay.
        let eng = DSPEngine(outputRate: 48000)!
        eng.apply(bands: [], preampDB: 6)
        var l = sine(200, amp: 0.8, n: 4800, sr: 48000), r = l
        let x = l
        amx_process(eng.pointer, &l, &r, UInt32(l.count))
        let g = Float(pow(10, 6.0 / 20))
        // After the 20 ms crossfade to the new settings.
        for i in stride(from: 1000, to: 4800, by: 97) { XCTAssertEqual(l[i], x[i] * g, accuracy: 1e-4) }
        XCTAssertGreaterThan(eng.readMeters().outputPeakDB, 3)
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
            eng.apply(bands: [], preampDB: 0, crossfeed: preset)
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
        eng.apply(bands: [], preampDB: 0)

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
        XCTAssertEqual(m.targetMs, 50, accuracy: 1, "a smooth link keeps the base latency")
    }

    /// Smooth 10 ms deliveries, but the link stalls for 150 ms now and then (a busy moment) and
    /// then catches up. The first stall may run the buffer dry; the later ones must not.
    func testLearnsFromAStall() {
        let eng = DSPEngine(outputRate: 48000)!
        let src = BurstSource()
        src.attach(to: eng)
        eng.apply(bands: [], preampDB: 0)
        var l = [Float](repeating: 0, count: 240), r = l
        var rendered = 0, due = 0, underrunsAfterFirst: UInt32 = 0
        while rendered < 48000 * 12 {
            let t = rendered % (48000 * 3)            // every 3 s, starting at 1 s: 150 ms stall
            let stalled = t >= 48000 && t < 48000 + 7200
            if !stalled, rendered - due >= 480 { src.produce(rendered - due); due = rendered }
            amx_render(eng.pointer, &l, &r, 240)
            rendered += 240
            if rendered == 48000 * 3 { underrunsAfterFirst = eng.readMeters(reset: false).underruns }
        }
        let m = eng.readMeters(reset: false)
        XCTAssertLessThanOrEqual(underrunsAfterFirst, 1)
        XCTAssertEqual(m.underruns, underrunsAfterFirst, "later stalls are absorbed")
    }

    /// Opening another app holds the link up for ~100 ms, once a minute here. Only the first one may
    /// be heard, also when the sample rate changes (a new engine) in between.
    func testRemembersStallsMinutesApart() {
        var eng = DSPEngine(outputRate: 48000)!
        let src = BurstSource()
        src.attach(to: eng)
        var l = [Float](repeating: 0, count: 480), r = l
        var due = 0
        func play(from: Int, to: Int) {
            var t = from
            while t < to {
                let s = t % (48000 * 60)
                if !(s >= 48000 * 5 && s < 48000 * 5 + 4800), t - due >= 480 { src.produce(t - due); due = t }
                amx_render(eng.pointer, &l, &r, 480)
                t += 480
            }
        }
        play(from: 0, to: 48000 * 200)
        var m = eng.readMeters(reset: false)
        XCTAssertEqual(m.gaps, 1, "only the first stall is heard")
        XCTAssertEqual(m.gapMs, 80, accuracy: 25)
        XCTAssertLessThanOrEqual(m.targetMs, 151)

        let next = DSPEngine(outputRate: 48000)!
        next.inheritBuffer(from: eng)
        eng = next
        src.attach(to: eng)
        play(from: 48000 * 200, to: 48000 * 330)
        m = eng.readMeters(reset: false)
        XCTAssertEqual(m.gaps, 0, "the new engine knows it already")
    }

    /// The link delivers in bursts larger than the base target (here 4096 frames, ~85 ms, as
    /// the system's IO may do right after Audiomaxxer is chosen) while the app renders 5 ms
    /// blocks. The engine must stop running dry after a few bursts, not keep cutting in and out.
    func testBurstySourceSettles() {
        let eng = DSPEngine(outputRate: 48000)!
        let src = BurstSource()
        src.attach(to: eng)
        eng.apply(bands: [], preampDB: 0)
        var l = [Float](repeating: 0, count: 240), r = l
        var rendered = 0, underrunsAt2s: UInt32 = 0
        while rendered < 48000 * 10 {
            if rendered / 4096 >= src.bursts { src.produce(4096); src.bursts += 1 }
            amx_render(eng.pointer, &l, &r, 240)
            rendered += 240
            if rendered / 240 == 48000 * 2 / 240 { underrunsAt2s = eng.readMeters(reset: false).underruns }
        }
        let m = eng.readMeters(reset: false)
        XCTAssertLessThanOrEqual(underrunsAt2s, 4, "settles within a few bursts")
        XCTAssertEqual(m.underruns, underrunsAt2s, "no underruns once settled")
        XCTAssertLessThan(m.targetMs, 260, "latency stays bounded")
    }

    /// Restarting after running dry fades in, and running dry fades out: no hard steps.
    func testNoStepsAtStartAndDropout() {
        let eng = DSPEngine(outputRate: 48000)!
        let src = BurstSource()
        src.level = 0.5   // DC: any step would show as a jump between samples
        src.attach(to: eng)
        eng.apply(bands: [], preampDB: 0)
        var l = [Float](repeating: 0, count: 240), r = l
        var out = [Float]()
        src.produce(48000)          // 1 s, then nothing: it starts, plays, runs dry
        for _ in 0..<(48000 * 3 / 2 / 240) {
            amx_render(eng.pointer, &l, &r, 240)
            out += l
        }
        XCTAssertGreaterThan(out.max() ?? 0, 0.49, "it played")
        var maxJump: Float = 0
        for i in 1..<out.count { maxJump = max(maxJump, abs(out[i] - out[i - 1])) }
        XCTAssertLessThan(maxJump, 0.05, "no step bigger than a 5 ms ramp's")
    }
}

/// A test source: frames appended by `produce`, read by the engine through the C callbacks.
final class BurstSource {
    var buf = [Float](), r = 0, bursts = 0
    var level: Float = 0.3
    private var phase = 0.0

    func produce(_ frames: Int) {
        for _ in 0..<frames {
            let v = level == 0.5 ? level : Float(Double(level) * sin(phase))
            phase += 2 * .pi * 440 / 48000
            buf.append(v); buf.append(v)
        }
    }

    var available: Int { (buf.count - r) / 2 }

    func attach(to eng: DSPEngine) {
        amx_set_source(eng.pointer, { c, out, frames in
            let s = Unmanaged<BurstSource>.fromOpaque(c!).takeUnretainedValue()
            let n = min(Int(frames), s.available)
            for i in 0..<(n * 2) { out![i] = s.buf[s.r + i] }
            for i in (n * 2)..<(Int(frames) * 2) { out![i] = 0 }
            s.r += n * 2
            return UInt32(n)
        }, { c in
            UInt32(Unmanaged<BurstSource>.fromOpaque(c!).takeUnretainedValue().available)
        }, { c, frames in
            let s = Unmanaged<BurstSource>.fromOpaque(c!).takeUnretainedValue()
            s.r = min(s.buf.count, s.r + Int(frames) * 2)
        }, Unmanaged.passUnretained(self).toOpaque())
    }
}

final class DistortionGuardTests: XCTestCase {
    /// Feeds the same window `times` times. `bass` is the bass peak without the guard's cut; the
    /// guard is fed what the meter would show with its current cut in place.
    func feed(_ g: inout DistortionGuard, bass: Double, gain: Double, times: Int = 1) {
        for _ in 0..<times {
            g.update(bassPeakDB: bass - g.appliedCutDB, gainDB: gain, dt: 0.1)
        }
    }

    func testIgnoresASingleSpike() {
        var g = DistortionGuard()
        feed(&g, bass: 0, gain: 24)              // one 0.1 s window far over
        feed(&g, bass: -40, gain: 24, times: 50)
        XCTAssertEqual(g.bassCutDB, 0)
        XCTAssertNil(g.shelf)
    }

    func testCutsTheBassByWhatGoesBeyondTheAllowance() throws {
        // +9 dB gain, bass at −1 dBFS after the EQ: 8 dB over full scale.
        var g = DistortionGuard()
        feed(&g, bass: -1, gain: 9, times: 20)
        let need = 8 - DistortionGuard.allowedDB
        XCTAssertEqual(g.bassCutDB, need, accuracy: 0.3, "steady: the cut it measures through is added back")
        let shelf = try XCTUnwrap(g.shelf)
        XCTAssertEqual(shelf.type, .lowShelf)
        XCTAssertEqual(shelf.frequency, DistortionGuard.shelfHz)
        XCTAssertEqual(shelf.gain, -g.appliedCutDB)
        // Slight distortion is allowed: 4 dB over is left alone.
        var slight = DistortionGuard()
        feed(&slight, bass: -2, gain: 6, times: 20)
        XCTAssertEqual(slight.bassCutDB, 0)
    }

    func testCutIsCapped() {
        var g = DistortionGuard()
        feed(&g, bass: -3, gain: 24, times: 20)  // 21 dB over
        XCTAssertEqual(g.bassCutDB, DistortionGuard.maxCutDB)
    }

    func testCutsHoldsThenGivesBack() {
        var g = DistortionGuard()
        let need = 6 - DistortionGuard.allowedDB  // +8 dB gain, bass at −2
        feed(&g, bass: -2, gain: 8, times: 2)
        XCTAssertEqual(g.bassCutDB, need, accuracy: 0.01)
        // Quiet passage: held for 3 s, then given back at 0.5 dB/s.
        feed(&g, bass: -40, gain: 8, times: 29)
        XCTAssertEqual(g.bassCutDB, need, accuracy: 0.01)
        feed(&g, bass: -40, gain: 8, times: 10 * 20)
        XCTAssertEqual(g.bassCutDB, 0, accuracy: 0.01)
    }
}
