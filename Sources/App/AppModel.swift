import DSPKit
import Foundation
import os
import SwiftUI

/// Profiles, the automatic preamp, per-output switching and persistence.
@MainActor
final class AppModel: ObservableObject {

    static let shared = AppModel()

    private let log = Logger(subsystem: "com.hreinsson.MobileDSP", category: "model")

    @Published var profiles: [Profile] { didSet { profilesChanged() } }
    @Published var activeID: UUID { didSet { if oldValue != activeID { profilesChanged(); scheduleSave() } } }
    /// Global A/B switch: everything off (flat, unity gain).
    @Published var bypass = false { didSet { push(); scheduleSave() } }

    @Published private(set) var meters: DSPEngine.Meters?
    @Published private(set) var preampDB: Double = 0
    @Published private(set) var curvePeakDB: Double = 0
    /// Limiter was working during the last second.
    @Published private(set) var limiterActive = false

    let io = AudioIO.shared

    private var adaptive: [UUID: AdaptivePreamp] = [:]
    private var lastBands: [EQBand]?
    private var lastRouteUID = ""
    private var timer: Timer?
    private var saveTask: Task<Void, Never>?
    private var limiterHold = 0
    private var ticks = 0

    private struct Saved: Codable {
        var profiles: [Profile]
        var activeID: UUID
        var adaptive: [UUID: AdaptivePreamp]
        var bypass: Bool
    }

