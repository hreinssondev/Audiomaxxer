import Foundation

/// Follows each choice of Audiomaxxer as the output from the extension's reports over the link
/// (LocalLink.h): connecting, the output, gone; whether iOS dropped it right away (a failure);
/// when it can be chosen again. Plain logic, no UIKit or audio, so it is tested on the Mac
/// (Scripts/test-connection.sh, Tests/Connection/Tracker).
/// AudioIO feeds it the link's events and shows the result (its header: why all this).
struct ConnectionTracker {
    enum Connection: Equatable {
        /// Not the output.
        case notChosen
        /// Just chosen: the extension is setting up (iOS may still drop it).
        case connecting
        /// The output (iOS pauses the audio while nothing plays).
        case chosen
        /// The link broke while Audiomaxxer was the output; it normally comes back at once.
        case reconnecting
    }

    /// The last choice didn't hold: iOS dropped it right after it was chosen.
    struct Failure: Equatable {
        let at: TimeInterval
        /// The app opens its output picker again by itself once the old extension has ended.
        var retrying: Bool
        /// Not the first in the last minute: something keeps rejecting it (a video app).
        let repeated: Bool
    }

    /// The app's side when an event comes.
    struct Context {
        var pickerPresented = false
        var pickerClosedAt: TimeInterval = -.infinity
        var inBackground = false
    }

    enum Effect: Equatable {
        /// A line for the connection log.
        case log(String)
        /// Open the app's picker again as soon as it can (the automatic retry).
        case retry
    }

    /// iOS drops a choice it rejects within ~2 s (it looks for AirPlay for 1.5 s, then gives
    /// up); an end later than this is the user's own switch.
    static let failWindow: TimeInterval = 5
    /// "Connecting…" lasts until the audio starts, or this long (iOS doesn't start the audio
    /// while nothing plays).
    static let connectingShownFor: TimeInterval = 2.5
    /// How long the extension has to come back after the link closed without "deactivated".
    static let reconnectWait: TimeInterval = 4
    /// The extension process ends its grace after "deactivated"; wait this much longer.
    static let readyMargin: TimeInterval = 0.4
    /// The grace assumed when the link closed without saying.
    static let defaultGrace: TimeInterval = 2
    /// A choice this soon after the app's picker closed was made in it.
    static let pickerAttribution: TimeInterval = 5
    /// Failures are counted, and shown, for this long.
    static let failureMemory: TimeInterval = 60

    private(set) var connection: Connection = .notChosen
    private(set) var failure: Failure?
    /// Choosing Audiomaxxer before this reaches the ending extension process and fails.
    private(set) var readyAt: TimeInterval = 0

    /// One choice of Audiomaxxer.
    private struct Attempt {
        /// When the extension reported it was chosen (or, if that wasn't seen, first reported).
        let start: TimeInterval
        let pid: UInt32
        /// The activation itself was seen, so `start` is when it was chosen.
        let seenChosen: Bool
        /// It reached a process that had been the output already: it can't work.
        let stale: Bool
        /// Made in the app's own picker.
        let fromPicker: Bool
        var delivered = false
        /// "Play without Audiomaxxer" was used.
        var released = false
    }
    private var attempt: Attempt?
    /// Set when the link closed without "deactivated": wait until then for it to come back.
    private var reconnectUntil: TimeInterval = 0
    private var failureTimes: [TimeInterval] = []
    /// The last status (the extension repeats it every 0.5 s).
    private var reportedState: MDPLinkState?
    private var reportedPID: UInt32 = 0

    func coolingDown(at now: TimeInterval) -> Bool { now < readyAt }

    /// "Play without Audiomaxxer" was used: the end that follows isn't a failure.
    mutating func released() { attempt?.released = true }

    /// The picker opened, or won't (the app went to the background).
    mutating func stopRetrying() { failure?.retrying = false }

    // MARK: - Events

    mutating func handle(_ ev: MDPLinkEvent, _ ctx: Context) -> [Effect] {
        guard let kind = MDPLinkEventKind(rawValue: ev.kind) else { return [] }
        switch kind {
        case .connected:
            return [.log("link: extension connected")]
        case .disconnected:
            // The next connection's first status counts, even if it repeats the last one.
            reportedState = nil
            return [.log("link: extension disconnected" + (ev.error != 0 ? " (errno \(ev.error))" : ""))]
                + extensionLeft(at: ev.uptime, ctx)
        case .status:
            return extensionReported(ev, ctx)
        case .listenerRebuilt:
            return [.log("link: listening socket was broken (errno \(ev.error)); "
                         + (ev.state == 1 ? "opened again" : "opening it again shortly"))]
        default:
            return []
        }
    }

    /// Ends a lost link's wait and works out what to show. Call after the events, every check.
    mutating func update(now: TimeInterval, hasPeer: Bool) -> [Effect] {
        var out: [Effect] = []
        if let a = attempt, reconnectUntil > 0, !hasPeer, now > reconnectUntil {
            out += finish(a, at: now, failed: false, why: "the link closed and didn't come back", Context())
        }
        let c: Connection
        if let a = attempt {
            if reconnectUntil > 0 {
                c = .reconnecting
            } else if a.seenChosen && !a.delivered && now - a.start < Self.connectingShownFor {
                c = .connecting
            } else {
                c = .chosen
            }
        } else {
            c = .notChosen
        }
        connection = c
        if let f = failure, now - f.at > Self.failureMemory { failure = nil }
        return out
    }

