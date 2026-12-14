// Mac test of ConnectionTracker: scripted sequences of link events (Scripts/test-connection.sh).
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    print(ok ? "  ok   \(what)" : "  FAIL \(what) (line \(line))")
    if !ok { failures += 1 }
}

func ev(_ kind: MDPLinkEventKind, _ t: Double, _ state: MDPLinkState? = nil, pid: UInt32 = 100,
        flags: UInt32 = 0, grace: UInt32 = 0, error: Int32 = 0) -> MDPLinkEvent {
    var e = MDPLinkEvent()
    e.uptime = t
    e.kind = kind.rawValue
    e.state = state?.rawValue ?? 0
    e.flags = flags
    e.pid = pid
    e.graceMs = grace
    e.error = error
    e.ioFrames = UInt64(t * 48000)
    return e
}

typealias Ctx = ConnectionTracker.Context
let bg = Ctx(inBackground: true)
let fg = Ctx()

func logs(_ e: [ConnectionTracker.Effect]) -> [String] {
    e.compactMap { if case .log(let s) = $0 { return s } else { return nil } }
}

do {
    print("1. chosen in Control Center, works, user switches away 10 min later")
    var t = ConnectionTracker()
    _ = t.handle(ev(.connected, 0), bg)
    _ = t.handle(ev(.status, 0.01, .activated), bg)
    _ = t.update(now: 0.1, hasPeer: true)
    check(t.connection == .connecting, "connecting right after it was chosen")
    _ = t.handle(ev(.status, 0.3, .delivering), bg)
    _ = t.update(now: 0.35, hasPeer: true)
    check(t.connection == .chosen, "chosen once the audio starts")
    check(t.handle(ev(.status, 0.8, .delivering), bg).isEmpty && t.handle(ev(.status, 1.3, .delivering), bg).isEmpty,
          "heartbeats change nothing")
    let e = t.handle(ev(.status, 600, .deactivated, grace: 2000), bg)
    _ = t.handle(ev(.disconnected, 600.01), bg)
    _ = t.update(now: 600.05, hasPeer: false)
    check(t.connection == .notChosen && t.failure == nil, "not chosen, no failure")
    check(logs(e).contains { $0.contains("another output was chosen") }, "logged as the user's switch")
    check(t.coolingDown(at: 601) && t.coolingDown(at: 602.3) && !t.coolingDown(at: 602.5),
          "cooling down until the process has ended (2 s + 0.4 s)")
}

do {
    print("2. chosen in the app's picker, iOS drops it 1.8 s later (Unable to Connect)")
    var t = ConnectionTracker()
    _ = t.handle(ev(.connected, 0), Ctx(pickerPresented: true))
    _ = t.handle(ev(.status, 0.01, .activated), Ctx(pickerPresented: true))
    _ = t.handle(ev(.status, 0.2, .delivering), Ctx(pickerPresented: true))
    let closed = Ctx(pickerPresented: false, pickerClosedAt: 0.5)
    let e = t.handle(ev(.status, 1.8, .deactivated, grace: 2000), closed)
    _ = t.handle(ev(.disconnected, 1.81), closed)
    _ = t.update(now: 1.9, hasPeer: false)
    check(t.failure == ConnectionTracker.Failure(at: 1.8, retrying: true, repeated: false), "failure, retrying")
    check(e.contains(.retry), "asks to open the picker again")
    check(t.coolingDown(at: 4.1) && !t.coolingDown(at: 4.3), "ready at 4.2 s")
    t.stopRetrying()
    check(t.failure?.retrying == false, "stopRetrying")
    print("   the retry fails too")
    _ = t.handle(ev(.connected, 10, pid: 101), Ctx(pickerPresented: true))
    _ = t.handle(ev(.status, 10.01, .activated, pid: 101), Ctx(pickerPresented: true))
    _ = t.update(now: 10.1, hasPeer: true)
    check(t.failure == nil, "a new choice clears the failure")
    let e2 = t.handle(ev(.status, 11.6, .deactivated, pid: 101, grace: 2000), Ctx(pickerClosedAt: 10.5))
    check(t.failure?.repeated == true && t.failure?.retrying == false && !e2.contains(.retry),
          "second failure in a minute: repeated, no automatic retry")
}

