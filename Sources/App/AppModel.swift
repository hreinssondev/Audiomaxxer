import DSPKit
import Foundation
import os
import SwiftUI

/// Profiles, the automatic preamp, per-output switching and persistence.
@MainActor
final class AppModel: ObservableObject {

    static let shared = AppModel()

    private let log = Logger(subsystem: "com.hreinsson.SoundMaXXer", category: "model")

    @Published var profiles: [Profile] { didSet { profilesChanged() } }
    @Published var activeID: UUID { didSet { if oldValue != activeID { profilesChanged(); scheduleSave() } } }
    /// Global A/B switch: everything off (flat, unity gain).
    @Published var bypass = false { didSet { push(); scheduleSave() } }
    /// Saved EQs, shared by all groups.
    @Published var presets: [EQPreset] = [] { didSet { scheduleSave() } }

    /// No saved state when the app started: the EQ dropdown opens by itself, and the first switch
    /// flipped in it says that the EQs add up. (`-firstLaunch` forces it in debug builds.)
    let firstLaunch: Bool
    /// This run's first-launch dropdown has been opened, and its tip shown.
    var introDropdownShown = false
    var introTipShown = false

    @Published private(set) var meters: DSPEngine.Meters?
    /// How much the distortion guard is turning the bass down now, dB (0 when it isn't).
    @Published private(set) var guardDB: Double = 0
    /// The guard's cut as last sent to the engine.
    private var pushedGuardCut: Double = 0

    let io = AudioIO.shared

    private var distortion = DistortionGuard()
    private var lastBands: [EQBand]?
    private var lastRouteUID = ""
    private var timer: Timer?
    private var saveTask: Task<Void, Never>?

    private struct Saved: Codable {
        var profiles: [Profile]
        var activeID: UUID
        var bypass: Bool
        /// Missing in files from before saved EQs.
        var presets: [EQPreset]?
    }

