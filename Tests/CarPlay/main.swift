// Mac test of CarPlayAudio (Scripts/test-carplay.sh).
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    print(ok ? "  ok   \(what)" : "  FAIL \(what) (line \(line))")
    if !ok { failures += 1 }
}

typealias Route = CarPlayAudio.Route
typealias Mode = CarPlayAudio.Mode
let speaker = Route()
let speakerInCar = Route(carAvailable: true)            // the sound left CarPlay, the car is there
let usb96 = Route(otherDevice: true, sampleRate: 96000)
let a2dp44 = Route(otherDevice: true, sampleRate: 44100)
let hfp = Route(otherDevice: true, sampleRate: 16000, outputChannels: 1)
let headphonesInCar = Route(carAvailable: true, otherDevice: true)
let carGood = Route(carPlay: true)
let carCall = Route(carPlay: true, carMicInput: true, sampleRate: 24000, outputChannels: 1)
let carMono48 = Route(carPlay: true, outputChannels: 1)

enum Phone: Equatable { case at(Route), loop }

/// The app's session on a simulated iPhone, by AudioIO's rules: 10 checks a second, no change of
/// mode within 1 s of a start, and leaveLoop's restart after 1 s on Audiomaxxer itself.
struct App {
    var car = CarPlayAudio()
    var session = Mode.normal
    var t = 1000.0
    var startedAt = 0.0
    var loopSince: Double?
    var restarts: [(at: Double, mode: Mode)] = []
    var logs: [String] = []
    var speakerHeld = false

    mutating func start() {
        session = car.mode
        car.sessionStarted()
        startedAt = t
        restarts.append((t, session))
    }

    /// `phone`: where the sound is, for the session's mode and the time since its start.
    mutating func run(_ seconds: Double, _ phone: (Mode, Double) -> Phone) {
        let end = t + seconds
        while t < end {
            let p = phone(session, t - startedAt)
            var route = speaker
            if case .at(let r) = p { route = r }
            if let l = car.update(route: route, sessionMode: session, loopback: p == .loop,
                                  speakerHeld: speakerHeld, now: t) { logs.append(l) }
            if p == .loop {
                let since = loopSince ?? t
                loopSince = since
                if t - since >= 1 { loopSince = nil; start() }
            } else {
                loopSince = nil
                if car.mode != session, t - startedAt > 1 { start() }
            }
            t += 0.1
        }
    }
    mutating func run(_ seconds: Double, _ p: Phone) { run(seconds) { _, _ in p } }
    func restarts(after x: Double) -> Int { restarts.filter { $0.at >= x }.count }
}

do {
    print("1. every output but CarPlay: always the session as before, never a restart or a log line")
    for (name, r) in [("speaker", speaker), ("USB 96 kHz", usb96), ("A2DP 44.1 kHz", a2dp44),
                      ("Bluetooth call profile, 16 kHz mono", hfp)] {
        var a = App()
        a.run(70, .at(r))
        check(a.session == .normal && a.restarts.isEmpty && a.logs.isEmpty, "\(name): 70 s, nothing done")
        var c = CarPlayAudio()
        let l = c.update(route: r, sessionMode: .normal, loopback: true, now: 5)
        check(l == nil && c.mode == .normal, "\(name): looped into Audiomaxxer, nothing done")
        check(c.startFailed(in: .normal, refused: true, interrupted: false) == nil, "\(name): a failed start changes nothing")
    }
}

do {
    print("2. video mode works: one restart, then kept")
    var a = App()
    a.run(600) { m, _ in .at(m == .normal ? carCall : carGood) }
    check(a.restarts.map(\.mode) == [.videoMode] && a.car.settled, "one restart, into video mode")
    let n = a.restarts.count
    a.run(60, .at(carCall))
    check(a.restarts.count == n, "60 s of call quality later on (Siri, a call): kept")
}

do {
    print("3. call quality right after a start, gone within 2 s: not held against the mode")
    var a = App()
    a.run(60) { m, since in .at(m == .normal || since < 1.5 ? carCall : carGood) }
    check(a.restarts.map(\.mode) == [.videoMode] && a.car.settled, "still video mode")
}