do {
    print("3. chosen in Control Center with the app in the background, dropped")
    var t = ConnectionTracker()
    _ = t.handle(ev(.status, 0, .activated), bg)
    let e = t.handle(ev(.status, 1.7, .deactivated, grace: 2000), bg)
    check(t.failure?.retrying == false && !e.contains(.retry), "failure, no automatic retry")
    var t2 = ConnectionTracker()
    _ = t2.handle(ev(.status, 0, .activated), fg)
    let e2 = t2.handle(ev(.status, 1.7, .deactivated, grace: 2000), fg)
    check(!e2.contains(.retry), "app in front but not chosen in its picker: no automatic retry either")
}

do {
    print("4. chosen again while the last process was ending (stale)")
    var t = ConnectionTracker()
    _ = t.handle(ev(.status, 0, .activated, flags: MDP_LINK_FLAG_STALE), Ctx(pickerPresented: true))
    let e = t.handle(ev(.status, 7, .deactivated, grace: 2000), Ctx(pickerClosedAt: 1))
    check(t.failure != nil, "failure even when it ends after the 5 s window")
    check(logs(e).contains { $0.contains("still ending") }, "logged as stale")
    check(e.contains(.retry), "chosen in the picker: it opens again once the old process has ended")
}

do {
    print("5. Play without Audiomaxxer")
    var t = ConnectionTracker()
    _ = t.handle(ev(.status, 0, .activated), fg)
    _ = t.handle(ev(.status, 0.1, .delivering), fg)
    t.released()
    _ = t.handle(ev(.status, 1.05, .releasing), fg)
    _ = t.handle(ev(.status, 1.4, .deactivated, grace: 2000), fg)
    _ = t.update(now: 1.5, hasPeer: false)
    check(t.failure == nil && t.connection == .notChosen, "within 5 s but released: not a failure")
    var t2 = ConnectionTracker()
    _ = t2.handle(ev(.status, 0, .activated), fg)
    t2.released()
    _ = t2.handle(ev(.disconnected, 1.0), fg)
    _ = t2.update(now: 1.1, hasPeer: false)
    check(t2.failure == nil && t2.connection == .notChosen, "released, link closed without 'deactivated': gone, no wait")
    check(t2.coolingDown(at: 3.3) && !t2.coolingDown(at: 3.5), "cooldown with the default grace")
}

do {
    print("6. the extension dies right after it was chosen")
    var t = ConnectionTracker()
    _ = t.handle(ev(.status, 0, .activated), fg)
    _ = t.handle(ev(.disconnected, 1.0), fg)
    _ = t.update(now: 1.1, hasPeer: false)
    check(t.failure != nil && t.connection == .notChosen, "failure")
    check(t.coolingDown(at: 3.3) && !t.coolingDown(at: 3.5), "cooldown until 3.4 s")
}

do {
    print("7. the link drops while Audiomaxxer is the output")
    var t = ConnectionTracker()
    _ = t.handle(ev(.status, 0, .activated), fg)
    _ = t.handle(ev(.status, 0.2, .delivering), fg)
    _ = t.handle(ev(.disconnected, 100), fg)
    _ = t.update(now: 100.1, hasPeer: false)
    check(t.connection == .reconnecting && t.failure == nil, "reconnecting")
    _ = t.handle(ev(.connected, 100.5), fg)
    _ = t.update(now: 100.5, hasPeer: true)
    check(t.connection == .reconnecting, "still reconnecting until its status comes")
    _ = t.handle(ev(.status, 100.51, .delivering), fg)
    _ = t.update(now: 100.6, hasPeer: true)
    check(t.connection == .chosen, "back (the repeated status counts after a reconnect)")
    _ = t.handle(ev(.disconnected, 200), fg)
    _ = t.update(now: 203, hasPeer: false)
    check(t.connection == .reconnecting, "dropped again: waiting")
    let e = t.update(now: 204.1, hasPeer: false)
    check(t.connection == .notChosen && t.failure == nil, "didn't come back in 4 s: not chosen, no failure")
    check(logs(e).contains { $0.contains("didn't come back") }, "logged")
}

do {
    print("8. the app starts while Audiomaxxer is already the output")
    var t = ConnectionTracker()
    _ = t.handle(ev(.connected, 50, pid: 7), fg)
    _ = t.handle(ev(.status, 50.01, .delivering, pid: 7), fg)
    _ = t.update(now: 50.1, hasPeer: true)
    check(t.connection == .chosen, "chosen, not connecting")
    _ = t.handle(ev(.status, 51, .deactivated, pid: 7, grace: 2000), fg)
    check(t.failure == nil, "its end isn't a failure (when it was chosen isn't known)")
}