    private mutating func extensionReported(_ ev: MDPLinkEvent, _ ctx: Context) -> [Effect] {
        guard let state = MDPLinkState(rawValue: ev.state) else { return [] }
        if state == reportedState && ev.pid == reportedPID { return [] }   // a heartbeat
        reportedState = state
        reportedPID = ev.pid
        let stale = ev.flags & MDP_LINK_FLAG_STALE != 0
        let t = ev.uptime
        var out: [Effect] = [.log("extension \(ev.pid): \(Self.name(state))"
                                  + (stale ? " (its process was ending)" : "")
                                  + ", \(ev.ioFrames) frames so far")]
        switch state {
        case .activated:
            out += beginAttempt(at: t, pid: ev.pid, seenChosen: true, stale: stale, ctx)
        case .delivering, .idle:
            // Connected in the middle (the app started after Audiomaxxer was chosen, or the link
            // came back): it's the output, since when isn't known.
            if attempt?.pid != ev.pid {
                out += beginAttempt(at: t, pid: ev.pid, seenChosen: false, stale: stale, ctx)
            }
            reconnectUntil = 0
            if state == .delivering { attempt?.delivered = true }
        case .releasing:
            attempt?.released = true
        case .deactivated, .failed:
            out += extensionEnded(at: t, pid: ev.pid, graceMs: ev.graceMs, publishFailed: state == .failed, ctx)
        default:
            break
        }
        return out
    }

    private mutating func beginAttempt(at t: TimeInterval, pid: UInt32, seenChosen: Bool, stale: Bool,
                                       _ ctx: Context) -> [Effect] {
        let fromPicker = ctx.pickerPresented || t - ctx.pickerClosedAt < Self.pickerAttribution
        attempt = Attempt(start: t, pid: pid, seenChosen: seenChosen, stale: stale, fromPicker: fromPicker)
        reconnectUntil = 0
        guard seenChosen else { return [] }
        failure = nil   // a new try
        return [.log("Audiomaxxer chosen" + (fromPicker ? " in the app's picker" : ""))]
    }

    /// The extension says it's no longer the output; its process ends `graceMs` later.
    private mutating func extensionEnded(at t: TimeInterval, pid: UInt32, graceMs: UInt32, publishFailed: Bool,
                                         _ ctx: Context) -> [Effect] {
        readyAt = max(readyAt, t + Double(graceMs) / 1000 + Self.readyMargin)
        guard let a = attempt, a.pid == pid else {
            // A failed publish quits before "chosen" was ever sent: it was still a choice.
            guard publishFailed else { return [] }
            let fromPicker = ctx.pickerPresented || t - ctx.pickerClosedAt < Self.pickerAttribution
            let a = Attempt(start: t, pid: pid, seenChosen: true, stale: false, fromPicker: fromPicker)
            return finish(a, at: t, failed: true, why: "its audio device couldn't be set up", ctx)
        }
        if publishFailed {
            return finish(a, at: t, failed: true, why: "its audio device couldn't be set up", ctx)
        }
        if a.stale {
            return finish(a, at: t, failed: true, why: "chosen while the last one was still ending", ctx)
        }
        if a.seenChosen && !a.released && t - a.start < Self.failWindow {
            return finish(a, at: t, failed: true,
                          why: String(format: "iOS dropped it %.1f s after it was chosen", t - a.start), ctx)
        }
        return finish(a, at: t, failed: false, why: a.released ? "released" : "another output was chosen", ctx)
    }

    /// The link closed. After "deactivated" that's the normal end (no attempt left); without it
    /// the process died or the link broke.
    private mutating func extensionLeft(at t: TimeInterval, _ ctx: Context) -> [Effect] {
        guard let a = attempt else { return [] }
        if a.released || (a.seenChosen && t - a.start < Self.failWindow) {
            readyAt = max(readyAt, t + Self.defaultGrace + Self.readyMargin)
            return a.released
                ? finish(a, at: t, failed: false, why: "released", ctx)
                : finish(a, at: t, failed: true, why: "the extension went away right after it was chosen", ctx)
        }
        reconnectUntil = t + Self.reconnectWait
        return [.log("link lost while Audiomaxxer was the output; waiting for it to come back")]
    }

    private mutating func finish(_ a: Attempt, at t: TimeInterval, failed: Bool, why: String,
                                 _ ctx: Context) -> [Effect] {
        attempt = nil
        reconnectUntil = 0
        guard failed else { return [.log("Audiomaxxer is no longer the output: \(why)")] }
        failureTimes = failureTimes.filter { t - $0 < Self.failureMemory } + [t]
        let repeated = failureTimes.count > 1
        // Once, for a choice made in the app's picker that has closed again, with the app on
        // screen. Not when it failed before within a minute: then something else is wrong (a
        // video app), and a picker popping up again and again wouldn't help.
        let retry = a.fromPicker && !repeated && !ctx.pickerPresented && !ctx.inBackground
        failure = Failure(at: t, retrying: retry, repeated: repeated)
        var out: [Effect] = [.log("DIDN'T CONNECT: \(why); \(failureTimes.count) in the last minute"
                                  + (retry ? "; opening the picker again when ready" : ""))]
        if retry { out.append(.retry) }
        return out
    }

    static func name(_ s: MDPLinkState) -> String {
        switch s {
        case .activated: "chosen"
        case .delivering: "audio started"
        case .idle: "audio paused"
        case .releasing: "releasing"
        case .deactivated: "no longer the output"
        case .failed: "failed to set up"
        default: "state \(s.rawValue)"
        }
    }
}
