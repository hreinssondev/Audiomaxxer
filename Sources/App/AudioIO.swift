//  AudioIO.swift
//  Receives the system audio that the extension forwards over 127.0.0.1, runs it through the
//  DSP engine and plays it on the real output (speaker, AirPods, USB DAC…).
//
//  Device-verified constraints (from the passthrough sample this is built on):
//  - The extension cannot open an AVAudioSession, so playback happens here, in the app.
//  - The app must not carry a non-empty media-device entitlement ('!pla' on every category).
//  - Never use MPNowPlayingInfoCenter / MPRemoteCommandCenter here: claiming Now Playing moves
//    this session into the long-form routing context, so its output goes into the virtual
//    device (itself) and the speaker goes silent.
//  - .playAndRecord + .mixWithOthers + .allowBluetoothA2DP: keeps our output on the local route,
//    does not silence the app that is playing, and allows A2DP headphones.
//
//  AirPlay (2026-12-13): iOS's own AirPlay can't carry our output (picking a receiver moves the
//  music there directly, around the EQ). Instead a second DSP engine at 44.1 kHz feeds our own
//  AirPlay 1 sender (RAOPSession) while the local engine plays silence; see startAirPlay.
//
//  CarPlay (2026-12-14): .playAndRecord took the car's mic, and the car then played our sound on
//  its call channel (mono, narrowband). On CarPlay only, other ways to set the session up are
//  tried, each once per connection (CarPlayAudio.swift). Every other output keeps the session
//  exactly as before (mode .normal).
//
//  Change Output (2026-12-16): the status-line menu moves our own output between the iPhone's
//  speaker and the headphones/Bluetooth/USB device iOS has connected, while Audiomaxxer stays the
//  system output (picking another output in iOS's picker would replace Audiomaxxer). Only the
//  speaker override is in our hands: apps can't list or choose Bluetooth devices. See playOnSpeaker.
//
//  Staying alive (0.5.0): with its audio stopped, iOS suspends the app within seconds, and nothing
//  starts the audio again. So after an interruption it is retried even if iOS never says it ended,
//  on background time asked for (stayAwake), whenever the app comes to the front, and by the
//  Control Center button (startFromButton).
//  ConnectionLog keeps a record of it on the phone.
//
//  Other apps (0.6.0): an app that opens can make iOS change the hardware's sample rate, which stops
//  our engine. Then only the engine is made anew, at once (rebuildEngine), not the session: setting
//  that up again asks for 48 kHz again, against the other app. Dropouts are in ConnectionLog too.
//
//  The rest of this file is as it was at the tag manual-changing (2026-12-13), restored on
//  2026-12-14: the output-selection tracking that came after it is gone again.

import AVFoundation
import DSPKit
import Synchronization
import UIKit
import os

/// Tells the local render block to stand aside (play silence, pull nothing) while AirPlay has
/// the audio: only one engine may pull from the link.
final class RenderGate: Sendable {
    let airPlay = Atomic<Bool>(false)
}

@MainActor
final class AudioIO: ObservableObject {

    static let shared = AudioIO()

    private let log = Logger(subsystem: "com.hreinsson.SoundMaXXer", category: "audio")

    private var avEngine = AVAudioEngine()
    private var node: AVAudioSourceNode?
    /// The engine making the sound now: AirPlay's while streaming, else the local one.
    private(set) var dsp: DSPEngine?
    private var localDSP: DSPEngine?

    /// Called whenever a new DSP engine is created (new sample rate): push parameters to it.
    var onEngine: ((DSPEngine) -> Void)?

    @Published private(set) var running = false
    @Published private(set) var listening = false
    @Published private(set) var extensionConnected = false
    @Published private(set) var sampleRate: Double = 48000
    @Published private(set) var status = "Starting"
    /// Where the processed sound goes: the AirPlay receiver while streaming, else the local output.
    @Published private(set) var routeName = "—"
    @Published private(set) var routeUID = ""
    /// What `routeUID` is (AirPlay while streaming, else the local output's kind).
    @Published private(set) var routeKind = OutputKind.other
    /// The phone's own output (speaker, headphones…), AirPlay or not.
    @Published private(set) var localRouteName = "—"
    private var localRouteUID = ""
    private var localRouteKind = OutputKind.other
    /// Our own output is going into the virtual device (would feed back): muted.
    @Published private(set) var loopback = false
    @Published private(set) var outputVolume: Float = 0
    /// "Play without Audiomaxxer" was tapped and the extension hasn't gone yet (up to ~0.3 s).
    @Published private(set) var releasing = false

