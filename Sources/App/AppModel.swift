import DSPKit
import Foundation
import os
import SwiftUI

/// One output's saved configs. Whenever the output is chosen, its checked config is loaded.
struct OutputConfigs: Codable, Identifiable, Hashable {
    /// The app's route UID for the output (`AudioIO.routeUID`; "airplay:<id>" for AirPlay).
    var uid: String
    var name: String
    /// Never empty: deleting the last config forgets the output.
    var configs: [Profile]
    /// The checked config.
    var activeID: UUID

    var id: String { uid }
    var active: Profile { configs.first { $0.id == activeID } ?? configs[0] }
}

/// Configs per output, the gain, the distortion guard and persistence.
@MainActor
final class AppModel: ObservableObject {

    static let shared = AppModel()

    private let log = Logger(subsystem: "com.hreinsson.SoundMaXXer", category: "model")

    /// Saved configs, per output.
    @Published var outputs: [OutputConfigs] { didSet { profilesChanged() } }
    /// The settings in use on an output with no saved configs: those in use before it was chosen.
    @Published var unsaved: Profile { didSet { profilesChanged() } }
    /// The output the settings in use are for: the app's route ("" until one is seen).
    @Published private(set) var outputUID: String { didSet { if oldValue != outputUID { profilesChanged() } } }
    @Published private(set) var outputName: String
    /// Outputs chosen for the first time, waiting for "Save the current settings for it?".
    @Published private(set) var askingOutput: PinnedOutput?
    /// Global A/B switch: everything off (flat, unity gain).
    @Published var bypass = false { didSet { push(); scheduleSave() } }
    /// Saved EQs, shared by all configs.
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
    private var routeChangedAt: TimeInterval = 0
    /// Outputs answered "Not now": not asked about again.
    private var declined: Set<String>
    /// The output already asked about while it is the output (until another one is chosen).
    private var askedUID: String?
    /// Groups from before configs per output that weren't in use and had no output. They join the
    /// first output saved, so nothing is lost.
    private var legacyGroups: [Profile]
    /// Nothing saved yet: the first output seen gets the settings without asking.
    private var startedFresh: Bool
    private var timer: Timer?
    private var saveTask: Task<Void, Never>?

    /// Gain switch, saved EQs, and (written for older builds, read only to move them over) groups.
    private struct Saved: Codable {
        var profiles: [Profile]?
        var activeID: UUID?
        var bypass: Bool
        /// Missing in files from before saved EQs.
        var presets: [EQPreset]?
    }

    /// Kept apart from state.json, so an older build opened in between can't drop them.
    private struct SavedOutputs: Codable {
        var outputs: [OutputConfigs]
        var unsaved: Profile
        var outputUID: String
        var outputName: String
        var declined: [String]
        var legacyGroups: [Profile]
    }

    private static var dir: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    private static var stateURL: URL { dir.appendingPathComponent("state.json") }
    private static var outputsURL: URL { dir.appendingPathComponent("outputs.json") }

    private init() {
        let fresh = !FileManager.default.fileExists(atPath: Self.stateURL.path)
        #if DEBUG
        firstLaunch = fresh || ProcessInfo.processInfo.arguments.contains("-firstLaunch")
        #else
        firstLaunch = fresh
        #endif
        let s = (try? Data(contentsOf: Self.stateURL)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
        bypass = s?.bypass ?? false
        presets = s?.presets ?? []

        if let data = try? Data(contentsOf: Self.outputsURL),
           let o = try? JSONDecoder().decode(SavedOutputs.self, from: data) {
            outputs = o.outputs.filter { !$0.configs.isEmpty }
            unsaved = o.unsaved
            outputUID = o.outputUID
            outputName = o.outputName
            declined = Set(o.declined)
            legacyGroups = o.legacyGroups
            startedFresh = false
        } else {
            // From groups: each group's outputs get it as their config, the group in use stays in
            // use, and the other groups join the first output saved.
            let groups = s?.profiles ?? []
            let inUse = groups.first { $0.id == s?.activeID } ?? groups.first
            var outs: [OutputConfigs] = []
            for g in groups {
                for pin in g.pinnedOutputs where !outs.contains(where: { $0.uid == pin.uid }) {
                    var c = g
                    c.pinnedOutputs = []
                    c.name = Self.configName(fromGroup: g.name, taken: [])
                    outs.append(OutputConfigs(uid: pin.uid, name: pin.name, configs: [c], activeID: c.id))
                }
            }
            outputs = outs
            unsaved = inUse.map { var p = $0; p.pinnedOutputs = []; return p } ?? Profile(name: "Config 1")
            outputUID = ""
            outputName = ""
            declined = []
            legacyGroups = groups.filter { $0.id != inUse?.id && $0.pinnedOutputs.isEmpty }
            startedFresh = groups.isEmpty
            if !groups.isEmpty {
                log.notice("moved \(groups.count) group(s) to configs: \(outs.count) output(s), \(self.legacyGroups.count) waiting")
            }
        }
        io.onEngine = { [weak self] _ in self?.lastBands = nil; self?.profilesChanged() }
        io.start()
        profilesChanged()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            Task { @MainActor in AppModel.shared.tick() }
        }
    }

