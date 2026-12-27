import Foundation

/// How the audio session is set up on CarPlay. Every other output keeps the session exactly as
/// it always was (`.normal`).
///
/// The app plays in `.playAndRecord` (AudioIO's header: why). A session that can record takes
/// the car's microphone on CarPlay, and iOS then moves the car to its two-way call channel:
/// mono, narrowband, voice processing. So on CarPlay these are tried, in this order:
/// 1. `.videoMode`: `.playAndRecord` in the video recording mode. Reported on Apple's forum to
///    take the iPhone's mic and leave the sound on CarPlay.
/// 2. `.pinnedMic`: the input pinned to the iPhone's mic. Reported to move the sound to the
///    iPhone's speaker (developer.apple.com/forums/thread/732202).
/// 3. `.playback`: no input at all. Our output may then follow the system output into
///    Audiomaxxer itself (the loop that `.playAndRecord` avoids).
/// 4. `.normal`: the car's mic, call quality, but steady.
///
/// Each is tried once per CarPlay connection, and one that has worked for `settleFor` is kept.
/// Until 0.5.0 the mode followed the route alone: when `.pinnedMic` moved the sound to the
/// speaker, CarPlay seemed gone, the session went back to `.normal`, the sound came back to
/// CarPlay, and so on, about once a second. So leaving CarPlay is now judged by the car, not by
/// where the sound goes, and what failed is remembered for a while after the car seems gone.
///
/// Plain logic, no audio, so it is tested on the Mac (Scripts/test-carplay.sh, Tests/CarPlay).
struct CarPlayAudio {
    enum Mode: Equatable, CustomStringConvertible {
        case normal, videoMode, pinnedMic, playback

        var description: String {
            switch self {
            case .normal: return "normal"
            case .videoMode: return "video mode"
            case .pinnedMic: return "iPhone mic"
            case .playback: return "playback mode"
            }
        }
    }

    /// The session's current route, as far as this needs it.
    struct Route: Equatable {
        /// An output is CarPlay.
        var carPlay = false
        /// The input is the car's mic.
        var carMicInput = false
        /// The car's mic could be chosen: the car is connected, wherever the sound goes.
        /// (`.playback` has no inputs, so it never shows there.)
        var carAvailable = false
        /// The output is headphones, Bluetooth, USB…: neither CarPlay nor the iPhone itself.
        var otherDevice = false
        var sampleRate: Double = 48000
        var outputChannels = 2
    }

    static let order: [Mode] = [.videoMode, .pinnedMic, .playback]
    /// Call quality, or the sound off CarPlay, for this long after a start: the next mode.
    static let badFor: TimeInterval = 2
    /// Our output on Audiomaxxer itself for this long, not just in passing: the next mode. Shorter
    /// than the 1 s after which AudioIO.leaveLoop restarts the session.
    static let loopFor: TimeInterval = 0.5
    /// Full quality on CarPlay for this long: the mode is kept. Later spells of call quality
    /// (Siri, a call) aren't its fault.
    static let settleFor: TimeInterval = 5
    /// No sign of the car for this long: it is gone, back to `.normal`.
    static let goneFor: TimeInterval = 3
    /// The car back within this time of going: the same connection, what failed still counts.
    static let sameFor: TimeInterval = 10
    /// CarPlay's call channel runs at 16 or 24 kHz; music runs at 44.1 or 48 kHz.
    static let poorRate: Double = 24000

    private(set) var connected = false
    private(set) var failed: [Mode] = []
    /// The mode in use has proved itself on this connection.
    private(set) var settled = false

    private var badSince: TimeInterval?
    private var loopSince: TimeInterval?
    private var goodSince: TimeInterval?
    private var absentSince: TimeInterval?
    private var goneAt: TimeInterval?
    /// The mode in use when the car seemed to go, and how often a settled one lost it like that.
    private var modeWhenGone = Mode.normal
    private var drops = 0
    private var startFailures = 0
    /// Modes the session has started in on this connection.
    private var started: [Mode] = []

    /// What the session should be. Not on CarPlay: always `.normal`.
    var mode: Mode {
        guard connected else { return .normal }
        return Self.order.first { !failed.contains($0) } ?? .normal
    }

    static func isPoor(_ r: Route) -> Bool {
        r.carMicInput || r.sampleRate <= poorRate || r.outputChannels < 2
    }

    /// The session was (re)started: judged afresh.
    mutating func sessionStarted() {
        startFailures = 0
        if !started.contains(mode) { started.append(mode) }
        clearTimers()
    }

    /// The session couldn't be started in `mode`. `refused`: iOS doesn't take the setup itself.
    /// Anything else only counts after three times in a row, never while something else (a call,
    /// Siri) has the audio, and not if the mode has started before: iOS also refuses starts right
    /// after a call. Returns a line for the log if the mode is given up.
    mutating func startFailed(in mode: Mode, refused: Bool, interrupted: Bool) -> String? {
        guard mode != .normal, mode == self.mode, !interrupted else { return nil }
        startFailures += 1
        guard refused || (startFailures >= 3 && !started.contains(mode)) else { return nil }
        return giveUp("couldn't be started")
    }