    private static var stateURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("state.json")
    }

    private init() {
        if let data = try? Data(contentsOf: Self.stateURL),
           let s = try? JSONDecoder().decode(Saved.self, from: data), !s.profiles.isEmpty {
            profiles = s.profiles
            activeID = s.profiles.contains { $0.id == s.activeID } ? s.activeID : s.profiles[0].id
            adaptive = s.adaptive
            bypass = s.bypass
        } else {
            let p = Profile(name: "Default")
            profiles = [p]
            activeID = p.id
        }
        io.onEngine = { [weak self] _ in self?.lastBands = nil; self?.profilesChanged() }
        io.start()
        profilesChanged()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            Task { @MainActor in AppModel.shared.tick() }
        }
    }

    // MARK: - Active profile

    var active: Profile {
        get { profiles.first { $0.id == activeID } ?? profiles[0] }
        set {
            if let i = profiles.firstIndex(where: { $0.id == newValue.id }) { profiles[i] = newValue }
        }
    }

    var activeBinding: Binding<Profile> {
        Binding(get: { self.active }, set: { self.active = $0 })
    }

    var outputRate: Double { io.dsp?.outputRate ?? io.sampleRate }

    func addProfile(named name: String, copying source: Profile? = nil) {
        var p = source ?? Profile(name: name)
        p.id = UUID()
        p.name = name
        p.pinnedOutputs = []
        for i in p.layers.indices { p.layers[i].id = UUID() }
        profiles.append(p)
        activeID = p.id
    }

    // MARK: - Layers of the active profile

    var canAddLayer: Bool { active.layers.count < Profile.maxLayers }

    /// Adds a layer of `kind` after the others. Returns its id (nil when the profile is full).
    /// Parametric and graphic layers; the AutoEq layer is fixed (one per profile).
    @discardableResult
    func addLayer(_ kind: LayerKind) -> UUID? {
        addLayer(EQLayer(kind: kind, name: active.newLayerName(kind)))
    }

    @discardableResult
    func addLayer(_ layer: EQLayer) -> UUID? {
        guard canAddLayer, layer.kind != .autoEq else { return nil }
        active.layers.append(layer)
        return layer.id
    }

    @discardableResult
    func duplicateLayer(_ id: UUID) -> UUID? {
        guard var l = active.layers.first(where: { $0.id == id }), l.kind != .autoEq else { return nil }
        l.id = UUID()
        for i in l.bands.indices { l.bands[i].id = UUID() }
        l.name += " copy"
        return addLayer(l)
    }

    /// The main parametric EQ and the AutoEq layer stay.
    func removeLayer(_ id: UUID) {
        guard let i = active.layers.firstIndex(where: { $0.id == id }), i > 0,
              active.layers[i].kind != .autoEq else { return }
        active.layers.remove(at: i)
    }

    // MARK: - AutoEq tab

    /// Puts a headphone's correction into the profile's AutoEq layer and turns it on.
    func setAutoEq(_ chosen: EQLayer) {
        guard let i = active.autoEqIndex else { return }
        active.layers[i].bands = chosen.bands
        active.layers[i].autoEq = chosen.autoEq
        active.layers[i].enabled = true
    }

    func clearAutoEq() {
        guard let i = active.autoEqIndex else { return }
        active.layers[i].bands = []
        active.layers[i].autoEq = nil
    }

    /// Moves the correction into a new, editable parametric layer and empties the AutoEq tab.
    @discardableResult
    func editAutoEqAsParametric() -> UUID? {
        guard canAddLayer, let i = active.autoEqIndex, let src = active.layers[i].autoEq else { return nil }
        var l = EQLayer(kind: .parametric, name: src.headphone)
        l.bands = active.layers[i].bands.map {
            EQBand(type: $0.type, frequency: $0.frequency, gain: $0.gain, q: $0.q, enabled: $0.enabled)
        }
        l.enabled = active.layers[i].enabled
        var p = active
        p.layers[i].bands = []
        p.layers[i].autoEq = nil
        p.layers.append(l)
        active = p  // one change, so the sound never doubles up or drops out in between
        return l.id
    }

    func layerBinding(_ id: UUID) -> Binding<EQLayer> {
        Binding(get: { self.active.layers.first { $0.id == id } ?? self.active.layers[0] },
                set: { new in
                    if let i = self.active.layers.firstIndex(where: { $0.id == id }) { self.active.layers[i] = new }
                })
    }

    func deleteProfile(_ id: UUID) {
        guard profiles.count > 1 else { return }
        profiles.removeAll { $0.id == id }
        adaptive[id] = nil
        if !profiles.contains(where: { $0.id == activeID }) { activeID = profiles[0].id }
    }

    /// Forget what the adaptive preamp learned for the active profile (starts from Safe again).
    func relearnPreamp() {
        adaptive[activeID] = AdaptivePreamp(curvePeakDB: curvePeakDB)
        push()
        scheduleSave()
    }

    /// Pins/unpins the current output to the active profile.
    func setPinnedToCurrentOutput(_ on: Bool) {
        let uid = io.routeUID, name = io.routeName
        guard !uid.isEmpty else { return }
        for i in profiles.indices { profiles[i].pinnedOutputs.removeAll { $0.uid == uid } }
        if on { active.pinnedOutputs.append(PinnedOutput(uid: uid, name: name)) }
    }

    var isPinnedToCurrentOutput: Bool {
        active.pinnedOutputs.contains { $0.uid == io.routeUID }
    }

    // MARK: - Parameters

    private func profilesChanged() {
        let bands = active.activeBands
        if bands != lastBands {
            lastBands = bands
            curvePeakDB = EQCurve(bands: bands, sampleRate: outputRate).peakDB
            if var a = adaptive[activeID] {
                a.curveChanged(to: curvePeakDB)
                adaptive[activeID] = a
            } else {
                adaptive[activeID] = AdaptivePreamp(curvePeakDB: curvePeakDB)
            }
        }
        push()
        scheduleSave()
    }

    /// The preamp the active profile wants right now.
    private var wantedPreampDB: Double {
        let pre = active.preamp
        switch pre.mode {
        case .manual: return pre.manualDB
        case .auto:
            switch pre.strategy {
            case .safe: return AdaptivePreamp.safeDB(curvePeakDB)
            case .adaptive: return adaptive[activeID]?.appliedDB ?? AdaptivePreamp.safeDB(curvePeakDB)
            }
        }
    }

    private func push() {
        let p = active
        let pre = bypass ? 0 : wantedPreampDB
        preampDB = pre
        guard let d = io.dsp else { return }
        d.apply(bands: bypass ? [] : (lastBands ?? p.activeBands), preampDB: pre, limiter: p.preamp.limiter)
    }

    // MARK: - Tick (10 Hz)

    private func tick() {
        io.tick()
        ticks += 1

        if io.routeUID != lastRouteUID {
            lastRouteUID = io.routeUID
            if let pinned = profiles.first(where: { $0.pinnedOutputs.contains { $0.uid == io.routeUID } }),
               pinned.id != activeID {
                log.notice("output \(self.io.routeName, privacy: .public) -> profile \(pinned.name, privacy: .public)")
                activeID = pinned.id
            }
        }

        guard let d = io.dsp else { return }
        let m = d.readMeters(reset: true)
        meters = m

        if m.limiterReductionDB > 0.1 { limiterHold = 10 } else if limiterHold > 0 { limiterHold -= 1 }
        if limiterActive != (limiterHold > 0) { limiterActive = limiterHold > 0 }

        let pre = active.preamp
        guard !bypass, pre.mode == .auto, pre.strategy == .adaptive, var a = adaptive[activeID] else { return }
        if m.receiving {
            a.update(eqPeakDB: m.eqPeakDB, inputPeakDB: m.inputPeakDB, dt: 0.1)
        } else {
            a.update(eqPeakDB: -180, inputPeakDB: -180, dt: 0.1)  // paused: settle while inaudible
        }
        adaptive[activeID] = a
        if abs(a.appliedDB - preampDB) > 0.05 { push() }
        if ticks % 300 == 0 { scheduleSave() }  // keep what was learned
    }

    // MARK: - Persistence

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            let s = Saved(profiles: profiles, activeID: activeID, adaptive: adaptive, bypass: bypass)
            do {
                try JSONEncoder().encode(s).write(to: Self.stateURL, options: .atomic)
            } catch {
                log.error("save failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: - Display helpers

    var adaptiveState: AdaptivePreamp? { adaptive[activeID] }
}
