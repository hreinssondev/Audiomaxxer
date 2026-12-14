import Foundation

/// How the audio session is set up on CarPlay (2026-12-14). Every other output keeps the
/// session exactly as it always was (`.normal`).
///
/// The app plays in `.playAndRecord` (AudioIO's header: why). A session that can record takes
/// the car's microphone on CarPlay, and iOS then moves the car to its two-way call channel:
/// mono, narrowband, voice processing. Music through Audiomaxxer sounded "horrible" there.
/// So on CarPlay:
/// 1. `.pinnedMic`: still `.playAndRecord`, with the input pinned to the iPhone's own mic, so
///    the car's mic (and with it the call channel) isn't used.
/// 2. `.playback`: if the sound still comes at call quality (car mic still the input, mono, or
///    24 kHz or less) for `poorFor` seconds, the session switches to `.playback`, which has no
///    input at all. Its risk: our output may follow the system output into Audiomaxxer itself
///    (the loop that `.playAndRecord` avoids). If that happens it goes back to 1 and doesn't
///    try 2 again until CarPlay reconnects.
///
/// Plain logic, no audio, so it is tested on the Mac (Scripts/test-carplay.sh, Tests/CarPlay).
struct CarPlayAudio {
    enum Mode: Equatable, CustomStringConvertible {
        /// Not on CarPlay: the session as always (`.playAndRecord`, iOS picks the input).
        case normal
        /// On CarPlay: `.playAndRecord`, input pinned to the iPhone's mic.
        case pinnedMic
        /// On CarPlay, the fallback: `.playback`, no input.
        case playback

        var description: String {
            switch self {
            case .normal: return "normal"
            case .pinnedMic: return "CarPlay, iPhone mic"
            case .playback: return "CarPlay, playback mode"
            }
        }
    }

    /// The session's current route, as far as this needs it.
    struct Route: Equatable {
        /// An output is CarPlay.
        var carPlay = false
        /// The input is the car's mic.
        var carMicInput = false
        var sampleRate: Double = 48000
        var outputChannels = 2
    }

    /// Call quality this long after the session started in `.pinnedMic`: switch to `.playback`.
    static let poorFor: TimeInterval = 2
    /// CarPlay's call channel runs at 16 or 24 kHz; music runs at 44.1 or 48 kHz.
    static let poorRate: Double = 24000

    /// `.pinnedMic` wasn't enough on this CarPlay connection.
    private(set) var fallback = false
    /// `.playback` sent our output into Audiomaxxer, or couldn't be set up, on this CarPlay
    /// connection: not tried again until CarPlay reconnects.
    private(set) var noPlayback = false
    private var poorSince: TimeInterval?

    /// What the session should be for `route`. Not CarPlay: always `.normal`.
    func mode(for route: Route) -> Mode {
        guard route.carPlay else { return .normal }
        return fallback && !noPlayback ? .playback : .pinnedMic
    }

    static func isPoor(_ r: Route) -> Bool {
        r.carMicInput || r.sampleRate <= poorRate || r.outputChannels < 2
    }

    /// `.playback` couldn't be set up: back to `.pinnedMic` (call quality beats no sound).
    mutating func ruleOutPlayback() {
        noPlayback = true
    }

    /// The session was (re)started: quality is judged afresh.
    mutating func sessionStarted() {
        poorSince = nil
    }

    /// Follows the route of a session started in `sessionMode`. Returns a line for the
    /// connection log when it changes its mind; `mode(for:)` then says what the session needs.
    /// `loopback`: our output is on the Audiomaxxer device itself. The route then shows that
    /// device, not CarPlay, so it says nothing about CarPlay (AudioIO.leaveLoop gets out of it).
    mutating func update(route: Route, sessionMode: Mode, loopback: Bool,
                         now: TimeInterval) -> String? {
        if loopback {
            poorSince = nil
            guard sessionMode == .playback, !noPlayback else { return nil }
            noPlayback = true
            return "CarPlay: playback mode sent our output into Audiomaxxer; back to the iPhone mic"
        }
        guard route.carPlay else {
            // Off CarPlay: the next connection starts from 1 again.
            fallback = false
            noPlayback = false
            poorSince = nil
            return nil
        }
        guard sessionMode == .pinnedMic, !fallback, !noPlayback else { return nil }
        guard Self.isPoor(route) else {
            poorSince = nil
            return nil
        }
        guard let t = poorSince else {
            poorSince = now
            return nil
        }
        guard now - t >= Self.poorFor else { return nil }
        fallback = true
        poorSince = nil
        return "CarPlay still at call quality (\(Self.describe(route))): switching to playback mode"
    }

    static func describe(_ r: Route) -> String {
        "\(Int(r.sampleRate)) Hz, \(r.outputChannels == 1 ? "mono" : "\(r.outputChannels) ch"), "
            + (r.carMicInput ? "car mic" : "iPhone mic")
    }
}
