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

import AVFoundation
import DSPKit
import os

@MainActor
final class AudioIO: ObservableObject {

    static let shared = AudioIO()

    private let log = Logger(subsystem: "com.hreinsson.SoundMaXXer", category: "audio")

    private var avEngine = AVAudioEngine()
    private var node: AVAudioSourceNode?
    private(set) var dsp: DSPEngine?

    /// Called whenever a new DSP engine is created (new sample rate): push parameters to it.
    var onEngine: ((DSPEngine) -> Void)?

    @Published private(set) var running = false
    @Published private(set) var listening = false
    @Published private(set) var extensionConnected = false
    @Published private(set) var sampleRate: Double = 48000
    @Published private(set) var status = "Starting"
    @Published private(set) var routeName = "—"
    @Published private(set) var routeUID = ""
    /// Our own output is going into the virtual device (would feed back): muted.
    @Published private(set) var loopback = false
    @Published private(set) var outputVolume: Float = 0

    private var interrupted = false
    private var lastStartAttempt: TimeInterval = 0
    private var observers: [NSObjectProtocol] = []
    private var volumeKVO: NSKeyValueObservation?

    private init() {
        if !MDPLinkReceiver.shared.start() { status = "Cannot open the local listening socket" }
        observeSession()
    }

    // MARK: - Session events

    private func observeSession() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.routeChanged() }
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
        volumeKVO = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.initial, .new]) { _, change in
            let v = change.newValue ?? 0
            Task { @MainActor in AudioIO.shared.outputVolume = v }
        }
    }

    private func handleInterruption(raw: UInt) {
        guard let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            interrupted = true
            stopEngine()
            status = "Interrupted (call or another app took audio)"
        case .ended:
            interrupted = false
            start()
        @unknown default:
            interrupted = false
        }
    }

    private func handleMediaServicesReset() {
        log.notice("media services were reset")
        stopEngine()
        avEngine = AVAudioEngine()
        interrupted = false
        lastStartAttempt = 0
        start()
    }

    private func routeChanged() {
        refreshRoute()
        // A new output may run at another rate (USB DAC at 44.1/96 kHz…): rebuild the engine.
        let sr = AVAudioSession.sharedInstance().sampleRate
        if running, sr > 0, let d = dsp, abs(d.outputRate - sr) > 1 {
            log.notice("sample rate \(d.outputRate) -> \(sr), restarting")
            start()
        }
    }

    // MARK: - Start / stop

    /// Runs continuously (silence while nothing is routed to us) so the app, and with it the
    /// listening socket, stays alive in the background.
    func start() {
        lastStartAttempt = ProcessInfo.processInfo.systemUptime
        stopEngine()

        if !MDPLinkReceiver.shared.listening, !MDPLinkReceiver.shared.start() {
            status = "Cannot open the local listening socket"
            return
        }

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.defaultToSpeaker, .mixWithOthers, .allowBluetoothA2DP])
            try session.setPreferredSampleRate(48000)
            try session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true)
        } catch {
            let ns = error as NSError
            status = "Audio session failed: \(ns.domain) \(ns.code)"
            log.error("session failed \(ns.domain, privacy: .public) \(ns.code)")
            return
        }

        let sr = session.sampleRate > 0 ? session.sampleRate : 48000
        guard let d = DSPEngine(inputRate: 48000, outputRate: sr) else {
            status = "Could not create the DSP engine"
            return
        }
        d.setSource(pull: MDPLinkPull, available: MDPLinkAvailable, discard: MDPLinkDiscard)
        d.setMuted(loopback)
        dsp = d
        onEngine?(d)

        let p = d.pointer
        let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
        let src = AVAudioSourceNode(format: fmt) { _, _, frameCount, ablPtr -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(ablPtr)
            if abl.count >= 2,
               let l = abl[0].mData?.assumingMemoryBound(to: Float.self),
               let r = abl[1].mData?.assumingMemoryBound(to: Float.self) {
                smx_render(p, l, r, frameCount)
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
            let ns = error as NSError
            status = "Audio engine failed: \(ns.domain) \(ns.code)"
            return
        }
        running = true
        sampleRate = sr
        status = "Ready"
        refreshRoute()
        log.notice("started sr=\(sr) route=\(self.routeName, privacy: .public)")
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
        let link = MDPLinkReceiver.shared
        if listening != link.listening { listening = link.listening }
        if extensionConnected != link.hasPeer {
            extensionConnected = link.hasPeer
            log.notice("extension \(link.hasPeer ? "connected" : "disconnected", privacy: .public)")
        }
        let alive = running && avEngine.isRunning
        if !alive && !interrupted && ProcessInfo.processInfo.systemUptime - lastStartAttempt > 2 {
            start()
        }
    }

    private func refreshRoute() {
        let outs = AVAudioSession.sharedInstance().currentRoute.outputs
        let name = outs.map(\.portName).joined(separator: ", ")
        let uid = outs.map(\.uid).joined(separator: "+")
        if routeName != (name.isEmpty ? "—" : name) { routeName = name.isEmpty ? "—" : name }
        if routeUID != uid { routeUID = uid }

        // If our own output points at the virtual device the audio would loop forever.
        // The virtual device reports transport RemoteStreaming (shows as AirPlay), so match by name.
        let loop = outs.contains { $0.portName.localizedCaseInsensitiveContains("SoundMaXXer") }
        if loopback != loop {
            loopback = loop
            dsp?.setMuted(loop)
        }
    }
}
