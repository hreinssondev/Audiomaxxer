// Mac test of CarPlayAudio (Scripts/test-carplay.sh).
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    print(ok ? "  ok   \(what)" : "  FAIL \(what) (line \(line))")
    if !ok { failures += 1 }
}

typealias Route = CarPlayAudio.Route
let speaker = Route()
let usb96 = Route(sampleRate: 96000)
let a2dp44 = Route(sampleRate: 44100)
let hfp = Route(sampleRate: 16000, outputChannels: 1)   // a Bluetooth headset on its call profile
let carGood = Route(carPlay: true)
let carCall = Route(carPlay: true, carMicInput: true, sampleRate: 24000, outputChannels: 1)
let carMono48 = Route(carPlay: true, outputChannels: 1)
let carNarrowIPhoneMic = Route(carPlay: true, sampleRate: 16000)

/// Runs `route` for `seconds` at the app's 10 checks a second, restarting the session whenever
/// the mode it needs changes (as AudioIO does). Returns the log lines and the restarts.
@discardableResult
func run(_ c: inout CarPlayAudio, _ session: inout CarPlayAudio.Mode, _ route: Route,
         from t0: Double, seconds: Double, loopback: Bool = false) -> (logs: [String], restarts: Int) {
    var logs: [String] = []
    var restarts = 0
    var t = t0
    while t < t0 + seconds {
        if let l = c.update(route: route, sessionMode: session, loopback: loopback, now: t) { logs.append(l) }
        let want = c.mode(for: route)
        if !loopback, want != session {
            session = want
            c.sessionStarted()
            restarts += 1
        }
        t += 0.1
    }
    return (logs, restarts)
}

do {
    print("1. every output but CarPlay: always the session as before, never a restart or a log line")
    for (name, r) in [("speaker", speaker), ("USB 96 kHz", usb96), ("A2DP 44.1 kHz", a2dp44),
                      ("Bluetooth call profile, 16 kHz mono", hfp)] {
        var c = CarPlayAudio()
        var s = CarPlayAudio.Mode.normal
        check(c.mode(for: r) == .normal, "\(name): mode normal")
        let a = run(&c, &s, r, from: 0, seconds: 60)
        let b = run(&c, &s, r, from: 60, seconds: 10, loopback: true)
        check(s == .normal && a.restarts == 0 && b.restarts == 0 && a.logs.isEmpty && b.logs.isEmpty,
              "\(name): 70 s (10 of them looped into Audiomaxxer): no restart, nothing logged")
    }
}

do {
    print("2. CarPlay with the iPhone mic at full quality: stays on the iPhone mic")
    var c = CarPlayAudio()
    var s = CarPlayAudio.Mode.normal
    let r = run(&c, &s, carGood, from: 0, seconds: 30)
    check(s == .pinnedMic && r.restarts == 1, "one restart, into pinnedMic")
    check(r.logs.isEmpty, "no fallback")
}

do {
    print("3. call quality right after the start, gone within 2 s: no fallback")
    var c = CarPlayAudio()
    var s = CarPlayAudio.Mode.normal
    run(&c, &s, carCall, from: 0, seconds: 1.5)
    let r = run(&c, &s, carGood, from: 1.5, seconds: 30)
    check(s == .pinnedMic && r.logs.isEmpty, "still pinnedMic")
}

do {
    print("4. call quality that stays: playback mode after 2 s")
    for (name, route) in [("car mic, 24 kHz mono", carCall), ("mono at 48 kHz", carMono48),
                          ("iPhone mic but 16 kHz", carNarrowIPhoneMic)] {
        var c = CarPlayAudio()
        var s = CarPlayAudio.Mode.normal
        let a = run(&c, &s, route, from: 0, seconds: 1.9)
        check(s == .pinnedMic && a.logs.isEmpty, "\(name): not before 2 s")
        let b = run(&c, &s, route, from: 1.9, seconds: 30)
        check(s == .playback && b.restarts == 1 && b.logs.count == 1, "\(name): playback, once")
    }
}

do {
    print("5. playback mode loops into Audiomaxxer: back to the iPhone mic for good on this connection")
    var c = CarPlayAudio()
    var s = CarPlayAudio.Mode.normal
    run(&c, &s, carCall, from: 0, seconds: 5)
    check(s == .playback, "in playback mode")
    // Looped: the route shows the Audiomaxxer device, not CarPlay (carPlay false).
    let a = run(&c, &s, speaker, from: 5, seconds: 3, loopback: true)
    check(a.logs.count == 1 && a.restarts == 0, "logged once; leaveLoop restarts, not this")
    check(c.mode(for: carCall) == .pinnedMic, "CarPlay needs pinnedMic now")
    let b = run(&c, &s, carCall, from: 8, seconds: 60)
    check(s == .pinnedMic && b.restarts == 1 && b.logs.isEmpty, "call quality again: no second try, no cycling")
}

do {
    print("6. playback mode can't be set up: back to the iPhone mic")
    var c = CarPlayAudio()
    var s = CarPlayAudio.Mode.normal
    run(&c, &s, carCall, from: 0, seconds: 5)
    c.ruleOutPlayback()
    check(c.mode(for: carCall) == .pinnedMic, "pinnedMic")
    let r = run(&c, &s, carCall, from: 5, seconds: 30)
    check(s == .pinnedMic && r.restarts == 1, "stays there")
}

do {
    print("7. CarPlay disconnects and reconnects: back to normal, then a fresh start")
    var c = CarPlayAudio()
    var s = CarPlayAudio.Mode.normal
    run(&c, &s, carCall, from: 0, seconds: 5)
    check(s == .playback, "in playback mode")
    let off = run(&c, &s, speaker, from: 5, seconds: 5)
    check(s == .normal && off.restarts == 1, "speaker: normal again")
    let on = run(&c, &s, carGood, from: 10, seconds: 10)
    check(s == .pinnedMic && on.logs.isEmpty, "reconnected at full quality: pinnedMic, no leftover fallback")
}

do {
    print("8. a normal-mode loop on CarPlay (picker drag) neither restarts nor decides anything")
    var c = CarPlayAudio()
    var s = CarPlayAudio.Mode.normal
    run(&c, &s, carGood, from: 0, seconds: 3)
    let r = run(&c, &s, speaker, from: 3, seconds: 5, loopback: true)
    check(r.logs.isEmpty && r.restarts == 0 && s == .pinnedMic, "untouched")
    check(c.mode(for: carGood) == .pinnedMic && !c.fallback, "still pinnedMic, no fallback")
}

print(failures == 0 ? "\nALL PASSED" : "\nFAILED: \(failures)")
exit(failures == 0 ? 0 : 1)