    /// Follows the route, ~10×/s and at every change. Returns a line for the log when something
    /// is decided; `mode` then says what the session needs.
    /// - loopback: our output is on the Audiomaxxer device itself. The route shows that device
    ///   then, so it says nothing about the car (AudioIO.leaveLoop gets out of it).
    /// - speakerHeld: the user chose the iPhone's speaker in Change Output.
    mutating func update(route: Route, sessionMode: Mode, loopback: Bool, speakerHeld: Bool = false,
                         now: TimeInterval) -> String? {
        guard connected else {
            guard route.carPlay, !loopback else { return nil }
            return connect(now)
        }
        if loopback {
            let since = loopSince ?? now
            clearTimers()
            loopSince = since
            // The `.playAndRecord` modes only get there by the user's hand once they work.
            guard sessionMode == mode, mode != .normal, !settled || mode == .playback,
                  now - since >= Self.loopFor else { return nil }
            return giveUp("sent our output into Audiomaxxer")
        }
        loopSince = nil
        guard route.carPlay || route.carMicInput || route.carAvailable else {
            badSince = nil
            goodSince = nil
            let since = absentSince ?? now
            absentSince = since
            guard now - since >= Self.goneFor else { return nil }
            modeWhenGone = mode
            goneAt = now
            connected = false
            clearTimers()
            return "CarPlay gone"
        }
        absentSince = nil
        guard sessionMode == mode, mode != .normal, !settled, !speakerHeld, !route.otherDevice else {
            badSince = nil
            goodSince = nil
            return nil
        }
        if route.carPlay && !Self.isPoor(route) {
            badSince = nil
            let since = goodSince ?? now
            goodSince = since
            guard now - since >= Self.settleFor else { return nil }
            settled = true
            return "CarPlay: \(mode) works (\(Self.describe(route))), keeping it"
        }
        goodSince = nil
        let since = badSince ?? now
        badSince = since
        guard now - since >= Self.badFor else { return nil }
        return giveUp(route.carPlay ? "is at call quality (\(Self.describe(route)))"
                                    : "moved the sound off CarPlay")
    }

    private mutating func connect(_ now: TimeInterval) -> String {
        connected = true
        clearTimers()
        guard let gone = goneAt, now - gone < Self.sameFor else {
            failed = []
            started = []
            settled = false
            drops = 0
            return "CarPlay connected: trying \(mode)"
        }
        // In `.normal` the car shows again right away: the mode may have hidden it. One that had
        // worked gets a second chance, for a real drop of the connection.
        if modeWhenGone != .normal {
            if settled, drops == 0 {
                drops = 1
            } else {
                return giveUp("lost CarPlay")
            }
        }
        return "CarPlay back: \(mode)"
    }

    private mutating func giveUp(_ why: String) -> String {
        let old = mode
        failed.append(old)
        settled = false
        drops = 0
        startFailures = 0
        clearTimers()
        return "CarPlay: \(old) \(why); " + (mode == .normal ? "nothing left to try, staying at call quality" : "trying \(mode)")
    }

    private mutating func clearTimers() {
        badSince = nil
        loopSince = nil
        goodSince = nil
        absentSince = nil
    }

    static func describe(_ r: Route) -> String {
        "\(Int(r.sampleRate)) Hz, \(r.outputChannels == 1 ? "mono" : "\(r.outputChannels) ch"), "
            + (r.carMicInput ? "car mic" : "no car mic")
    }
}

/// Audiomaxxer doesn't work on CarPlay, and this notices it, so the app can say so (issue #2).
///
/// iOS feeds an output like ours through a "Music VAD". With our own sound on CarPlay it creates
/// that and drops it at once: no sound ever comes, and the music is silent. Tested 2026-12-27 on an
/// iPhone 12 Pro (iOS 27.2.1) with Apple's CarPlay Simulator: play-and-record with the car's mic
/// and in video mode, and playback, got nothing. With our output on the iPhone's speaker the music
/// came, and it stopped within half a second of our output moving to the car.
/// The modes above still matter: the app must not put the car on its call channel.
struct CarBypass {
    /// Longer than the start of a song takes.
    static let after: TimeInterval = 4
    /// Our output off the car for this long, not just while the route changes.
    static let goneFor: TimeInterval = 3

    /// Audiomaxxer is chosen on CarPlay and gets no sound.
    private(set) var on = false
    private var waitingSince: TimeInterval?
    private var carSeen: TimeInterval?

    /// - chosen: Audiomaxxer is the output, as far as the extension knows.
    /// - receiving: sound arrives from it.
    /// - onCar: our own output is CarPlay.
    /// Returns a line for the log when `on` changes.
    mutating func update(chosen: Bool, receiving: Bool, onCar: Bool, now: TimeInterval) -> String? {
        if onCar { carSeen = now }
        let car = carSeen.map { now - $0 < Self.goneFor } ?? false
        guard chosen, !receiving, car else {
            waitingSince = nil
            guard on else { return nil }
            on = false
            return receiving ? "CarPlay: sound comes to Audiomaxxer after all"
                : !chosen ? "CarPlay: Audiomaxxer is no longer chosen" : "CarPlay: our output has left the car"
        }
        let since = waitingSince ?? now
        waitingSince = since
        guard !on, now - since >= Self.after else { return nil }
        on = true
        return "CarPlay: Audiomaxxer is chosen, but iOS sends it no sound"
    }
}