    // MARK: - Settings in use

    /// The current output's saved configs, if it has any.
    var currentOutput: OutputConfigs? { outputs.first { $0.uid == outputUID } }

    private var outputIndex: Int? { outputs.firstIndex { $0.uid == outputUID } }

    /// The settings in use: the current output's checked config, or `unsaved`.
    var active: Profile {
        get { outputIndex.map { outputs[$0].active } ?? unsaved }
        set {
            if let o = outputIndex {
                if let i = outputs[o].configs.firstIndex(where: { $0.id == newValue.id }) { outputs[o].configs[i] = newValue }
            } else {
                unsaved = newValue
            }
        }
    }

    var activeBinding: Binding<Profile> {
        Binding(get: { self.active }, set: { self.active = $0 })
    }

    var outputRate: Double { io.dsp?.outputRate ?? io.sampleRate }

    /// Loads a built-in setup into the settings in use: its EQs, gain settings and crossfeed. A
    /// config keeps its name. Turns the EQ on, so it is heard.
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

    // MARK: - Configs per output

    /// "Config n" with the lowest n not in `taken`.
    static func nextConfigName(taken: [String]) -> String {
        let taken = Set(taken)
        var n = 1
        while taken.contains("Config \(n)") { n += 1 }
        return "Config \(n)"
    }

    /// A group's name as a config: "Group n" (or the old "Default") becomes the next "Config n";
    /// a name the user gave is kept.
    private static func configName(fromGroup name: String, taken: [String]) -> String {
        let numbered = name.hasPrefix("Group ") && Int(name.dropFirst(6)) != nil
        return numbered || name == "Default" ? nextConfigName(taken: taken) : name
    }

    /// Saves the settings in use as the current output's first config. From then on choosing the
    /// output loads them.
    func saveForCurrentOutput() {
        guard !outputUID.isEmpty, outputIndex == nil else { return }
        // Same ids as `unsaved`, so the screen stays on the EQ being edited.
        var c = unsaved
        c.name = Self.nextConfigName(taken: [])
        var o = OutputConfigs(uid: outputUID, name: outputName, configs: [c], activeID: c.id)
        for var g in legacyGroups {
            g.name = Self.configName(fromGroup: g.name, taken: o.configs.map(\.name))
            o.configs.append(g)
        }
        legacyGroups = []
        declined.remove(outputUID)
        if askingOutput?.uid == outputUID { askingOutput = nil }
        log.notice("saved settings for \(self.outputName, privacy: .public)")
        outputs.append(o)
    }

    /// The answer to "Save the current settings for <output>?". "Not now" isn't asked again.
    func answerAskingOutput(save: Bool) {
        guard let o = askingOutput else { return }
        askingOutput = nil
        guard o.uid == outputUID else { return }
        if save { saveForCurrentOutput() } else { declined.insert(o.uid); scheduleSave() }
    }

    /// Checks `id` among `uid`'s configs. For the current output it is loaded now.
    func selectConfig(_ id: UUID, of uid: String) {
        guard let o = outputs.firstIndex(where: { $0.uid == uid }),
              outputs[o].configs.contains(where: { $0.id == id }) else { return }
        outputs[o].activeID = id
    }

    /// Adds a config to `uid` (flat, or a copy of `source`) and checks it.
    func addConfig(to uid: String, copying source: Profile? = nil) {
        guard let o = outputs.firstIndex(where: { $0.uid == uid }) else { return }
        let taken = outputs[o].configs.map(\.name)
        var p = source ?? Profile(name: "")
        p.id = UUID()
        p.name = source.map { $0.name + " copy" } ?? Self.nextConfigName(taken: taken)
        p.pinnedOutputs = []
        for i in p.layers.indices { p.layers[i].id = UUID() }
        outputs[o].configs.append(p)
        outputs[o].activeID = p.id
    }