    private static var stateURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("state.json")
    }

    private init() {
        #if DEBUG
        firstLaunch = !FileManager.default.fileExists(atPath: Self.stateURL.path)
            || ProcessInfo.processInfo.arguments.contains("-firstLaunch")
        #else
        firstLaunch = !FileManager.default.fileExists(atPath: Self.stateURL.path)
        #endif
        if let data = try? Data(contentsOf: Self.stateURL),
           let s = try? JSONDecoder().decode(Saved.self, from: data), !s.profiles.isEmpty {
            // Groups used to be called "Default", then "EQ set n".
            profiles = s.profiles.map { p in
                var p = p
                if p.name == "Default" && !s.profiles.contains(where: { $0.name == Self.firstProfileName }) {
                    p.name = Self.firstProfileName
                } else if p.name.hasPrefix("EQ set "), Int(p.name.dropFirst(7)) != nil {
                    p.name = "Group " + p.name.dropFirst(7)
                }
                return p
            }
            activeID = s.profiles.contains { $0.id == s.activeID } ? s.activeID : s.profiles[0].id
            bypass = s.bypass
            presets = s.presets ?? []
        } else {
            let p = Profile(name: Self.firstProfileName)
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

    static let firstProfileName = "Group 1"

    /// "Group n" with the lowest n no group uses.
    var nextProfileName: String {
        let taken = Set(profiles.map(\.name))
        var n = 1
        while taken.contains("Group \(n)") { n += 1 }
        return "Group \(n)"
    }

    func addProfile(named name: String, copying source: Profile? = nil) {
        var p = source ?? Profile(name: name)
        p.id = UUID()
        p.name = name
        p.pinnedOutputs = []
        for i in p.layers.indices { p.layers[i].id = UUID() }
        profiles.append(p)
        activeID = p.id
    }

    /// Loads a built-in setup into the active group: its EQs, gain settings and crossfeed. The
    /// group keeps its name and outputs. Turns the EQ on, so it is heard.
    func load(_ premade: Premade) {
        var p = active
        p.layers = premade.layers.map { l in
            var l = l
            l.id = UUID()
            for i in l.bands.indices { l.bands[i].id = UUID() }
            return l
        }
        p.preamp = premade.preamp
        active = p
        bypass = false
    }

    // MARK: - Layers of the active profile (parametric, graphic, AutoEq, crossfeed)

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

    // MARK: - Saved EQs

    /// Saved EQs that can load into a layer of `kind`, by name.
    func presets(for kind: LayerKind) -> [EQPreset] {
        let g = EQPreset.Group(kind)
        return presets.filter { $0.group == g }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The saved EQ the layer currently matches, if any.
    func matchingPreset(_ layer: EQLayer) -> EQPreset? {
        presets(for: layer.kind).first { $0.layer.sameSettings(as: layer) }
    }

    /// Saves the layer's settings under `name`, replacing a saved EQ of the same group and name.
    func savePreset(named name: String, from layerID: UUID) {
        guard let l = active.layers.first(where: { $0.id == layerID }) else { return }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, l.kind != .autoEq || l.autoEq != nil else { return }
        var snapshot = l
        snapshot.name = name
        snapshot.enabled = true
        let g = EQPreset.Group(l.kind)
        if let i = presets.firstIndex(where: { $0.group == g && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            presets[i].name = name
            presets[i].layer = snapshot
        } else {
            presets.append(EQPreset(name: name, layer: snapshot))
        }
    }

    func loadPreset(_ p: EQPreset, into layerID: UUID) {
        guard let i = active.layers.firstIndex(where: { $0.id == layerID }),
              EQPreset.Group(active.layers[i].kind) == p.group else { return }
        active.layers[i].load(p.layer)
    }

    func renamePreset(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = presets.firstIndex(where: { $0.id == id }) else { return }
        presets[i].name = name
    }

    func deletePreset(_ id: UUID) { presets.removeAll { $0.id == id } }

    func layerBinding(_ id: UUID) -> Binding<EQLayer> {
        Binding(get: { self.active.layers.first { $0.id == id } ?? self.active.layers[0] },
                set: { new in
                    if let i = self.active.layers.firstIndex(where: { $0.id == id }) { self.active.layers[i] = new }
                })
    }

    func deleteProfile(_ id: UUID) {
        guard profiles.count > 1 else { return }
        profiles.removeAll { $0.id == id }
        if !profiles.contains(where: { $0.id == activeID }) { activeID = profiles[0].id }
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
        lastBands = active.activeBands
        push()
        scheduleSave()
    }

    /// The distortion guard's bass cut now, dB (0 while it is off).
    private var guardCut: Double { active.preamp.distortionGuard ? distortion.appliedCutDB : 0 }

    private func push() {
        let p = active
        pushedGuardCut = guardCut
        guard let d = io.dsp else { return }
        // The guard's bass cut runs after the EQ's own filters; the gain stays as set.
        let shelf = p.preamp.distortionGuard ? distortion.shelf.map { [$0] } ?? [] : []
        // EQ off is neutral: flat, unity gain, no crossfeed or guard.
        if bypass {
            d.apply(bands: [], preampDB: 0)
        } else {
            d.apply(bands: (lastBands ?? p.activeBands) + shelf, preampDB: p.preamp.gainDB,
                    crossfeed: p.activeCrossfeed)
        }
    }

    // MARK: - Tick (10 Hz)

    private func tick() {
        io.tick()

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

        guard !bypass else { return }
        let pre = active.preamp
        // Paused: feed silence so the guard gives the bass back while nothing is heard.
        let bassPeak = m.receiving ? m.eqBassPeakDB : -180

        if pre.distortionGuard {
            distortion.update(bassPeakDB: bassPeak, gainDB: pre.gainDB, dt: 0.1)
        } else if distortion.bassCutDB > 0 {
            distortion.reset()
        }
        if guardDB != guardCut { guardDB = guardCut }

        if guardCut != pushedGuardCut { push() }
    }

    // MARK: - Persistence

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            let s = Saved(profiles: profiles, activeID: activeID, bypass: bypass, presets: presets)
            do {
                try JSONEncoder().encode(s).write(to: Self.stateURL, options: .atomic)
            } catch {
                log.error("save failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
