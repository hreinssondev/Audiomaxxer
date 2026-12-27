import DSPKit
import Foundation
import os
import SwiftUI

/// One output's saved configs. Whenever the output is chosen, or Audiomaxxer starts processing
/// it, its Auto-load config is loaded: the last one picked, or one long-pressed → Auto-load.
struct OutputConfigs: Codable, Identifiable, Hashable {
    /// The app's route UID for the output (`AudioIO.routeUID`; "airplay:<id>" for AirPlay).
    var uid: String
    var name: String
    /// Never empty: deleting the last config forgets the output.
    var configs: [Profile]
    /// The checked config.
    var activeID: UUID
    /// The Auto-load config when it isn't the checked one (chosen in the Setups list's long-press
    /// menu); nil: the checked one, i.e. the last one picked. Missing in older files.
    var autoLoadID: UUID?

    var id: String { uid }
    var active: Profile { configs.first { $0.id == activeID } ?? configs[0] }
    var autoLoad: Profile { autoLoadID.flatMap { id in configs.first { $0.id == id } } ?? active }
}

/// Configs per output, the gain, the distortion guard and persistence.
///
/// The settings in use (`current`) are a working copy: edits stay there until they are saved
/// (the save button: overwrite the checked config or save as a new one). Choosing a config or an
/// output loads its saved version.
@MainActor
final class AppModel: ObservableObject {

    static let shared = AppModel()

    private let log = Logger(subsystem: "com.hreinsson.SoundMaXXer", category: "model")