    func renameConfig(_ id: UUID, of uid: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let o = outputs.firstIndex(where: { $0.uid == uid }),
              let i = outputs[o].configs.firstIndex(where: { $0.id == id }) else { return }
        outputs[o].configs[i].name = name
    }

    /// Deletes a config. Deleting an output's last one forgets the output.
    func deleteConfig(_ id: UUID, of uid: String) {
        guard let o = outputs.firstIndex(where: { $0.uid == uid }) else { return }
        if outputs[o].configs.count <= 1 { forgetOutput(uid); return }
        outputs[o].configs.removeAll { $0.id == id }
        if !outputs[o].configs.contains(where: { $0.id == outputs[o].activeID }) {
            outputs[o].activeID = outputs[o].configs[0].id
        }
    }

    /// Drops an output's configs: it is asked about again the next time it is chosen. If it is
    /// the current output, its settings stay in use (not asked again until then).
    func forgetOutput(_ uid: String) {
        guard let o = outputs.firstIndex(where: { $0.uid == uid }) else { return }
        if uid == outputUID {
            unsaved = outputs[o].active
            askedUID = uid
        }
        declined.remove(uid)
        outputs.remove(at: o)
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

    // MARK: - Layers of the settings in use (parametric, graphic, AutoEq, crossfeed)

    /// Puts a headphone's correction into the AutoEq layer and turns it on.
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

    func layerBinding(_ id: UUID) -> Binding<EQLayer> {
        Binding(get: { self.active.layers.first { $0.id == id } ?? self.active.layers[0] },
                set: { new in
                    if let i = self.active.layers.firstIndex(where: { $0.id == id }) { self.active.layers[i] = new }
                })
    }

    // MARK: - Output changes

    /// The app's output changed: load its checked config, or keep the settings in use.
    private func outputChanged() {
        let uid = io.routeUID, name = io.routeName
        // No output (yet), or our own sound looping into Audiomaxxer: not an output to save for.
        guard !uid.isEmpty, !io.loopback else { return }
        if uid == outputUID {
            if outputName != name { outputName = name }
            if let o = outputIndex, outputs[o].name != name { outputs[o].name = name }
            return
        }
        // An output with no configs keeps the settings in use. Set before the switch, so the
        // engine never gets older settings in between.
        if !outputs.contains(where: { $0.uid == uid }), outputIndex != nil { unsaved = active }
        if let o = outputs.firstIndex(where: { $0.uid == uid }), outputs[o].name != name { outputs[o].name = name }
        outputName = name
        outputUID = uid
        askedUID = nil
        if askingOutput != nil { askingOutput = nil }
        log.notice("output \(name, privacy: .public) -> \(self.currentOutput?.active.name ?? "settings in use", privacy: .public)")
        if startedFresh {
            // A new install: nothing to ask about, the first output gets the (flat) settings.
            startedFresh = false
            if outputs.isEmpty { saveForCurrentOutput() }
        }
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

        let now = ProcessInfo.processInfo.systemUptime
        if io.routeUID != lastRouteUID {
            lastRouteUID = io.routeUID
            routeChangedAt = now
            outputChanged()
        }
        // An output chosen for the first time: ask once it has stayed a second (routes flicker
        // while they change).
        if askingOutput == nil, outputIndex == nil, !outputUID.isEmpty, outputUID == io.routeUID,
           askedUID != outputUID, !declined.contains(outputUID), now - routeChangedAt >= 1 {
            askedUID = outputUID
            askingOutput = PinnedOutput(uid: outputUID, name: outputName)
        }
        #if DEBUG
        // For screenshots: `devicectl device process launch … -- -askOutput` asks about any output.
        if !debugAsked, ProcessInfo.processInfo.arguments.contains("-askOutput"), !outputUID.isEmpty,
           now - routeChangedAt >= 1 {
            debugAsked = true
            askingOutput = PinnedOutput(uid: outputUID, name: outputName)
        }
        #endif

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

    #if DEBUG
    private var debugAsked = false
    #endif

    // MARK: - Persistence

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            // Older builds read the settings in use as their only group.
            var group = active
            group.pinnedOutputs = []
            let s = Saved(profiles: [group], activeID: group.id, bypass: bypass, presets: presets)
            let o = SavedOutputs(outputs: outputs, unsaved: unsaved, outputUID: outputUID, outputName: outputName,
                                 declined: declined.sorted(), legacyGroups: legacyGroups)
            do {
                try JSONEncoder().encode(s).write(to: Self.stateURL, options: .atomic)
                try JSONEncoder().encode(o).write(to: Self.outputsURL, options: .atomic)
            } catch {
                log.error("save failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