    // Change Output
    struct LocalDevice: Equatable {
        let name: String
        let uid: String
        let kind: OutputKind
    }
    /// The headphones, Bluetooth device, USB DAC… iOS routes our output to when we let it, while
    /// it seems connected. Change Output offers it beside the speaker.
    @Published private(set) var externalDevice: LocalDevice?
    /// Change Output → iPhone Speaker: our output is held on the speaker although a device is
    /// connected (overrideOutputAudioPort, set again after every restart of the session).
    @Published private(set) var speakerForced = false

    // AirPlay
    struct AirPlayTarget: Equatable {
        let id: String
        let name: String
        var connected = false
    }
    @Published private(set) var airPlay: AirPlayTarget?
    /// Shown in the status line for a few seconds after AirPlay fails or ends.
    @Published private(set) var airPlayMessage: String?
    /// The receiver's volume, shown for a moment after a volume-button press.
    @Published private(set) var volumeMessage: String?
    private var receiverVolume: ReceiverVolume?
    private let volumeButtons = VolumeButtons()
    private var volumeMessageTask: Task<Void, Never>?
    let airPlayBrowser = AirPlayBrowser()
    private var raop: RAOPSession?
    private var airPlayDSP: DSPEngine?
    private let gate = RenderGate()
    private var extensionGoneSince: TimeInterval?
    private var messageTask: Task<Void, Never>?

    // CarPlay (CarPlayAudio.swift)
    private var carPlay = CarPlayAudio()
    /// The mode the session was last set up in: .normal on every output but CarPlay.
    private var sessionMode: CarPlayAudio.Mode = .normal
    /// Our output is CarPlay (refreshRoute).
    private var routeIsCarPlay = false
    /// Audiomaxxer is chosen on CarPlay, where iOS sends it no sound (CarBypass).
    @Published private(set) var silentOnCarPlay = false
    private var carBypass = CarBypass()

    /// A call, Siri, an alarm… took the audio. Cleared once it runs again (retried in `tick`).
    private var interrupted = false
    /// Why the audio didn't start, so the log has it once and not at every retry.
    private var startProblem: String?
    /// Background time asked for while the audio is stopped (stayAwake); once per stop.
    private var awakeTask = UIBackgroundTaskIdentifier.invalid
    private var awakeAsked = false
    private var lastStartAttempt: TimeInterval = 0
    /// Starts since the audio last ran for 5 s: the first few follow each other quickly.
    private var restarts = 0
    private var aliveSince: TimeInterval?
    /// Dropouts not in the log yet (logDropouts).
    private var dropouts: [Double] = []
    private var gapsSeen: (engine: ObjectIdentifier, count: UInt32)?
    private var dropoutsLogged: TimeInterval = 0
    /// The app isn't paid for (Store): no audio session, and no listening sockets, so the extension
    /// takes the app as not running and iOS isn't offered Audiomaxxer. Until `setLocked(false)`.
    private(set) var locked = true
    private var observers: [NSObjectProtocol] = []
    private var volumeKVO: NSKeyValueObservation?

    private init() {
        ConnectionLog.appStarted()
        MDPLinkReceiver.shared.onListenerRepair = { err, reopened in
            ConnectionLog.add("listening socket broken (errno \(err)), \(reopened ? "opened again" : "retrying")")
        }
        observeSession()
    }

    // MARK: - Session events

