//  ReceiverVolume.swift
//  The phone's volume buttons turn the AirPlay receiver's volume (2026-12-13).
//
//  AirPlay's own volume message only sets a level and can't read one back, so the first press
//  would jump from wherever the receiver is. Denon and Marantz receivers answer their remote app's
//  HTTP commands instead (tested on the user's AVR-2113): MasterVolume from the status XML, set
//  with "MV<absolute 0–98>". So each press steps from the receiver's real volume. Receivers
//  without it keep their own volume (none is sent).
//
//  The buttons: while Audiomaxxer is the output, they move our own (silent, while AirPlaying)
//  output's volume, which AudioIO observes. VolumeButtons turns each change into steps and puts
//  the phone's volume back in the middle, so there is always room both ways; the phone's volume
//  from before comes back when AirPlay stops.

import AVFoundation
import MediaPlayer
import UIKit
import os

@MainActor
final class ReceiverVolume {
    /// Never above this from the phone (dB, relative to the receiver's reference level).
    static let maxDB = -10.0
    static let stepDB = 1.0

    private let host: String
    private let absoluteDisplay: Bool
    private var db: Double
    private var synced: TimeInterval
    private var pendingSteps = 0
    private var working = false
    private let log = Logger(subsystem: "com.hreinsson.Audiomaxxer2", category: "airplay")

    /// Called with the new level's text ("Volume 40.5", as the receiver shows it) after each change.
    var onChange: ((String) -> Void)?

    private init(host: String, db: Double, absoluteDisplay: Bool) {
        self.host = host
        self.db = db
        self.absoluteDisplay = absoluteDisplay
        synced = ProcessInfo.processInfo.systemUptime
    }

    /// A control for the receiver at `host`, or nil if it doesn't answer like a Denon/Marantz.
    static func probe(host: String) async -> ReceiverVolume? {
        guard let s = await status(host: host) else { return nil }
        return ReceiverVolume(host: host, db: s.db, absoluteDisplay: s.absolute)
    }

    func step(_ steps: Int) {
        pendingSteps += steps
        guard !working else { return }
        working = true
        Task { await work() }
    }

    private func work() async {
        while pendingSteps != 0 {
            // The remote may have moved it since: start from the receiver's real level.
            if ProcessInfo.processInfo.systemUptime - synced > 3, let s = await Self.status(host: host) {
                db = s.db
            }
            let steps = pendingSteps
            pendingSteps = 0
            let target = min(Self.maxDB, max(-80, ((db + Double(steps) * Self.stepDB) * 2).rounded() / 2))
            db = target
            onChange?(text(target))
            let abs = target + 80
            let arg = abs.truncatingRemainder(dividingBy: 1) != 0
                ? String(format: "%03d", Int((abs * 10).rounded()))
                : String(format: "%02d", Int(abs))
            if await Self.get(host: host, path: "/goform/formiPhoneAppDirect.xml?MV\(arg)") == nil {
                log.error("volume command failed")
            }
            synced = ProcessInfo.processInfo.systemUptime
        }
        working = false
    }

    private func text(_ db: Double) -> String {
        absoluteDisplay ? "Volume " + String(format: db.truncatingRemainder(dividingBy: 1) == 0 ? "%.0f" : "%.1f", db + 80)
                        : String(format: "%.1f dB", db)
    }

    private static func status(host: String) async -> (db: Double, absolute: Bool)? {
        guard let data = await get(host: host, path: "/goform/formMainZone_MainZoneXml.xml"),
              let xml = String(data: data, encoding: .utf8) else { return nil }
        func value(_ tag: String) -> String? {
            guard let r = xml.range(of: "<\(tag)><value>"),
                  let e = xml.range(of: "</value>", range: r.upperBound..<xml.endIndex) else { return nil }
            return xml[r.upperBound..<e.lowerBound].trimmingCharacters(in: .whitespaces)
        }
        guard let v = value("MasterVolume").flatMap(Double.init) else { return nil }
        return (v, value("VolumeDisplay") != "Relative")
    }

    private static func get(host: String, path: String) async -> Data? {
        guard let url = URL(string: "http://\(host)\(path)") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 2)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}

/// Turns presses of the phone's volume buttons into steps while active (see ReceiverVolume).
@MainActor
final class VolumeButtons {
    var onStep: ((Int) -> Void)?

    private var view: MPVolumeView?
    private var restoreTo: Float?
    private var last: Float = 0.5
    /// A level we set ourselves: its change notice is not a press.
    private var expected: Float?
    private let middle: Float = 0.5
    private let log = Logger(subsystem: "com.hreinsson.Audiomaxxer2", category: "airplay")

    var active: Bool { view != nil }

    func activate() {
        guard view == nil else { return }
        let window = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        // In a window, (nearly) invisible: lets us set the phone's volume, and keeps iOS's volume
        // banner (which would show the phone's own, meaningless level) away while in front.
        let v = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
        v.alpha = 0.01
        v.isUserInteractionEnabled = false
        window?.addSubview(v)
        view = v
        restoreTo = AVAudioSession.sharedInstance().outputVolume
        last = restoreTo ?? middle
        // The slider only works once the view is laid out.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            self?.set(self?.middle ?? 0.5)
        }
        log.notice("volume buttons -> receiver (phone volume was \(self.restoreTo ?? -1))")
    }

    func deactivate() {
        guard let v = view else { return }
        if let r = restoreTo { set(r) }
        restoreTo = nil
        expected = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            v.removeFromSuperview()
        }
        view = nil
    }

    /// From AudioIO's observation of the phone's output volume.
    func volumeChanged(to v: Float) {
        guard view != nil else { return }
        defer { last = v }
        if let e = expected, abs(v - e) < 0.01 {
            expected = nil
            return
        }
        let delta = v - last
        guard abs(delta) > 0.001 else { return }
        // iOS moves 1/16 a press; a drag in Control Center can move more at once.
        var steps = Int((delta / 0.0625).rounded())
        if steps == 0 { steps = delta > 0 ? 1 : -1 }
        onStep?(steps)
        // Back to the middle, so the next press has room either way.
        if abs(v - middle) > 0.2 { set(middle) }
    }

    private func set(_ level: Float) {
        guard let slider = view?.subviews.compactMap({ $0 as? UISlider }).first else { return }
        expected = level
        slider.setValue(level, animated: false)
        slider.sendActions(for: .valueChanged)
    }
}