do {
    print("4. video mode at call quality: the iPhone mic")
    for (name, r) in [("car mic, 24 kHz mono", carCall), ("mono at 48 kHz", carMono48)] {
        var a = App()
        a.run(60) { m, _ in .at(m == .pinnedMic ? carGood : r) }
        check(a.restarts.map(\.mode) == [.videoMode, .pinnedMic] && a.car.settled, name)
    }
}

do {
    print("5. the cycling up to 0.5.0: the iPhone mic moves the sound to the iPhone's speaker")
    for (name, off) in [("car still listed", speakerInCar), ("car not listed", speaker)] {
        var a = App()
        a.run(600) { m, _ in
            switch m {
            case .normal: return .at(carCall)
            case .videoMode, .pinnedMic: return .at(off)
            case .playback: return .at(carGood)
            }
        }
        check(a.session == .playback && a.car.settled, "\(name): ends in playback mode")
        check(a.restarts.count <= 5 && a.restarts(after: 1030) == 0,
              "\(name): \(a.restarts.count) restarts, none after 30 s (was 58 a minute)")
    }
}

do {
    print("6. nothing works, playback mode loops into Audiomaxxer: steady at call quality")
    var a = App()
    a.run(600) { m, since in
        if m == .playback { return .loop }
        return .at(since < 0.3 ? speaker : carCall)
    }
    check(a.session == .normal && a.car.connected, "the car's mic, on CarPlay")
    check(a.restarts(after: 1030) == 0, "\(a.restarts.count) restarts, none after 30 s")
}

do {
    print("7. the car goes and comes back")
    let works: (Mode, Double) -> Phone = { m, _ in .at(m == .normal ? carCall : carGood) }
    var a = App()
    a.run(20, works)
    a.run(4, .at(speaker))
    check(a.session == .normal && !a.car.connected, "normal again within 4 s of leaving")
    a.run(20, works)
    check(a.session == .videoMode && a.car.failed.isEmpty, "a short drop: the same mode again")
    a.run(60, .at(speaker))
    check(a.session == .normal, "gone")
    var b = App()
    b.run(60) { _, _ in .at(carCall) }
    check(b.session == .normal && b.car.failed.count == 3, "a car where nothing works")
    b.run(60, .at(speaker))
    b.run(20, works)
    check(b.session == .videoMode && b.car.settled, "the next drive starts afresh")
}

do {
    print("8. a mode that works for 8 s and then loses CarPlay, every time")
    var a = App()
    a.run(1200) { m, since in
        switch m {
        case .normal: return .at(carCall)
        case .videoMode: return .at(since < 8 ? carGood : speaker)
        default: return .at(carGood)
        }
    }
    check(a.session == .pinnedMic && a.restarts(after: 1060) == 0, "given up after the second time: \(a.restarts.count) restarts")
}

do {
    print("9. what the user chose is left alone")
    var a = App()
    a.speakerHeld = true
    a.run(5, .at(carCall))
    a.run(60, .at(speakerInCar))
    check(a.car.failed.isEmpty && a.restarts.count == 1, "the iPhone's speaker, from Change Output")
    var b = App()
    b.run(3, .at(carGood))
    b.run(60, .at(headphonesInCar))
    check(b.car.failed.isEmpty && b.restarts.count == 1, "headphones in the car")
}

do {
    print("10. starts that fail")
    func inCar() -> CarPlayAudio {
        var c = CarPlayAudio()
        _ = c.update(route: carCall, sessionMode: .normal, loopback: false, now: 1)
        return c
    }
    var c = inCar()
    check(c.mode == .videoMode && c.startFailed(in: .videoMode, refused: true, interrupted: false) != nil
          && c.mode == .pinnedMic, "refused by iOS: the next mode at once")
    c = inCar()
    for _ in 0..<20 { _ = c.startFailed(in: .videoMode, refused: false, interrupted: true) }
    check(c.mode == .videoMode, "during a call: doesn't count")
    _ = c.startFailed(in: .videoMode, refused: false, interrupted: false)
    _ = c.startFailed(in: .videoMode, refused: false, interrupted: false)
    check(c.mode == .videoMode, "twice: not yet")
    _ = c.startFailed(in: .videoMode, refused: false, interrupted: false)
    check(c.mode == .pinnedMic, "three times: the next mode")
    c = inCar()
    c.sessionStarted()
    for _ in 0..<20 { _ = c.startFailed(in: .videoMode, refused: false, interrupted: false) }
    check(c.mode == .videoMode, "it has started before (right after a call): doesn't count")
}