do {
    print("9. a failure is shown for a minute")
    var t = ConnectionTracker()
    _ = t.handle(ev(.status, 0, .activated), fg)
    _ = t.handle(ev(.status, 2, .deactivated, grace: 2000), fg)
    _ = t.update(now: 61, hasPeer: false)
    check(t.failure != nil, "still there at 61 s")
    _ = t.update(now: 62.1, hasPeer: false)
    check(t.failure == nil, "gone after 60 s")
}

do {
    print("10. the receiver says 'no peer' before its 'disconnected' event is drained")
    var t = ConnectionTracker()
    _ = t.handle(ev(.status, 0, .activated), fg)
    _ = t.update(now: 1.0, hasPeer: false)
    check(t.connection == .connecting && t.failure == nil, "nothing decided yet")
    _ = t.handle(ev(.disconnected, 1.0), fg)
    _ = t.update(now: 1.1, hasPeer: false)
    check(t.failure != nil, "then the event: failure (not 'no longer the output')")
}

do {
    print("11. 'connecting' counts from the first 'activated', not from its heartbeats")
    var t = ConnectionTracker()
    _ = t.handle(ev(.status, 0, .activated), fg)
    _ = t.handle(ev(.status, 0.5, .activated), fg)
    _ = t.handle(ev(.status, 2.0, .activated), fg)
    _ = t.update(now: 2.6, hasPeer: true)
    check(t.connection == .chosen, "chosen at 2.6 s although nothing plays")
}

do {
    print("12. a status from another process starts a new choice")
    var t = ConnectionTracker()
    _ = t.handle(ev(.status, 0, .activated, pid: 1), fg)
    _ = t.handle(ev(.status, 0.2, .delivering, pid: 2), fg)
    _ = t.handle(ev(.status, 1.0, .deactivated, pid: 1, grace: 2000), fg)
    check(t.failure == nil, "the old process's end doesn't touch the new one")
    _ = t.update(now: 1.1, hasPeer: true)
    check(t.connection == .chosen, "the new one is the output")
    check(t.coolingDown(at: 3.0), "but the old process's grace still counts")
}

do {
    print("13. the extension couldn't publish its audio device")
    var t = ConnectionTracker()
    _ = t.handle(ev(.status, 0, .activated), fg)
    let e = t.handle(ev(.status, 0.05, .failed, grace: 2000), fg)
    check(t.failure != nil && logs(e).contains { $0.contains("couldn't be set up") }, "failure")
}

do {
    print("14. chosen just after the app's picker closed counts as the picker's choice")
    var t = ConnectionTracker()
    _ = t.handle(ev(.status, 10, .activated), Ctx(pickerClosedAt: 6))
    let e = t.handle(ev(.status, 11.5, .deactivated, grace: 2000), Ctx(pickerClosedAt: 6))
    check(e.contains(.retry), "closed 4 s before: retried")
    var t2 = ConnectionTracker()
    _ = t2.handle(ev(.status, 0, .activated), Ctx(pickerPresented: true))
    let e2 = t2.handle(ev(.status, 1.5, .deactivated, grace: 2000), Ctx(pickerPresented: true))
    check(!e2.contains(.retry) && t2.failure?.retrying == false, "picker still open when it failed: not reopened")
}

do {
    print("15. publish failed before 'chosen' was ever sent")
    var t = ConnectionTracker()
    _ = t.handle(ev(.connected, 5), Ctx(pickerPresented: true))
    let e = t.handle(ev(.status, 5.01, .failed, grace: 2000), Ctx(pickerPresented: true))
    _ = t.handle(ev(.disconnected, 5.02), Ctx(pickerPresented: true))
    check(t.failure != nil && logs(e).contains { $0.contains("couldn't be set up") }, "still a failure")
    check(t.coolingDown(at: 7.3) && !t.coolingDown(at: 7.5), "cooldown with its grace")
    var t2 = ConnectionTracker()
    _ = t2.handle(ev(.status, 5, .deactivated, grace: 2000), fg)
    check(t2.failure == nil && t2.coolingDown(at: 6), "a lone 'deactivated' only sets the cooldown")
}

print(failures == 0 ? "\nALL PASSED" : "\nFAILED: \(failures)")
exit(failures == 0 ? 0 : 1)