    /// Saved configs, per output. Edits don't change them; saving does.
    @Published var outputs: [OutputConfigs] { didSet { profilesChanged() } }
    /// The settings in use, with unsaved changes. Loaded from the current output's checked config
    /// (same id); an output with no saved configs keeps those in use before it was chosen.
    @Published private(set) var current: Profile { didSet { profilesChanged() } }
    /// The output the settings in use are for: the app's route ("" until one is seen).
    @Published private(set) var outputUID: String { didSet { if oldValue != outputUID { profilesChanged() } } }
    @Published private(set) var outputName: String
    /// Global A/B switch: everything off (flat, unity gain).
    @Published var bypass = false { didSet { push(); scheduleSave() } }
    /// Saved EQs from the per-EQ Save | Load (removed 2026-12-16; setups are the only saving now).
    /// Only carried through state.json, so going back to an older build still finds them.
    private var presets: [EQPreset] = []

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
    /// Audiomaxxer was the output at the last tick.
    private var processing = false
    /// Each output's kind and place among the outputs of its kind, which pick its color. Given
    /// when an output is first seen; kept.
    @Published private(set) var outputSlots: [String: OutputSlot] { didSet { scheduleSave() } }
    /// Outputs answered "Not now" when new outputs were asked about (before 0.2.1): unused now,
    /// kept in outputs.json for older builds.
    private var declined: Set<String>
    /// The output already given its setup "1" (or forgotten) while it is the output, until another
    /// one is chosen: it isn't given one again before then.
    private var askedUID: String?
    /// Groups from before configs per output that weren't in use and had no output. They join the
    /// first output saved, so nothing is lost.
    private var legacyGroups: [Profile]
    /// Nothing saved yet: the first output seen gets the settings without asking.
    private var startedFresh: Bool
    /// Unsaved changes of outputs left since the app started, by output: back on the output (with
    /// the same config checked) they are still there, so a route that flickers loses nothing.
    private var drafts: [String: Profile] = [:]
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
        /// The settings in use (read by older builds for an output with no saved configs).
        var unsaved: Profile
        /// The settings in use, with unsaved changes. Missing in files from before manual saving.
        var current: Profile?
        var outputUID: String
        var outputName: String
        var declined: [String]
        var legacyGroups: [Profile]
        /// Missing in files from before output colors.
        var slots: [String: OutputSlot]?
    }

    /// 0.3.0's outputs.json also marks each output's "Default" setup (flat, everything off) with
    /// `defaultID`. This build doesn't write it, so it is only found on the first launch after
    /// updating from 0.3.0.
    private struct Saved030: Decodable {
        struct Output: Decodable {
            var uid: String
            var defaultID: UUID?
        }
        var outputs: [Output]
    }

    /// The first launch after updating from 0.3.0: each output's Default goes, unless it is the
    /// checked one (then it is what the output plays) or the output's only setup. Its "Last used"
    /// (0.3.0's auto-save) stays, as a setup by that name. Returns the outputs and how many
    /// Defaults went.
    private static func tidy030(_ outs: [OutputConfigs], data: Data) -> ([OutputConfigs], Int) {
        guard let old = try? JSONDecoder().decode(Saved030.self, from: data) else { return (outs, 0) }
        var defaults: [String: UUID] = [:]
        for o in old.outputs { if let id = o.defaultID { defaults[o.uid] = id } }
        guard !defaults.isEmpty else { return (outs, 0) }
        var dropped = 0
        let tidied = outs.map { o in
            guard let id = defaults[o.uid], id != o.activeID, o.configs.count > 1,
                  o.configs.contains(where: { $0.id == id }) else { return o }
            var o = o
            o.configs.removeAll { $0.id == id }
            if o.autoLoadID == id { o.autoLoadID = nil }
            dropped += 1
            return o
        }
        return (tidied, dropped)
    }

    private static var dir: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    private static var stateURL: URL { dir.appendingPathComponent("state.json") }
    private static var outputsURL: URL { dir.appendingPathComponent("outputs.json") }

    /// The saved setups are there but can't be read: the iPhone has restarted and hasn't been
    /// unlocked yet. iOS can start the app then (the Control Center button on the Lock Screen).
    static var settingsLocked: Bool {
        [stateURL, outputsURL].contains {
            FileManager.default.fileExists(atPath: $0.path) && (try? Data(contentsOf: $0)) == nil
        }
    }
    /// This run started without the saved setups (`settingsLocked`): it must never save over them.
    private let startedLocked: Bool

    private init() {
        startedLocked = Self.settingsLocked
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
            let (outs, dropped) = Self.tidy030(o.outputs.filter { !$0.configs.isEmpty }, data: data)
            outputs = outs
            current = o.current ?? outs.first { $0.uid == o.outputUID }?.active ?? o.unsaved
            outputUID = o.outputUID
            outputName = o.outputName
            declined = Set(o.declined)
            legacyGroups = o.legacyGroups
            outputSlots = o.slots ?? [:]
            startedFresh = false
            if dropped > 0 { log.notice("update from 0.3.0: removed \(dropped) unused Default setup(s)") }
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
            current = inUse.map { var p = $0; p.pinnedOutputs = []; return p } ?? Self.newOutputSetup()
            outputUID = ""
            outputName = ""
            declined = []
            outputSlots = [:]
            legacyGroups = groups.filter { $0.id != inUse?.id && $0.pinnedOutputs.isEmpty }
            startedFresh = groups.isEmpty
            if !groups.isEmpty {
                log.notice("moved \(groups.count) group(s) to configs: \(outs.count) output(s), \(self.legacyGroups.count) waiting")
            }
        }
        if startedLocked {
            ConnectionLog.add("the setups can't be read until the iPhone is unlocked")
            // Unlocked: end this run, so the next one starts with the setups.
            NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification,
                                                   object: nil, queue: .main) { _ in
                ConnectionLog.add("unlocked: closing, to start again with the setups")
                ConnectionLog.flush()
                exit(0)
            }
        }
        io.onEngine = { [weak self] _ in self?.lastBands = nil; self?.profilesChanged() }
        // Starts the audio if the app is paid for, now or once it is.
        let store = Store.shared
        store.onAccess = { [weak self, weak store] _ in self?.io.setLocked(store?.isOpen != true) }
        io.setLocked(!store.isOpen)
        profilesChanged()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            Task { @MainActor in AppModel.shared.tick() }
        }
    }

    // MARK: - Settings in use

    /// The current output's saved configs, if it has any.
    var currentOutput: OutputConfigs? { outputs.first { $0.uid == outputUID } }

    private var outputIndex: Int? { outputs.firstIndex { $0.uid == outputUID } }

    /// The settings in use (`current`): what every control edits.
    var active: Profile {
        get { current }
        set { current = newValue }
    }

    /// An output's color (nil until it has been seen as the output).
    func color(ofOutput uid: String) -> Color? { outputSlots[uid]?.color }

    /// The current output's color.
    var outputColor: Color? { color(ofOutput: outputUID) }

    /// Gives an output its color the first time it is seen (or when its kind changes): the next
    /// shade of its kind's colors.
    private func assignSlot(_ uid: String, kind: OutputKind) {
        guard outputSlots[uid]?.kind != kind else { return }
        let taken = Set(outputSlots.values.filter { $0.kind == kind }.map(\.index))
        var i = 0
        while taken.contains(i) { i += 1 }
        outputSlots[uid] = OutputSlot(kind: kind, index: i)
    }

    /// The current output's checked config, as saved.
    var checkedConfig: Profile? { currentOutput?.active }

    /// The settings in use differ from the current output's checked config.
    var hasUnsavedChanges: Bool {
        guard let saved = checkedConfig else { return false }
        return !Self.sameSettings(current, saved)
    }

    /// Whether two configs sound the same: EQs (and their on/off), gain, guard and crossfeed.
    private static func sameSettings(_ a: Profile, _ b: Profile) -> Bool {
        a.preamp == b.preamp && a.layers.count == b.layers.count
            && zip(a.layers, b.layers).allSatisfy { $0.enabled == $1.enabled && $0.sameSettings(as: $1) }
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

    /// A new config's default name: just a number, the lowest n with none of "n", "EQ n" and
    /// "Config n" in `taken`, so it follows older names. (Configs saved before keep those.)
    static func nextConfigName(taken: [String]) -> String {
        let taken = Set(taken)
        var n = 1
        while ["\(n)", "EQ \(n)", "Config \(n)"].contains(where: taken.contains) { n += 1 }
        return "\(n)"
    }

    /// A group's name as a config: "Group n" (or the old "Default") becomes the next number;
    /// a name the user gave is kept.
    private static func configName(fromGroup name: String, taken: [String]) -> String {
        let numbered = name.hasPrefix("Group ") && Int(name.dropFirst(6)) != nil
        return numbered || name == "Default" ? nextConfigName(taken: taken) : name
    }

    /// A new output's setup "1": flat, with only the parametric EQ on (the graphic EQ, AutoEq and
    /// crossfeed off) and the gain settings as they start (0 dB, distortion guard on).
    private static func newOutputSetup() -> Profile {
        var p = Profile(name: nextConfigName(taken: []))
        for i in p.layers.indices { p.layers[i].enabled = p.layers[i].kind == .parametric }
        return p
    }

    /// Gives the current output, which has no setups, its setup "1" (`newOutputSetup`) and loads it.
    private func startCurrentOutput() {
        guard !outputUID.isEmpty, outputIndex == nil else { return }
        current = Self.newOutputSetup()
        saveForCurrentOutput()
    }

    /// Saves the settings in use as the current output's first config. From then on choosing the
    /// output loads them.
    func saveForCurrentOutput(named name: String? = nil) {
        guard !outputUID.isEmpty, outputIndex == nil else { return }
        // Same ids as `current`, so the screen stays on the EQ being edited.
        var c = current
        c.name = Self.cleanName(name) ?? Self.nextConfigName(taken: [])
        current.name = c.name
        var o = OutputConfigs(uid: outputUID, name: outputName, configs: [c], activeID: c.id)
        for var g in legacyGroups {
            g.name = Self.configName(fromGroup: g.name, taken: o.configs.map(\.name))
            o.configs.append(g)
        }
        legacyGroups = []
        declined.remove(outputUID)
        log.notice("saved settings for \(self.outputName, privacy: .public)")
        outputs.append(o)
    }

    /// Writes the settings in use over the current output's checked config.
    func overwriteCheckedConfig() {
        guard let o = outputIndex else { return }
        let id = outputs[o].activeID
        guard let i = outputs[o].configs.firstIndex(where: { $0.id == id }) else { return }
        var c = current
        c.id = id
        c.name = outputs[o].configs[i].name
        c.pinnedOutputs = []
        current = c
        outputs[o].configs[i] = c
        log.notice("saved \(c.name, privacy: .public) for \(self.outputName, privacy: .public)")
    }

    /// Saves the settings in use as a new config of the current output and checks it; the config
    /// they came from keeps its saved version. With no saved configs, it is the output's first.
    func saveAsNewConfig(named name: String) {
        guard let o = outputIndex else { saveForCurrentOutput(named: name); return }
        var c = current
        c.id = UUID()
        c.name = Self.cleanName(name) ?? Self.nextConfigName(taken: outputs[o].configs.map(\.name))
        c.pinnedOutputs = []
        // Layer ids stay, so the screen stays on the EQ being edited.
        current = c
        outputs[o].configs.append(c)
        outputs[o].activeID = c.id
        outputs[o].autoLoadID = nil
        log.notice("saved new \(c.name, privacy: .public) for \(self.outputName, privacy: .public)")
    }

    /// The name a new config gets by default.
    var nextConfigNameForCurrentOutput: String {
        Self.nextConfigName(taken: currentOutput?.configs.map(\.name) ?? [])
    }

    private static func cleanName(_ name: String?) -> String? {
        let n = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return n.isEmpty ? nil : n
    }

    /// Loads the current output's checked config as saved, dropping unsaved changes.
    private func loadCheckedConfig() {
        guard let o = outputIndex else { return }
        drafts[outputUID] = nil
        current = outputs[o].active
    }

    /// Checks `id` among `uid`'s configs. For the current output it is loaded now, as saved
    /// (the checked one too: that drops unsaved changes).
    func selectConfig(_ id: UUID, of uid: String) {
        guard let o = outputs.firstIndex(where: { $0.uid == uid }),
              outputs[o].configs.contains(where: { $0.id == id }) else { return }
        outputs[o].activeID = id
        outputs[o].autoLoadID = nil   // the last one picked auto-loads
        drafts[uid] = nil
        if uid == outputUID { loadCheckedConfig() }
    }

    /// Makes `id` the config `uid` loads whenever it is chosen, without loading it now.
    func setAutoLoad(_ id: UUID, of uid: String) {
        guard let o = outputs.firstIndex(where: { $0.uid == uid }),
              outputs[o].configs.contains(where: { $0.id == id }) else { return }
        outputs[o].autoLoadID = id == outputs[o].activeID ? nil : id
        log.notice("auto-load \(self.outputs[o].autoLoad.name, privacy: .public) for \(self.outputs[o].name, privacy: .public)")
    }

    /// Loads the current output's Auto-load config when it was set apart from the checked one
    /// (Audiomaxxer started processing the output). Unsaved changes to the checked one go.
    private func applyAutoLoad() {
        guard let o = outputIndex, let id = outputs[o].autoLoadID else { return }
        outputs[o].autoLoadID = nil
        guard id != outputs[o].activeID else { return }
        outputs[o].activeID = id
        loadCheckedConfig()
        log.notice("auto-loaded \(self.current.name, privacy: .public) for \(self.outputName, privacy: .public)")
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
        outputs[o].autoLoadID = nil
        drafts[uid] = nil
        if uid == outputUID { loadCheckedConfig() }
    }

    func renameConfig(_ id: UUID, of uid: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let o = outputs.firstIndex(where: { $0.uid == uid }),
              let i = outputs[o].configs.firstIndex(where: { $0.id == id }) else { return }
        outputs[o].configs[i].name = name
        if uid == outputUID, current.id == id { current.name = name }
        if drafts[uid]?.id == id { drafts[uid]?.name = name }
    }

    /// Deletes a config. Deleting an output's last one forgets the output.
    func deleteConfig(_ id: UUID, of uid: String) {
        guard let o = outputs.firstIndex(where: { $0.uid == uid }) else { return }
        if outputs[o].configs.count <= 1 { forgetOutput(uid); return }
        outputs[o].configs.removeAll { $0.id == id }
        if outputs[o].autoLoadID == id { outputs[o].autoLoadID = nil }
        if !outputs[o].configs.contains(where: { $0.id == outputs[o].activeID }) {
            outputs[o].activeID = outputs[o].configs[0].id
            drafts[uid] = nil
            if uid == outputUID { loadCheckedConfig() }
        }
    }

    /// Drops an output's configs: it gets a new setup "1" the next time it is chosen. If it is the
    /// current output, its settings stay in use (with no setup until then).
    func forgetOutput(_ uid: String) {
        guard let o = outputs.firstIndex(where: { $0.uid == uid }) else { return }
        if uid == outputUID { askedUID = uid }
        drafts[uid] = nil
        declined.remove(uid)
        outputs.remove(at: o)
    }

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
        assignSlot(uid, kind: io.routeKind)
        if uid == outputUID {
            if outputName != name { outputName = name }
            if let o = outputIndex, outputs[o].name != name { outputs[o].name = name }
            return
        }
        // Unsaved changes are kept for when this output comes back.
        if outputIndex != nil, hasUnsavedChanges { drafts[outputUID] = current }
        // An output with configs loads its Auto-load one (or its unsaved changes to it); one with
        // none keeps the settings in use. Set before the switch, so the engine never gets older
        // settings in between.
        if let o = outputs.firstIndex(where: { $0.uid == uid }) {
            if outputs[o].name != name { outputs[o].name = name }
            let saved = outputs[o].autoLoad
            outputs[o].activeID = saved.id
            outputs[o].autoLoadID = nil
            if let d = drafts.removeValue(forKey: uid), d.id == saved.id { current = d } else { current = saved }
        }
        outputName = name
        outputUID = uid
        askedUID = nil
        log.notice("output \(name, privacy: .public) -> \(self.currentOutput?.active.name ?? "settings in use", privacy: .public)")
        processing = io.extensionConnected
        if startedFresh {
            // A new install: nothing to ask about, the first output gets the (flat) settings.
            startedFresh = false
            if outputs.isEmpty { startCurrentOutput() }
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
        guard !io.locked else { return }
        io.tick()

        let now = ProcessInfo.processInfo.systemUptime
        if io.routeUID != lastRouteUID {
            lastRouteUID = io.routeUID
            routeChangedAt = now
            outputChanged()
        }
        // Audiomaxxer chosen again with the output unchanged: its Auto-load config, if one was
        // set apart from the checked one.
        if io.extensionConnected != processing {
            processing = io.extensionConnected
            if processing, outputUID == io.routeUID { applyAutoLoad() }
        }
        // An output with no setups (chosen for the first time) gets a flat setup "1", without
        // asking, once it has stayed a second (routes flicker while they change).
        if outputIndex == nil, !outputUID.isEmpty, outputUID == io.routeUID, askedUID != outputUID,
           now - routeChangedAt >= 1 {
            askedUID = outputUID
            startCurrentOutput()
        }

        guard let d = io.dsp else { return }
        let m = d.readMeters(reset: true)
        io.logDropouts(m, of: d)
        io.checkCarBypass(receiving: m.receiving)
        // In the background nobody sees them, and every change makes SwiftUI go through the whole
        // screen again, 10 times a second.
        let visible = UIApplication.shared.applicationState != .background
        if visible { meters = m }

        guard !bypass else { return }
        let pre = active.preamp
        // Paused: feed silence so the guard gives the bass back while nothing is heard.
        let bassPeak = m.receiving ? m.eqBassPeakDB : -180

        if pre.distortionGuard {
            distortion.update(bassPeakDB: bassPeak, gainDB: pre.gainDB, dt: 0.1)
        } else if distortion.bassCutDB > 0 {
            distortion.reset()
        }
        if visible, guardDB != guardCut { guardDB = guardCut }

        if guardCut != pushedGuardCut { push() }
    }


    // MARK: - Persistence

    private func scheduleSave() {
        guard !startedLocked else { return }
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            // Older builds read the settings in use as their only group.
            var group = active
            group.pinnedOutputs = []
            let s = Saved(profiles: [group], activeID: group.id, bypass: bypass, presets: presets)
            let o = SavedOutputs(outputs: outputs, unsaved: current, current: current, outputUID: outputUID, outputName: outputName,
                                 declined: declined.sorted(), legacyGroups: legacyGroups, slots: outputSlots)
            do {
                try JSONEncoder().encode(s).write(to: Self.stateURL, options: .atomic)
                try JSONEncoder().encode(o).write(to: Self.outputsURL, options: .atomic)
            } catch {
                log.error("save failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