    private func observeSession() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification,
                                        object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = raw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:)) ?? .unknown
            Task { @MainActor in self?.routeChanged(reason) }
        })
        // iOS stopped the engine because the hardware's sample rate or channels changed.
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange,
                                        object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.engineConfigurationChanged() }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification,
                                        object: nil, queue: .main) { [weak self] note in
            // No default: rawValue 0 is .began.
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
            Task { @MainActor in self?.handleInterruption(raw: raw) }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleMediaServicesReset() }
        })
        // iOS 27's replacements for the interruption notification, which it still sends. Handling
        // both does no harm: they only mark the interruption or start audio that isn't running.
        observers.append(nc.addObserver(forName: AVAudioSession.didBecomeInactiveNotification,
                                        object: nil, queue: .main) { [weak self] note in
            let ctx = note.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext
            let bySystem = ctx?.source == .system
            let interruption = ctx?.interruptionContext != nil
            Task { @MainActor in self?.sessionDeactivated(bySystem: bySystem, interruption: interruption) }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.resumptionRecommendationNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.resumptionRecommended() }
        })
        observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.appBecameActive() }
        })
        // Sent on a swipe-away while the app runs in the background. No hop to a Task: the app
        // ends as soon as this returns.
        observers.append(nc.addObserver(forName: UIApplication.willTerminateNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { ConnectionLog.appEnding(self?.stateForLog ?? "") }
        })
        volumeKVO = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.initial, .new]) { _, change in
            let v = change.newValue ?? 0
            Task { @MainActor in
                AudioIO.shared.outputVolume = v
                AudioIO.shared.volumeButtons.volumeChanged(to: v)
            }
        }
    }

    private func handleInterruption(raw: UInt) {
        guard let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            ConnectionLog.add("audio interrupted")
            interrupted = true
            stopEngine()
            status = Self.interruptedStatus
            stayAwake()
        case .ended:
            ConnectionLog.add("interruption ended")
            interrupted = false
            stayAwake(again: true)
            start()
        @unknown default:
            interrupted = false
        }
    }

    private static let interruptedStatus = "Interrupted (call or another app took audio)"

    /// iOS 27: the session went inactive. Only marked here; the interruption notification stops
    /// the engine, so a deactivation that leaves it running doesn't silence it. Our own
    /// setActive(false) (leaveLoop) comes here too.
    private func sessionDeactivated(bySystem: Bool, interruption: Bool) {
        ConnectionLog.add("session deactivated by \(bySystem ? "iOS" : "the app")\(interruption ? " (interruption)" : "")")
        if bySystem && interruption && !alive { interrupted = true }
    }

    /// iOS 27: the interruption is over. Audiomaxxer resumes whatever iOS recommends: it mixes with
    /// the others and has to keep running for the extension.
    private func resumptionRecommended() {
        ConnectionLog.add("iOS: the audio may resume")
        guard !alive else { return }
        stayAwake(again: true)
        // Seen on 22 December after a 32 s call: `handleInterruption` had just started the audio, but
        // its engine wasn't running. Setting the whole session up anew was refused, and the app
        // slept until it was opened an hour later. So try the engine alone first.
        if running {
            do {
                try avEngine.start()
                ConnectionLog.add("engine started again: \(avEngine.isRunning ? "running" : "not running")")
            } catch {
                ConnectionLog.add("engine didn't start again: \((error as NSError).code)")
            }
        }
        if !alive { start() }
    }

    private func appBecameActive() {
        guard !locked else { return }
        // Suspended meanwhile? Its sockets are broken then: check now, not at the next probe.
        MDPLinkReceiver.shared.checkListener()
        guard !alive else { return }
        ConnectionLog.add("app opened with the audio stopped: starting it")
        start()
    }

    /// The Control Center button (StartIntent), usually with the app in the background: checks the
    /// listening socket and starts the audio, or restarts it if it runs, in case it is silent.
    /// False if it still doesn't run after ~3 s.
    func startFromButton() async -> Bool {
        ConnectionLog.add("Start button: \(stateForLog)")
        MDPLinkReceiver.shared.checkListener()
        // Launched by the button: AppModel has just started it.
        let justStarted = alive && ProcessInfo.processInfo.systemUptime - lastStartAttempt < 2
        if !justStarted { start() }
        for _ in 0..<5 where !alive {
            try? await Task.sleep(for: .milliseconds(600))
            if !alive { start() }
        }
        return alive
    }

    // MARK: - Staying alive

    private var alive: Bool { running && avEngine.isRunning }

    /// The audio is stopped: asks iOS for time (usually about 30 s) to get it going again before
    /// the app is suspended. Once per stop, and `again` when an interruption ends: the first time
    /// may be used up by then. Given back as soon as the audio runs.
    private func stayAwake(again: Bool = false) {
        guard again || !awakeAsked else { return }
        awakeAsked = true
        let earlier = awakeTask
        defer { if earlier != .invalid { UIApplication.shared.endBackgroundTask(earlier) } }
        awakeTask = UIApplication.shared.beginBackgroundTask(withName: "Restart the audio") { [weak self] in
            ConnectionLog.add("audio still stopped and the background time is up: iOS suspends the app now")
            ConnectionLog.flush()
            self?.endAwakeTask()
        }
    }

    private func endAwakeTask() {
        guard awakeTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(awakeTask)
        awakeTask = .invalid
    }

    private var stateForLog: String {
        "audio \(alive ? "running" : interrupted ? "interrupted" : "stopped"), "
            + (extensionConnected ? "Audiomaxxer is the output, sound to \(routeName)" : "Audiomaxxer isn't the output")
    }

    private func handleMediaServicesReset() {
        log.notice("media services were reset")
        ConnectionLog.add("media services were reset")
        stopEngine()
        avEngine = AVAudioEngine()
        interrupted = false
        lastStartAttempt = 0
        start()
    }

    private func routeChanged(_ reason: AVAudioSession.RouteChangeReason) {
        if speakerForced { keepSpeaker(after: reason) }
        refreshRoute()
        // CarPlay came or went: set the session up for it. Never on other outputs.
        if checkCarPlay() { return }
        // A new output may run at another rate (USB DAC at 44.1/96 kHz…): rebuild the engine.
        let sr = AVAudioSession.sharedInstance().sampleRate
        if running, sr > 0, let d = dsp, abs(d.outputRate - sr) > 1 {
            log.notice("sample rate \(d.outputRate) -> \(sr), restarting")
            rebuildEngine("sample rate \(Int(d.outputRate)) -> \(Int(sr)) Hz")
        }
    }

    private func engineConfigurationChanged() {
        // Still running: our own start, or already restarted by routeChanged.
        guard running, !avEngine.isRunning, !interrupted, !locked else { return }
        rebuildEngine("iOS stopped the engine: the hardware changed")
    }

    /// The hardware changed under a session that is still active: a new engine for it, and the
    /// session left as it is.
    private func rebuildEngine(_ why: String) {
        // On CarPlay the session may need another mode. And if this keeps happening, everything
        // anew, at `tick`'s pace.
        guard sessionMode == .normal, !carPlay.connected else { return start() }
        guard restarts < Self.quickRestarts else { return }
        restarts += 1
        lastStartAttempt = ProcessInfo.processInfo.systemUptime
        ConnectionLog.add("\(why): engine restarted")
        stopEngine()
        startEngine()
    }

    private static let quickRestarts = 5

    // MARK: - Start / stop

    /// Unlocked: starts the audio. Locked again (the trial is over, or a refund): stops everything. The extension then
    /// finds the app gone and gives the output back.
    func setLocked(_ lock: Bool) {
        if lock { status = "Locked" }
        guard lock != locked else { return }
        locked = lock
        ConnectionLog.add(lock ? "locked: the audio stops" : "unlocked")
        guard lock else { return start() }
        stopAirPlay()
        stopEngine()
        MDPLinkReceiver.shared.stop()
        listening = false
        extensionConnected = false
        releasing = false
        endAwakeTask()
        do { try AVAudioSession.sharedInstance().setActive(false) } catch {
            log.error("deactivate failed \((error as NSError).code)")
        }
    }

    /// Runs continuously (silence while nothing is routed to us) so the app, and with it the
    /// listening socket, stays alive in the background.
    func start() {
        guard !locked else { return }
        lastStartAttempt = ProcessInfo.processInfo.systemUptime
        stopEngine()

        if !MDPLinkReceiver.shared.listening, !MDPLinkReceiver.shared.start() {
            status = "Cannot open the local listening socket"
            return
        }

        let session = AVAudioSession.sharedInstance()
        // .normal on every output but CarPlay: the session as it always was.
        followCarPlay()
        let mode = carPlay.mode
        var step = "category"
        do {
            if mode == .playback {
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            } else {
                try session.setCategory(.playAndRecord, mode: mode == .videoMode ? .videoRecording : .default,
                                        options: [.defaultToSpeaker, .mixWithOthers, .allowBluetoothA2DP])
            }
            step = "preferences"
            try session.setPreferredSampleRate(48000)
            try session.setPreferredIOBufferDuration(0.005)
            // The preferred input is only ever set on CarPlay, and cleared once off it.
            if mode == .pinnedMic {
                // Before activating too, so the car's mic isn't taken even for a moment (the
                // session is normally active already; on a first start this may not take).
                pinInputToBuiltInMic(session)
            } else if session.preferredInput != nil {
                do { try session.setPreferredInput(nil) } catch {
                    log.error("preferred input not cleared \((error as NSError).code)")
                }
                log.notice("input back to the system's choice")
            }
            step = "activation"
            try session.setActive(true)
            if mode == .pinnedMic, !pinInputToBuiltInMic(session) {
                log.notice("CarPlay: the iPhone mic couldn't be made the input")
            }
            // A new category drops the override.
            if speakerForced { overrideOutput(toSpeaker: true) }
        } catch {
            // On CarPlay: the next mode at the next try, rather than no sound at all.
            if let line = carPlay.startFailed(in: mode, refused: step == "category", interrupted: interrupted) {
                ConnectionLog.add(line)
            }
            startFailed("Audio session failed (\(step))", error)
            return
        }
        sessionMode = mode
        carPlay.sessionStarted()
        startEngine()
    }

    /// The engine alone, for the session as it is now.
    private func startEngine() {
        let session = AVAudioSession.sharedInstance()
        let sr = session.sampleRate > 0 ? session.sampleRate : 48000
        guard let d = DSPEngine(inputRate: 48000, outputRate: sr) else {
            status = "Could not create the DSP engine"
            return
        }
        d.setSource(pull: MDPLinkPull, available: MDPLinkAvailable, discard: MDPLinkDiscard)
        d.setMuted(loopback)
        if let old = localDSP { d.inheritBuffer(from: old) }
        localDSP = d
        if airPlayDSP == nil {
            dsp = d
            onEngine?(d)
        }

        let p = d.pointer
        let gate = self.gate
        let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
        let src = AVAudioSourceNode(format: fmt) { _, _, frameCount, ablPtr -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(ablPtr)
            if gate.airPlay.load(ordering: .relaxed) {
                for b in abl { if let m = b.mData { memset(m, 0, Int(b.mDataByteSize)) } }
            } else if abl.count >= 2,
               let l = abl[0].mData?.assumingMemoryBound(to: Float.self),
               let r = abl[1].mData?.assumingMemoryBound(to: Float.self) {
                amx_render(p, l, r, frameCount)
            } else {
                for b in abl { if let m = b.mData { memset(m, 0, Int(b.mDataByteSize)) } }
            }
            return noErr
        }
        avEngine.attach(src)
        avEngine.connect(src, to: avEngine.mainMixerNode, format: fmt)
        node = src

        do {
            try avEngine.start()
        } catch {
            startFailed("Audio engine failed", error)
            return
        }
        running = true
        sampleRate = sr
        status = "Ready"
        interrupted = false
        startProblem = nil
        refreshRoute()
        ConnectionLog.add("audio started, \(Int(sr)) Hz, \(localRouteName)\(avEngine.isRunning ? "" : ", but the engine stopped at once")")
        log.notice("started sr=\(sr) route=\(self.routeName, privacy: .public)")
        if carPlay.connected {
            let now = carPlayRoute().map(CarPlayAudio.describe) ?? "no route yet"
            ConnectionLog.add("CarPlay: started in \(sessionMode): \(now)")
        }
    }

    private func startFailed(_ what: String, _ error: Error) {
        let ns = error as NSError
        let problem = "\(what): \(ns.domain) \(ns.code)"
        // During a call every retry fails: keep saying why.
        status = interrupted ? Self.interruptedStatus : problem
        log.error("\(problem, privacy: .public)")
        guard startProblem != problem else { return }
        startProblem = problem
        ConnectionLog.add("audio didn't start: \(problem)")
    }

    private func stopEngine() {
        if let n = node {
            avEngine.disconnectNodeOutput(n)
            avEngine.detach(n)
        }
        node = nil
        avEngine.stop()
        if running { running = false }
        // Keep `dsp` alive until the next start replaces it: the render block captured its pointer.
    }

    // MARK: - Periodic check (called by the model ~10×/s)

    func tick() {
        guard !locked else { return }
        let link = MDPLinkReceiver.shared
        if listening != link.listening { listening = link.listening }
        if extensionConnected != link.hasPeer {
            extensionConnected = link.hasPeer
            if !link.hasPeer { releasing = false }
            log.notice("extension \(link.hasPeer ? "connected" : "disconnected", privacy: .public)")
            ConnectionLog.add(link.hasPeer ? "Audiomaxxer is the output" : "Audiomaxxer is no longer the output")
        }
        // Audiomaxxer no longer the output: let the receiver go after a moment, or it stays on
        // its AirPlay input playing silence.
        if airPlay != nil {
            let now = ProcessInfo.processInfo.systemUptime
            if link.hasPeer {
                extensionGoneSince = nil
            } else if let t = extensionGoneSince {
                if now - t > 3 { stopAirPlay() }
            } else {
                extensionGoneSince = now
            }
        }
        // The audio stopped (an interruption, a change of hardware, a failed start): start it again.
        // During an interruption less often, but iOS may never say that it ended.
        // The first few tries follow quickly: two changes of the hardware right after each other
        // used to mean 2 s of silence.
        let now = ProcessInfo.processInfo.systemUptime
        if alive {
            endAwakeTask()
            awakeAsked = false
            if aliveSince == nil { aliveSince = now }
            if let t = aliveSince, now - t > 5 { restarts = 0 }
        } else {
            aliveSince = nil
            stayAwake()
            // Not on CarPlay, where every failed try uses up one of its modes.
            let quick = restarts < Self.quickRestarts && !routeIsCarPlay && !carPlay.connected
            if now - lastStartAttempt > (interrupted ? 5 : quick ? 0.3 : 2) {
                restarts += 1
                start()
            }
        }
        ConnectionLog.beat(stateForLog)
        // On CarPlay only: how the mode does, and changes that came too soon after a start.
        if routeIsCarPlay || carPlay.connected || sessionMode != .normal { checkCarPlay() }
    }

    /// Notes dropouts (`DSPEngine.Meters.gaps`) in the log, a few to a line. A pause of under 2 s in
    /// the music looks the same.
    func logDropouts(_ m: DSPEngine.Meters, of engine: DSPEngine) {
        let id = ObjectIdentifier(engine)
        let seen = gapsSeen?.engine == id ? gapsSeen!.count : 0
        if m.gaps != seen {
            gapsSeen = (id, m.gaps)
            if m.gaps > seen { dropouts.append(m.gapMs) }
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard !dropouts.isEmpty, now - dropoutsLogged > 5 else { return }
        dropoutsLogged = now
        let s = AVAudioSession.sharedInstance()
        ConnectionLog.add("dropout: silent for \(dropouts.map { "\(Int($0))" }.joined(separator: ", ")) ms, "
            + "buffer now \(Int(m.targetMs)) ms, I/O \(Int((s.ioBufferDuration * 1000).rounded())) ms at \(Int(s.sampleRate)) Hz, "
            + (UIApplication.shared.applicationState == .background ? "in the background" : "in front"))
        dropouts = []
    }

    private func refreshRoute() {
        let outs = AVAudioSession.sharedInstance().currentRoute.outputs
        let name = outs.map(\.portName).joined(separator: ", ")
        let uid = outs.map(\.uid).joined(separator: "+")
        if localRouteName != (name.isEmpty ? "—" : name) { localRouteName = name.isEmpty ? "—" : name }
        localRouteUID = uid
        localRouteKind = OutputKind(outs.first?.portType)
        routeIsCarPlay = outs.contains { $0.portType == .carAudio }
        publishRoute()

        // If our own output points at the virtual device the audio would loop forever.
        // The virtual device reports transport RemoteStreaming (shows as AirPlay), so match by name.
        let loop = outs.contains { $0.portName.localizedCaseInsensitiveContains("Audiomaxxer") }
        if !loop, let port = outs.first?.portType {
            if port == .builtInSpeaker || port == .builtInReceiver {
                // Left to itself iOS would play on a connected device: there is none.
                if !speakerForced, externalDevice != nil { externalDevice = nil }
            } else {
                let d = LocalDevice(name: name, uid: uid, kind: localRouteKind)
                if externalDevice != d { externalDevice = d }
            }
        }
        if loopback != loop {
            loopback = loop
            dsp?.setMuted(loop)
            log.notice("loopback \(loop) route=\(name, privacy: .public)")
            ConnectionLog.add(loop ? "our own output went onto Audiomaxxer (muted)" : "our own output is off Audiomaxxer")
            if loop { leaveLoop() }
        }
    }

    // MARK: - Release

    /// "Play without Audiomaxxer": asks the extension to end its session, so iOS goes back to the
    /// normal output (the app's own route picker can't: it shows our own output as selected).
    func release() {
        stopAirPlay()
        let sent = MDPLinkReceiver.shared.sendRelease()
        log.notice("release requested, sent=\(sent)")
        ConnectionLog.add("Play without Audiomaxxer\(sent ? "" : ": the extension had already gone")")
        guard sent else { return }
        releasing = true
        // The extension normally goes within 0.3 s; don't leave "Switching…" up if it doesn't.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            self?.releasing = false
        }
    }

    // MARK: - Change Output

    /// Our output to the iPhone's speaker, though headphones or a Bluetooth device are connected.
    /// Audiomaxxer stays the system output.
    func playOnSpeaker() {
        stopAirPlay()
        guard localRouteKind != .speaker || speakerForced else { return }
        speakerForced = true
        overrideOutput(toSpeaker: true)
        log.notice("change output: speaker")
    }

    /// Our output back to the connected device (`externalDevice`), where iOS puts it by itself.
    func playOnDevice() {
        stopAirPlay()
        guard speakerForced else { return }
        speakerForced = false
        overrideOutput(toSpeaker: false)
        log.notice("change output: \(self.externalDevice?.name ?? "device", privacy: .public)")
    }

    private func overrideOutput(toSpeaker: Bool) {
        let s = AVAudioSession.sharedInstance()
        // Only .playAndRecord can (not CarPlay's .playback fallback).
        guard s.category == .playAndRecord else { return }
        do {
            try s.overrideOutputAudioPort(toSpeaker ? .speaker : .none)
        } catch {
            log.error("output override \(toSpeaker) failed \((error as NSError).code)")
        }
    }

    /// iOS drops the speaker override at every route change.
    private func keepSpeaker(after reason: AVAudioSession.RouteChangeReason) {
        switch reason {
        case .newDeviceAvailable:
            // Headphones plugged in or Bluetooth connected: they get the sound, as everywhere in iOS.
            speakerForced = false
            overrideOutput(toSpeaker: false)
            log.notice("change output: new device, speaker no longer held")
        case .oldDeviceUnavailable:
            // The device went: nothing left to hold the speaker against.
            speakerForced = false
            externalDevice = nil
            overrideOutput(toSpeaker: false)
            log.notice("change output: device gone")
        default:
            let outs = AVAudioSession.sharedInstance().currentRoute.outputs
            let loop = outs.contains { $0.portName.localizedCaseInsensitiveContains("Audiomaxxer") }
            if let first = outs.first, first.portType != .builtInSpeaker, !loop {
                overrideOutput(toSpeaker: true)
            }
        }
    }

    // MARK: - AirPlay

    private func publishRoute() {
        let name: String, uid: String, kind: OutputKind
        if let a = airPlay, a.connected {
            name = a.name
            uid = "airplay:\(a.id)"
            kind = .airPlay
        } else {
            // Screenshots: the speaker's English name, whatever the phone's language.
            name = Demo.on && localRouteKind == .speaker ? "iPhone Speaker" : localRouteName
            uid = localRouteUID
            kind = localRouteKind
        }
        if routeKind != kind { routeKind = kind }
        if routeName != name { routeName = name }
        if routeUID != uid { routeUID = uid }
    }

    /// Streams the processed sound to `receiver` instead of the local output. The local engine
    /// keeps running (silent) and takes over again on `stopAirPlay`.
    func startAirPlay(_ receiver: AirPlayBrowser.Receiver) {
        stopAirPlay()
        let s = RAOPSession(endpoint: receiver.endpoint, name: receiver.name)
        raop = s
        airPlay = AirPlayTarget(id: receiver.id, name: receiver.name)
        showAirPlayMessage(nil)
        s.onEnded = { [weak self, weak s] error in
            Task { @MainActor in
                guard let self, let s, self.raop === s else { return }
                let why = error?.localizedDescription ?? "the receiver closed it"
                self.stopAirPlay(message: "AirPlay ended: \(why)")
            }
        }
        log.notice("AirPlay to \(receiver.name, privacy: .public)")
        Task { @MainActor [weak self] in
            do {
                try await s.connect()
                guard let self, self.raop === s else { s.stop(); return }
                guard let d = DSPEngine(inputRate: 48000, outputRate: Double(RAOPSession.sampleRate)) else {
                    throw RAOPSession.Failure.bad("could not create the DSP engine")
                }
                d.setSource(pull: MDPLinkPull, available: MDPLinkAvailable, discard: MDPLinkDiscard)
                // Parameters first, then hand the link over: the local block stops pulling at
                // once; the sender starts 20 ms later (local render cycles are ~5 ms).
                self.airPlayDSP = d
                self.dsp = d
                self.onEngine?(d)
                self.gate.airPlay.store(true, ordering: .sequentiallyConsistent)
                s.startStreaming(delay: 0.02) { l, r, n in amx_render(d.pointer, l, r, UInt32(n)) }
                self.airPlay?.connected = true
                self.extensionGoneSince = nil
                self.publishRoute()
                self.log.notice("AirPlay streaming to \(receiver.name, privacy: .public)")
                if let host = s.remoteHost { self.takeVolumeButtons(host: host, session: s) }
            } catch {
                guard let self, self.raop === s else { return }
                self.log.error("AirPlay failed: \(error.localizedDescription, privacy: .public)")
                self.stopAirPlay(message: "AirPlay: \(error.localizedDescription)")
            }
        }
    }

    /// Back to the local output.
    func stopAirPlay(message: String? = nil) {
        guard let s = raop else { return }
        raop = nil
        volumeButtons.deactivate()
        receiverVolume = nil
        volumeMessage = nil
        s.stop()   // returns once the sender no longer pulls from the link
        gate.airPlay.store(false, ordering: .sequentiallyConsistent)
        if airPlayDSP != nil {
            airPlayDSP = nil
            dsp = localDSP
            if let l = localDSP { onEngine?(l) }
        }
        airPlay = nil
        extensionGoneSince = nil
        publishRoute()
        if let message { showAirPlayMessage(message) }
        log.notice("AirPlay stopped")
    }

    /// The volume buttons turn the receiver's volume, if it can be read and set (ReceiverVolume).
    private func takeVolumeButtons(host: String, session s: RAOPSession) {
        Task { @MainActor [weak self] in
            let rv = await ReceiverVolume.probe(host: host)
            guard let self, self.raop === s else { return }
            guard let rv else {
                self.log.notice("receiver volume: no control at \(host, privacy: .public)")
                return
            }
            rv.onChange = { [weak self] text in self?.showVolume(text) }
            self.receiverVolume = rv
            self.volumeButtons.onStep = { [weak rv] steps in rv?.step(steps) }
            self.volumeButtons.activate()
        }
    }

    private func showVolume(_ text: String) {
        volumeMessageTask?.cancel()
        volumeMessage = text
        volumeMessageTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.volumeMessage = nil
        }
    }

    private func showAirPlayMessage(_ m: String?) {
        messageTask?.cancel()
        airPlayMessage = m
        guard m != nil else { return }
        messageTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.airPlayMessage = nil
        }
    }

    // MARK: - CarPlay

    /// The route as CarPlayAudio sees it; nil while the session has no output (mid-change).
    private func carPlayRoute() -> CarPlayAudio.Route? {
        let s = AVAudioSession.sharedInstance()
        let r = s.currentRoute
        guard !r.outputs.isEmpty else { return nil }
        let carPlayOut = r.outputs.contains { $0.portType == .carAudio }
        let iPhoneOut = r.outputs.contains { $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver }
        return CarPlayAudio.Route(carPlay: carPlayOut,
                                  carMicInput: r.inputs.contains { $0.portType == .carAudio },
                                  // Only asked for when it matters: the sound has left CarPlay.
                                  carAvailable: !carPlayOut && carPlay.connected
                                      && s.availableInputs?.contains { $0.portType == .carAudio } == true,
                                  otherDevice: !carPlayOut && !iPhoneOut,
                                  sampleRate: s.sampleRate,
                                  outputChannels: s.outputNumberOfChannels)
    }

    /// Tells CarPlayAudio where the sound is now, and logs what it decides.
    private func followCarPlay() {
        guard let route = carPlayRoute() else { return }
        if let line = carPlay.update(route: route, sessionMode: sessionMode, loopback: loopback,
                                     speakerHeld: speakerForced, now: ProcessInfo.processInfo.systemUptime) {
            log.notice("\(line, privacy: .public)")
            ConnectionLog.add(line)
        }
    }

    /// Restarts the session when CarPlay needs another mode than the one it was set up in. Off
    /// CarPlay with the session set up normally (every other output) it changes nothing.
    /// true if it restarted.
    @discardableResult
    private func checkCarPlay() -> Bool {
        guard running else { return false }
        followCarPlay()
        // Our output is on Audiomaxxer itself: leaveLoop restarts the session.
        guard !loopback else { return false }
        // Not right after a start: the route is still settling (the next check catches up).
        guard carPlay.mode != sessionMode,
              ProcessInfo.processInfo.systemUptime - lastStartAttempt > 1 else { return false }
        start()
        return true
    }

    /// Whether Audiomaxxer is chosen on CarPlay, where iOS sends it no sound; `receiving`: sound
    /// arrives from the extension. Called ~10×/s. Only looks; changes nothing.
    func checkCarBypass(receiving: Bool) {
        // During a call or Siri our audio is interrupted, and the music has stopped anyway.
        let chosen = extensionConnected && !releasing && !loopback && !interrupted
        if let line = carBypass.update(chosen: chosen, receiving: receiving, onCar: routeIsCarPlay,
                                       now: ProcessInfo.processInfo.systemUptime) {
            log.notice("\(line, privacy: .public)")
            ConnectionLog.add("\(line) (our output: \(localRouteName), \(carPlayRoute().map(CarPlayAudio.describe) ?? "no route"), \(sessionMode))")
        }
        if silentOnCarPlay != carBypass.on { silentOnCarPlay = carBypass.on }
    }

    /// Makes the iPhone's own mic the input (CarPlay only), so the car's isn't used. Set every
    /// time, not only when the preferred input differs: iOS can move the real input while the
    /// preference stays (EffectDeck's pinInputToBuiltInMic).
    @discardableResult
    private func pinInputToBuiltInMic(_ s: AVAudioSession) -> Bool {
        guard let mic = s.availableInputs?.first(where: { $0.portType == .builtInMic }) else { return false }
        do {
            try s.setPreferredInput(mic)
            return true
        } catch {
            log.notice("iPhone mic not made the input \((error as NSError).code)")
            return false
        }
    }

    // MARK: - Leaving the loop

    private var leavingLoop = false

    /// Our output was dragged onto the Audiomaxxer device (the in-app route picker links the
    /// session to the shared output). Once the picker is off screen, restarting the session may
    /// put our output back on the local route: try a few times.
    private func leaveLoop() {
        guard !leavingLoop else { return }
        leavingLoop = true
        Task { @MainActor [weak self] in
            for attempt in 1...3 {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                guard self.loopback else {
                    self.log.notice("loop left after \(attempt - 1) restart(s), route=\(self.routeName, privacy: .public)")
                    self.leavingLoop = false
                    return
                }
                self.log.notice("routed into ourselves, restarting the session (try \(attempt))")
                self.stopEngine()
                do { try AVAudioSession.sharedInstance().setActive(false) } catch {
                    self.log.error("deactivate failed \((error as NSError).code)")
                }
                self.start()
            }
            guard let self else { return }
            if self.loopback { self.log.error("still routed into ourselves after 3 restarts") }
            self.leavingLoop = false
        }
    }
}