do {
    print("11. 20,000 random cars: always steady within 2 minutes")
    var g = SystemRandomNumberGenerator()
    let places: [Phone] = [.at(carGood), .at(carCall), .at(carMono48), .at(speaker), .at(speakerInCar),
                           .at(headphonesInCar), .at(a2dp44), .loop]
    var worst = 0, unsteady = 0, missed = 0
    var why: [String: Int] = [:]
    for _ in 0..<20_000 {
        // Where each mode puts the sound, after up to 3 s somewhere else.
        func pick() -> (Phone, Phone, Double) {
            (places.randomElement(using: &g)!, places.randomElement(using: &g)!, Double.random(in: 0...3, using: &g))
        }
        let modes = [pick(), pick(), pick()]
        var a = App()
        a.run(240) { m, since in
            guard let i = CarPlayAudio.order.firstIndex(of: m) else { return .at(carCall) }
            return since < modes[i].2 ? modes[i].1 : modes[i].0
        }
        // Being looped is leaveLoop's to restart, so only changes of mode count.
        var changes: [Double] = []
        for (x, y) in zip(a.restarts, a.restarts.dropFirst()) where x.mode != y.mode { changes.append(y.at) }
        worst = max(worst, changes.count)
        if changes.contains(where: { $0 > 1120 }) { unsteady += 1 }
        // A mode that is good soon after the start (looped for less than loopFor) must be kept.
        let soon = modes[0].1 == .loop ? CarPlayAudio.loopFor - 0.1 : 1.5
        if modes[0].0 == .at(carGood), modes[0].2 < soon, a.session != .videoMode {
            missed += 1
            why["\(modes[0].1) first", default: 0] += 1
        }
    }
    check(unsteady == 0, "none still changing (most changes in 4 minutes: \(worst))")
    check(missed == 0, "none gave up a video mode that works\(missed == 0 ? "" : ": \(missed), \(why)")")
}

do {
    print("12. no sound for Audiomaxxer on CarPlay")
    /// `seconds` of checks, 10 a second as in the app; the lines it logged.
    func run(_ b: inout CarBypass, _ t: inout Double, _ seconds: Double, chosen: Bool = true, receiving: Bool = false,
             onCar: Bool = true) -> [String] {
        var lines: [String] = []
        for _ in 0..<Int((seconds * 10).rounded()) {
            t += 0.1
            if let l = b.update(chosen: chosen, receiving: receiving, onCar: onCar, now: t) { lines.append(l) }
        }
        return lines
    }
    var b = CarBypass(), t = 1000.0
    check(run(&b, &t, 3.5).isEmpty && !b.on, "3.5 s without sound: nothing yet")
    check(run(&b, &t, 60).count == 1 && b.on, "after 4 s: shown, logged once")
    check(run(&b, &t, 2, onCar: false).isEmpty && b.on, "off the car for 2 s (the route changing): still shown")
    check(run(&b, &t, 1, receiving: true).count == 1 && !b.on, "sound comes after all: gone at once")

    b = CarBypass()
    _ = run(&b, &t, 10)
    check(run(&b, &t, 0.1, chosen: false).count == 1 && !b.on, "Play without Audiomaxxer: gone at once")
    b = CarBypass()
    _ = run(&b, &t, 10)
    check(run(&b, &t, 4, onCar: false).count == 1 && !b.on, "the car gone: gone after 3 s")

    b = CarBypass()
    check(run(&b, &t, 600, chosen: false).isEmpty && !b.on, "on CarPlay without Audiomaxxer: never")
    check(run(&b, &t, 600, onCar: false).isEmpty && !b.on, "paused on headphones or the speaker: never")
    check(run(&b, &t, 600, receiving: true, onCar: false).isEmpty && !b.on, "playing through the EQ: never")
}

print(failures == 0 ? "\nALL PASSED" : "\nFAILED: \(failures)")
exit(failures == 0 ? 0 : 1)
