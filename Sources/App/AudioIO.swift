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
//  Choosing Audiomaxxer as the output (2026-12-14): it often took several tries. The fixes:
//  - The extension reports where it is (chosen, delivering, ended; LocalLink.h), so the status
//    line shows "Connecting…" and can tell a choice that iOS dropped at once ("Unable to
//    Connect": a video app, or a race inside iOS that failed 3 tries in 20 in EffectDeck's
//    measurements, .reference/effectdeck/docs/notes/mde-routing-answer.md) from the user's
//    own switch.
//  - After any choice the extension process ends 2 s later, and a choice before then reaches
//    that process and fails too (MDPDriver.m: one activation per process). Quick retries after
//    an "Unable to Connect" landed there. The app now waits for the old process to end
//    (`coolingDown`) before its picker opens, and opens it once more by itself after a failed
//    choice made in it.
//  - The audio restarts by itself after interruptions (also when iOS never says they ended),
//    engine stops and media services resets, and when the app comes to the front.
//  - The listening socket is rebuilt if iOS broke it while the app was suspended (LocalLink.m):
//    before, the extension then couldn't reach the app until the app was restarted.
//  ConnectionLog keeps a record of all this on the phone.
//
//  CarPlay (2026-12-14): .playAndRecord took the car's mic, and the car then played our sound on
//  its call channel (mono, narrowband). On CarPlay only, the input is pinned to the iPhone's mic,
//  and if the sound still comes at call quality the session falls back to .playback
//  (CarPlayAudio.swift). Every other output keeps the session exactly as before (mode .normal).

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
    /// The phone's own output (speaker, headphones…), AirPlay or not.
    @Published private(set) var localRouteName = "—"
    private var localRouteUID = ""
    /// Our own output is going into the virtual device (would feed back): muted.
    @Published private(set) var loopback = false
    @Published private(set) var outputVolume: Float = 0
    /// "Play without Audiomaxxer" was tapped and the extension hasn't gone yet (it goes at once).
    @Published private(set) var releasing = false

    // Audio
    /// A call or another app took the audio; the engine starts again as soon as it can.
    @Published private(set) var interrupted = false
    /// Why the audio didn't start, while it doesn't (it is retried every few seconds).
    @Published private(set) var audioProblem: String?
    /// Restarting our session to get our output off the Audiomaxxer device (leaveLoop).
    @Published private(set) var fixingLoop = false

    // Choosing Audiomaxxer as the output (ConnectionTracker follows it; these mirror it for views)
    typealias Connection = ConnectionTracker.Connection
    typealias Failure = ConnectionTracker.Failure
    private var tracker = ConnectionTracker()
    @Published private(set) var connection: Connection = .notChosen
    /// The last choice of Audiomaxxer didn't hold: iOS dropped it right after it was chosen.
    @Published private(set) var failure: Failure?
    /// The last extension process is still ending: choosing Audiomaxxer now would reach it and
    /// fail. A tap on the status line waits for it (`queuePicker`).
    @Published private(set) var coolingDown = false

    /// The app's own output picker (over the status line) is open.
    @Published private(set) var pickerPresented = false
    private var pickerClosedAt: TimeInterval = -.infinity
    /// Open the picker as soon as it can open: a tap during the cooldown, or the automatic retry.
    @Published private(set) var pickerQueued = false
    private var pickerQueuedAt: TimeInterval = 0
    /// The picker over the status line, while it is mounted (SystemRoutePicker).
    weak var pickerView: FilledRoutePickerView?

    private var eventBuffer = [MDPLinkEvent](repeating: MDPLinkEvent(), count: 64)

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

    private var lastStartAttempt: TimeInterval = 0
    private var observers: [NSObjectProtocol] = []
    private var volumeKVO: NSKeyValueObservation?

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private init() {
        ConnectionLog.add("app started")
        if !MDPLinkReceiver.shared.start() {
            ConnectionLog.add("listening socket can't be opened yet; retrying")
        }
        observeSession()
        #if DEBUG
        // To try the picker on a device: `devicectl device process launch … -- -openRoutePicker`.
        if ProcessInfo.processInfo.arguments.contains("-openRoutePicker") { queuePicker("launch argument") }
        #endif
    }

    // MARK: - Session events

    private func observeSession() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification,
                                        object: nil, queue: .main) { [weak self] note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            Task { @MainActor in self?.routeChanged(reason: reason) }
        })
        // Deprecated in iOS 27 for the two notifications below, but still sent; both are handled
        // and the handling doesn't mind doubles.
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification,
                                        object: nil, queue: .main) { [weak self] note in
            // No default: rawValue 0 is .began.
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
            Task { @MainActor in self?.handleInterruption(raw: raw) }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.didBecomeInactiveNotification,
                                        object: nil, queue: .main) { [weak self] note in
            let ctx = note.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext
            let bySystem = ctx?.source == .system
            let byOtherApp = ctx?.interruptionContext != nil
            Task { @MainActor in self?.sessionDeactivated(bySystem: bySystem, byOtherApp: byOtherApp) }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.resumptionRecommendationNotification,
                                        object: nil, queue: .main) { [weak self] note in
            let ctx = note.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext
            let resume = ctx?.recommendation == .shouldResume
            Task { @MainActor in self?.resumptionRecommended(resume) }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleMediaServicesReset() }
        })
        // The engine stops itself when the hardware's format changes under it.
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange,
                                        object: nil, queue: .main) { [weak self] note in
            let engine = (note.object as? AVAudioEngine).map { ObjectIdentifier($0) }
            Task { @MainActor in self?.engineConfigurationChanged(engine) }
        })
        observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.appBecameActive() }
        })
        observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.appEnteredBackground() }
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
            interruptionBegan()
        case .ended:
            ConnectionLog.add("interruption ended")
            start()
        @unknown default:
            break
        }
    }

    private func interruptionBegan() {
        if !interrupted { interrupted = true }
        stopEngine()
        status = "Interrupted (call or another app took audio)"
    }

    /// iOS 27: the session went inactive. By the system with an interruption context: a call,
    /// Siri, an alarm… Only marked here (retries slow down, the status says so); the engine is
    /// stopped by the interruption notification above, so a deactivation that leaves it running
    /// doesn't silence it. Our own setActive(false) (leaveLoop) comes here too.
    private func sessionDeactivated(bySystem: Bool, byOtherApp: Bool) {
        ConnectionLog.add("session deactivated by \(bySystem ? "the system" : "the app")\(byOtherApp ? " (interruption)" : "")")
        if bySystem && byOtherApp && !interrupted { interrupted = true }
    }

    /// iOS 27: the interruption is over. Audiomaxxer resumes either way: it mixes with others
    /// and has to keep running for the extension.
    private func resumptionRecommended(_ resume: Bool) {
        ConnectionLog.add("resumption recommended: \(resume ? "resume" : "don't resume")")
        if !(running && avEngine.isRunning) { start() }
    }

    private func handleMediaServicesReset() {
        log.notice("media services were reset")
        ConnectionLog.add("media services were reset")
        stopEngine()
        avEngine = AVAudioEngine()
        interrupted = false
        lastStartAttempt = 0
        MDPLinkReceiver.shared.checkListener()
        start()
    }

    private func engineConfigurationChanged(_ engine: ObjectIdentifier?) {
        guard engine == nil || engine == ObjectIdentifier(avEngine) else { return }
        ConnectionLog.add("engine configuration changed, engine running=\(avEngine.isRunning)")
        // Restart now rather than at the next check (up to 2 s of silence).
        if running && !avEngine.isRunning && now - lastStartAttempt > 0.5 { start() }
    }

    private func appBecameActive() {
        // iOS makes the app inactive while its output picker is open: active again, it's closed
        // (in case the picker's delegate didn't say so, e.g. it was taken off screen meanwhile).
        if pickerPresented { pickerDidDismiss() }
        // A suspended app's sockets are broken (LocalLink.m): check now, don't wait for the probe.
        MDPLinkReceiver.shared.checkListener()
        if !(running && avEngine.isRunning) {
            ConnectionLog.add("back in front with the audio stopped: starting it")
            start()
        }
        if loopback && !fixingLoop { leaveLoop() }
    }

    private func appEnteredBackground() {
        // Don't pop the picker up later, out of the blue.
        if pickerQueued { pickerQueued = false }
        if failure?.retrying == true { stopRetrying() }
    }

    private func routeChanged(reason: UInt) {
        refreshRoute()
        ConnectionLog.add("route changed (reason \(reason)): \(localRouteName)")
        // CarPlay came or went: set the session up for it. Never on other outputs.
        if checkCarPlay() { return }
        // A new output may run at another rate (USB DAC at 44.1/96 kHz…): rebuild the engine.
        let sr = AVAudioSession.sharedInstance().sampleRate
        if running, sr > 0, let d = dsp, abs(d.outputRate - sr) > 1 {
            log.notice("sample rate \(d.outputRate) -> \(sr), restarting")
            start()
        }
    }

    // MARK: - Start / stop

    /// Runs continuously (silence while nothing is routed to us) so the app, and with it the
    /// listening socket, stays alive in the background. NO if it couldn't start (it is retried).
    @discardableResult
    func start() -> Bool {
        lastStartAttempt = now
        stopEngine()

        // Opens the listening socket if it isn't open. If it can't now, it keeps trying by itself
        // and the audio starts anyway: that keeps the app running so it can.
        if !MDPLinkReceiver.shared.listening, !MDPLinkReceiver.shared.start() {
            log.error("listening socket can't be opened now")
        }

        let session = AVAudioSession.sharedInstance()
        // .normal on every output but CarPlay: the session as it always was.
        let route = carPlayRoute()
        let mode = route.map { carPlay.mode(for: $0) } ?? .normal
        do {
            if mode == .playback {
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            } else {
                try session.setCategory(.playAndRecord, mode: .default,
                                        options: [.defaultToSpeaker, .mixWithOthers, .allowBluetoothA2DP])
            }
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
                ConnectionLog.add("input back to the system's choice")
            }
            try session.setActive(true)
            if mode == .pinnedMic, !pinInputToBuiltInMic(session) {
                ConnectionLog.add("CarPlay: the iPhone mic couldn't be made the input")
            }
        } catch {
            if mode == .playback {
                // Back to the iPhone mic at the next try, rather than no sound at all.
                carPlay.ruleOutPlayback()
                ConnectionLog.add("CarPlay: playback mode couldn't be set up; back to the iPhone mic")
            }
            return startFailed("Audio session failed", error)
        }
        sessionMode = mode
        carPlay.sessionStarted()

        let sr = session.sampleRate > 0 ? session.sampleRate : 48000
        guard let d = DSPEngine(inputRate: 48000, outputRate: sr) else {
            return startFailed("Could not create the DSP engine", nil)
        }
        d.setSource(pull: MDPLinkPull, available: MDPLinkAvailable, discard: MDPLinkDiscard)
        d.setMuted(loopback)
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
            return startFailed("Audio engine failed", error)
        }
        running = true
        sampleRate = sr
        status = "Ready"
        if interrupted { interrupted = false }
        if audioProblem != nil { audioProblem = nil }
        refreshRoute()
        log.notice("started sr=\(sr) route=\(self.routeName, privacy: .public)")
        if mode == .normal {
            ConnectionLog.add("audio started, \(Int(sr)) Hz, \(routeName)")
        } else {
            let now = carPlayRoute().map(CarPlayAudio.describe) ?? "no route yet"
            ConnectionLog.add("audio started, \(Int(sr)) Hz, \(routeName) [\(mode): \(now)]")
        }
        return true
    }

    private func startFailed(_ what: String, _ error: Error?) -> Bool {
        let ns = error as NSError?
        status = ns.map { "\(what): \($0.domain) \($0.code)" } ?? what
        log.error("\(self.status, privacy: .public)")
        // Logged once per problem, not at every retry.
        if audioProblem != what {
            audioProblem = what
            ConnectionLog.add("audio didn't start: \(status)")
        }
        return false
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
        let now = self.now
        let link = MDPLinkReceiver.shared
        drainLinkEvents()
        if listening != link.listening { listening = link.listening }
        if extensionConnected != link.hasPeer {
            extensionConnected = link.hasPeer
            if !link.hasPeer { releasing = false }
            log.notice("extension \(link.hasPeer ? "connected" : "disconnected", privacy: .public)")
        }
        updateConnection(now: now)
        // Audiomaxxer no longer the output: let the receiver go after a moment, or it stays on
        // its AirPlay input playing silence.
        if airPlay != nil {
            if link.hasPeer {
                extensionGoneSince = nil
            } else if let t = extensionGoneSince {
                if now - t > 3 { stopAirPlay() }
            } else {
                extensionGoneSince = now
            }
        }
        // The engine stopped (an interruption, a configuration change, a failed start): start it
        // again. During an interruption only every 5 s: iOS may never say it ended.
        let alive = running && avEngine.isRunning
        if alive {
            if interrupted { interrupted = false }
        } else if now - lastStartAttempt > (interrupted ? 5 : 2) {
            start()
        }
        // On CarPlay only: its fallback, and changes that came too soon after a start.
        if routeIsCarPlay || sessionMode != .normal { checkCarPlay() }
        openQueuedPicker(now: now)
    }

    private func refreshRoute() {
        let outs = AVAudioSession.sharedInstance().currentRoute.outputs
        let name = outs.map(\.portName).joined(separator: ", ")
        let uid = outs.map(\.uid).joined(separator: "+")
        if localRouteName != (name.isEmpty ? "—" : name) { localRouteName = name.isEmpty ? "—" : name }
        localRouteUID = uid
        routeIsCarPlay = outs.contains { $0.portType == .carAudio }
        publishRoute()

        // If our own output points at the virtual device the audio would loop forever.
        // The virtual device reports transport RemoteStreaming (shows as AirPlay), so match by name.
        let loop = outs.contains { $0.portName.localizedCaseInsensitiveContains("Audiomaxxer") }
        if loopback != loop {
            loopback = loop
            dsp?.setMuted(loop)
            log.notice("loopback \(loop) route=\(name, privacy: .public)")
            ConnectionLog.add(loop ? "our own output went onto Audiomaxxer (muted)" : "our own output is off Audiomaxxer")
            if loop { leaveLoop() }
        }
    }

    // MARK: - The extension's reports (ConnectionTracker decides; this applies it)

    private var trackerContext: ConnectionTracker.Context {
        ConnectionTracker.Context(pickerPresented: pickerPresented, pickerClosedAt: pickerClosedAt,
                                  inBackground: UIApplication.shared.applicationState == .background)
    }

    private func drainLinkEvents() {
        let n = eventBuffer.withUnsafeMutableBufferPointer { buf in
            MDPLinkReceiver.shared.drainEvents(buf.baseAddress!, max: buf.count)
        }
        for i in 0..<n { apply(tracker.handle(eventBuffer[i], trackerContext)) }
    }

    private func apply(_ effects: [ConnectionTracker.Effect]) {
        for e in effects {
            switch e {
            case .log(let line): ConnectionLog.add(line)
            case .retry: queuePicker("automatic retry")
            }
        }
    }

    private func updateConnection(now: TimeInterval) {
        apply(tracker.update(now: now, hasPeer: MDPLinkReceiver.shared.hasPeer))
        publishTracker(now: now)
    }

    private func publishTracker(now: TimeInterval) {
        if connection != tracker.connection { connection = tracker.connection }
        if failure != tracker.failure { failure = tracker.failure }
        let cooling = tracker.coolingDown(at: now)
        if coolingDown != cooling {
            coolingDown = cooling
            if !cooling { ConnectionLog.add("ready for the next choice") }
        }
    }

    private func stopRetrying() {
        tracker.stopRetrying()
        publishTracker(now: now)
    }

    // MARK: - The app's output picker

    /// Opens the picker over the status line as soon as it can: at the next check if it is up,
    /// else once the last extension process has ended.
    func queuePicker(_ why: String) {
        pickerQueued = true
        pickerQueuedAt = now
        ConnectionLog.add("picker requested (\(why))")
    }

    func pickerWillPresent() {
        if !pickerPresented { pickerPresented = true }
        if pickerQueued { pickerQueued = false }
        ConnectionLog.add("picker opened")
    }

    func pickerDidDismiss() {
        guard pickerPresented else { return }
        pickerPresented = false
        pickerClosedAt = now
        ConnectionLog.add("picker closed")
    }

    private func openQueuedPicker(now: TimeInterval) {
        guard pickerQueued else { return }
        if now - pickerQueuedAt > 15 {
            pickerQueued = false
            if failure?.retrying == true { stopRetrying() }
            ConnectionLog.add("picker request dropped: it couldn't open in time")
            return
        }
        guard running, !loopback, !extensionConnected, !coolingDown, !pickerPresented,
              UIApplication.shared.applicationState == .active,
              let p = pickerView, p.window != nil else { return }
        pickerQueued = false
        if failure?.retrying == true { stopRetrying() }
        ConnectionLog.add("opening the picker: \(p.present())")
    }

    // MARK: - Release

    /// "Play without Audiomaxxer": asks the extension to end its session, so iOS goes back to the
    /// normal output (the app's own route picker can't: it shows our own output as selected).
    func release() {
        stopAirPlay()
        let sent = MDPLinkReceiver.shared.sendRelease()
        log.notice("release requested, sent=\(sent)")
        ConnectionLog.add("release requested (sent: \(sent))")
        guard sent else { return }
        tracker.released()
        releasing = true
        // The extension goes at once; don't leave "Switching…" up if it doesn't.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            self?.releasing = false
        }
    }

    // MARK: - AirPlay

    private func publishRoute() {
        let name: String, uid: String
        if let a = airPlay, a.connected {
            name = a.name
            uid = "airplay:\(a.id)"
        } else {
            name = localRouteName
            uid = localRouteUID
        }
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
        return CarPlayAudio.Route(carPlay: r.outputs.contains { $0.portType == .carAudio },
                                  carMicInput: r.inputs.contains { $0.portType == .carAudio },
                                  sampleRate: s.sampleRate,
                                  outputChannels: s.outputNumberOfChannels)
    }

    /// Restarts the session when the route needs another CarPlay mode than the one it was set up
    /// in. Off CarPlay with the session set up normally (every other output) it changes nothing.
    /// true if it restarted.
    @discardableResult
    private func checkCarPlay() -> Bool {
        guard running, let route = carPlayRoute() else { return false }
        if let line = carPlay.update(route: route, sessionMode: sessionMode, loopback: loopback, now: now) {
            log.notice("\(line, privacy: .public)")
            ConnectionLog.add(line)
        }
        // Our output is on Audiomaxxer itself: leaveLoop restarts the session.
        guard !loopback else { return false }
        let want = carPlay.mode(for: route)
        // Not right after a start: the route is still settling (the next check catches up).
        guard want != sessionMode, now - lastStartAttempt > 1 else { return false }
        log.notice("audio session \(self.sessionMode.description, privacy: .public) -> \(want.description, privacy: .public)")
        ConnectionLog.add("audio session: \(sessionMode) -> \(want)")
        start()
        return true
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

    /// Our output was dragged onto the Audiomaxxer device (the in-app route picker links the
    /// session to the shared output). Once the picker is off screen, restarting the session may
    /// put our output back on the local route: try a few times. Not more: churning the session
    /// can break Audiomaxxer's own session (EffectDeck's RouteEscape.swift stops at 3 too).
    /// Tried again when the app comes back to the front.
    private func leaveLoop() {
        guard !fixingLoop else { return }
        fixingLoop = true
        Task { @MainActor [weak self] in
            for attempt in 1...3 {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                guard self.loopback else {
                    self.log.notice("loop left after \(attempt - 1) restart(s), route=\(self.routeName, privacy: .public)")
                    self.fixingLoop = false
                    return
                }
                self.log.notice("routed into ourselves, restarting the session (try \(attempt))")
                ConnectionLog.add("restarting the session to get our output off Audiomaxxer (try \(attempt))")
                self.stopEngine()
                do { try AVAudioSession.sharedInstance().setActive(false) } catch {
                    self.log.error("deactivate failed \((error as NSError).code)")
                }
                self.start()
            }
            guard let self else { return }
            if self.loopback {
                self.log.error("still routed into ourselves after 3 restarts")
                ConnectionLog.add("our output is still on Audiomaxxer after 3 restarts")
            }
            self.fixingLoop = false
        }
    }
}
