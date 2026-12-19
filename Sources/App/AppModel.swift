import DSPKit
import Foundation
import os
import SwiftUI

/// One output's setups. Whenever the output is chosen, its checked setup loads: the last one used
/// on it.
///
/// Default (flat, everything off) comes first and never changes; a new output starts on it.
/// Changing anything on a saved
/// setup (Default too) leaves the setup as it is: the change goes into the output's one Auto-save,
/// named "Last used", which is checked from then on and keeps every later change as it is made.
/// Choosing the saved setup again loads it as saved; the next change there replaces the Auto-save.
/// While the Auto-save sounds the same as a saved setup, that setup is checked instead and the
/// Auto-save goes (`checkSetupLikeAutoSave`).
struct OutputConfigs: Codable, Identifiable, Hashable {
    /// The app's route UID for the output (`AudioIO.routeUID`; "airplay:<id>" for AirPlay).
    var uid: String
    var name: String
    /// Never empty: Default, the Auto-save (if there is one), then the saved setups.
    var configs: [Profile]
    /// The checked setup: the last one used on the output. (Build 5's `autoLoadID`, a setup set
    /// to load instead, is no longer read; older builds find it missing, i.e. the checked one.)
    var activeID: UUID
    /// Default's id. Missing in files from before Default, which is added when they load.
    var defaultID: UUID?
    /// The Auto-save's id, if there is one.
    var autoSaveID: UUID?
    /// The setup the Auto-save started from (or was last saved as): Overwrite writes it there.
    var autoSaveSourceID: UUID?

    var id: String { uid }
    var active: Profile { configs.first { $0.id == activeID } ?? configs[0] }
    var autoSave: Profile? { autoSaveID.flatMap { id in configs.first { $0.id == id } } }
    var isAutoSaveChecked: Bool { autoSaveID != nil && autoSaveID == activeID }
    /// The saved setup the Auto-save can be written over: where it started, unless that's Default.
    var autoSaveSource: Profile? {
        guard let id = autoSaveSourceID, id != defaultID else { return nil }
        return configs.first { $0.id == id }
    }
    func isDefault(_ id: UUID) -> Bool { id == defaultID }
    func isAutoSave(_ id: UUID) -> Bool { id == autoSaveID }

    /// A setup's name in lists. The Auto-save says where it started: "Last used (2 edit)".
    func displayName(_ p: Profile) -> String {
        guard isAutoSave(p.id), let id = autoSaveSourceID,
              let source = configs.first(where: { $0.id == id }) else { return p.name }
        return "\(p.name) (\(source.name) edit)"
    }

    /// While the Auto-save is checked and sounds the same as a saved setup (Default too; the one it
    /// started from first), that setup is checked instead and the Auto-save goes: it holds nothing
    /// that setup doesn't. Returns the setup checked.
    mutating func checkSetupLikeAutoSave() -> Profile? {
        guard isAutoSaveChecked, let a = autoSave else { return nil }
        let saved = configs.filter { $0.id != a.id }
        guard let match = saved.first(where: { $0.id == autoSaveSourceID && $0.sameSettings(as: a) })
                ?? saved.first(where: { $0.sameSettings(as: a) }) else { return nil }
        configs.removeAll { $0.id == a.id }
        autoSaveID = nil
        autoSaveSourceID = nil
        activeID = match.id
        return match
    }
}

/// Setups per output, the gain, the distortion guard and persistence.
///
/// The settings in use (`current`) are the current output's checked setup. Changes made to them
/// are saved as they are made, into the output's Auto-save (see `OutputConfigs`).
@MainActor
final class AppModel: ObservableObject {

    static let shared = AppModel()

    private let log = Logger(subsystem: "com.hreinsson.SoundMaXXer", category: "model")

    /// Setups, per output.
    @Published var outputs: [OutputConfigs] { didSet { scheduleSave() } }
    /// The settings in use: the current output's checked setup (same id), as changed.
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
    /// A fresh install starts with the parametric EQ on (everything else as in Default): the first
    /// output seen gets it as its Last used. Later outputs start on Default.
    private var parametricOnForFirstOutput = false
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
    /// Each output's kind and place among the outputs of its kind, which pick its color. Given
    /// when an output is first seen; kept.
    @Published private(set) var outputSlots: [String: OutputSlot] { didSet { scheduleSave() } }
    /// Groups from before setups per output that had no output. They join the first output seen
    /// (the one in use first, checked), so nothing is lost.
    private var legacyGroups: [Profile]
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
        /// The settings in use. Missing in files from before manual saving.
        var current: Profile?
        var outputUID: String
        var outputName: String
        /// Outputs build 5 doesn't ask about ("Not now"); written empty, every output has setups.
        var declined: [String]
        var legacyGroups: [Profile]
        /// Missing in files from before output colors.
        var slots: [String: OutputSlot]?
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
            outputs = o.outputs.filter { !$0.configs.isEmpty }.map(Self.withDefault)
            current = o.current ?? o.unsaved
            outputUID = o.outputUID
            outputName = o.outputName
            legacyGroups = o.legacyGroups
            outputSlots = o.slots ?? [:]
        } else {
            // From groups: each group's outputs get it as their setup; the groups with no output
            // join the first output seen, the one in use first.
            let groups = s?.profiles ?? []
            let inUse = groups.first { $0.id == s?.activeID } ?? groups.first
            var outs: [OutputConfigs] = []
            for g in groups {
                for pin in g.pinnedOutputs where !outs.contains(where: { $0.uid == pin.uid }) {
                    var c = g
                    c.pinnedOutputs = []
                    c.name = Self.configName(fromGroup: g.name, taken: [])
                    outs.append(Self.withDefault(OutputConfigs(uid: pin.uid, name: pin.name, configs: [c], activeID: c.id)))
                }
            }
            outputs = outs
            current = inUse.map { var p = $0; p.pinnedOutputs = []; return p } ?? Self.defaultSetup()
            outputUID = ""
            outputName = ""
            outputSlots = [:]
            let unpinned = groups.filter { $0.pinnedOutputs.isEmpty }
            legacyGroups = unpinned.filter { $0.id == inUse?.id } + unpinned.filter { $0.id != inUse?.id }
            if !groups.isEmpty {
                log.notice("moved \(groups.count) group(s) to setups: \(outs.count) output(s), \(self.legacyGroups.count) waiting")
            }
        }
        parametricOnForFirstOutput = fresh && outputs.isEmpty
        if parametricOnForFirstOutput { current = Self.withParametricOn(current) }
        settleAtLaunch()
        io.onEngine = { [weak self] _ in self?.lastBands = nil; self?.profilesChanged() }
        io.start()
        profilesChanged()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            Task { @MainActor in AppModel.shared.tick() }
        }
    }

    /// The settings in use at launch: the current output's checked setup. Settings in use that no
    /// setup has (build 5's unsaved changes, or an output it wasn't asked to save for) become the
    /// output's Auto-save, if it has none.
    private func settleAtLaunch() {
        guard !outputUID.isEmpty else { return }
        let o = outputIndex ?? addOutput(uid: outputUID, name: outputName)
        let checked = outputs[o].active
        if outputs[o].autoSaveID == nil, !current.sameSettings(as: checked) {
            log.notice("settings in use at launch -> Auto-save for \(self.outputName, privacy: .public)")
            startAutoSave(o)
        } else {
            current = checked
        }
    }

    // MARK: - Settings in use

    /// The current output's setups.
    var currentOutput: OutputConfigs? { outputs.first { $0.uid == outputUID } }

    private var outputIndex: Int? { outputs.firstIndex { $0.uid == outputUID } }

    /// The settings in use (`current`): what every control edits. Changes are saved as they are
    /// made (see `edit`).
    var active: Profile {
        get { current }
        set { edit(newValue) }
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

    /// The current output's checked setup, as saved.
    var checkedConfig: Profile? { currentOutput?.active }

    var activeBinding: Binding<Profile> {
        Binding(get: { self.active }, set: { self.active = $0 })
    }

    var outputRate: Double { io.dsp?.outputRate ?? io.sampleRate }

    /// Loads a built-in setup into the settings in use: its EQs, gain settings and crossfeed. It
    /// goes into the Auto-save like any change. Turns the EQ on, so it is heard.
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

    // MARK: - Setups per output

    static let defaultName = "Default"
    /// The Auto-save's name.
    static let autoSaveName = "Last used"

    /// Default: flat, with every EQ and crossfeed off.
    static func defaultSetup(id: UUID = UUID()) -> Profile {
        var p = Profile(name: defaultName)
        p.id = id
        for i in p.layers.indices { p.layers[i].enabled = false }
        return p
    }

    private static func withParametricOn(_ p: Profile) -> Profile {
        var p = p
        if let i = p.layers.firstIndex(where: { $0.kind == .parametric }) { p.layers[i].enabled = true }
        return p
    }

    /// Gives an output Default, first and as it should be (an older build could have changed it),
    /// and drops ids that point at no setup.
    private static func withDefault(_ o: OutputConfigs) -> OutputConfigs {
        var o = o
        let d = defaultSetup(id: o.defaultID ?? UUID())
        o.configs.removeAll { $0.id == d.id }
        o.configs.insert(d, at: 0)
        o.defaultID = d.id
        if let i = o.configs.firstIndex(where: { $0.id == o.autoSaveID }) {
            o.configs[i].name = autoSaveName
        } else {
            o.autoSaveID = nil
            o.autoSaveSourceID = nil
        }
        if let s = o.autoSaveSourceID, !o.configs.contains(where: { $0.id == s }) { o.autoSaveSourceID = nil }
        if !o.configs.contains(where: { $0.id == o.activeID }) { o.activeID = d.id }
        _ = o.checkSetupLikeAutoSave()
        return o
    }

    /// An output seen for the first time: Default, checked. Groups from before setups per output
    /// join the first one, the group that was in use checked.
    @discardableResult
    private func addOutput(uid: String, name: String) -> Int {
        let d = Self.defaultSetup()
        var o = OutputConfigs(uid: uid, name: name, configs: [d], activeID: d.id, defaultID: d.id)
        for var g in legacyGroups {
            g.name = Self.configName(fromGroup: g.name, taken: o.configs.map(\.name))
            o.configs.append(g)
        }
        if let first = legacyGroups.first { o.activeID = first.id }
        legacyGroups = []
        outputs.append(o)
        log.notice("new output \(name, privacy: .public)")
        return outputs.count - 1
    }

    /// A change to the settings in use. On the Auto-save it is saved there; on a saved setup
    /// (Default too) it starts the Auto-save from that setup, replacing what the Auto-save held.
    private func edit(_ p: Profile) {
        current = p
        guard let o = outputIndex else { return }
        if outputs[o].isAutoSaveChecked {
            guard let i = outputs[o].configs.firstIndex(where: { $0.id == current.id }) else { return }
            var a = current
            a.pinnedOutputs = []
            outputs[o].configs[i] = a
        } else {
            guard !current.sameSettings(as: outputs[o].active) else { return }
            startAutoSave(o)
        }
        checkSetupLikeAutoSave(o)
    }

    /// `OutputConfigs.checkSetupLikeAutoSave`. On the output in use the settings in use take that
    /// setup's id and name but keep their layers (same sound), so the screen stays on the EQ being
    /// edited.
    private func checkSetupLikeAutoSave(_ o: Int) {
        guard let match = outputs[o].checkSetupLikeAutoSave() else { return }
        if outputs[o].uid == outputUID {
            var c = current
            c.id = match.id
            c.name = match.name
            current = c
        }
        log.notice("Last used is \(match.name, privacy: .public) again for \(self.outputs[o].name, privacy: .public)")
    }

    /// Puts the settings in use into the output's Auto-save (made if there is none), started from
    /// the checked setup, and checks it.
    private func startAutoSave(_ o: Int) {
        // Layer ids stay, so the screen stays on the EQ being edited.
        setAutoSave(o, to: current, from: outputs[o].active.id)
    }

    /// Makes `p` the Auto-save of output `o` (the output in use), made if there is none, started
    /// from setup `source`; checks and loads it.
    private func setAutoSave(_ o: Int, to p: Profile, from source: UUID?) {
        var a = p
        a.id = outputs[o].autoSaveID ?? UUID()
        a.name = Self.autoSaveName
        a.pinnedOutputs = []
        if let i = outputs[o].configs.firstIndex(where: { $0.id == a.id }) {
            outputs[o].configs[i] = a
        } else {
            outputs[o].configs.insert(a, at: min(1, outputs[o].configs.count))
        }
        outputs[o].autoSaveID = a.id
        outputs[o].autoSaveSourceID = source
        outputs[o].activeID = a.id
        current = a
        log.notice("\(a.name, privacy: .public) for \(self.outputName, privacy: .public)")
    }

    /// A new setup's default name: just a number, the lowest n with none of "n", "EQ n" and
    /// "Config n" in `taken`, so it follows older names. (Setups saved before keep those.)
    static func nextConfigName(taken: [String]) -> String {
        let taken = Set(taken)
        var n = 1
        while ["\(n)", "EQ \(n)", "Config \(n)"].contains(where: taken.contains) { n += 1 }
        return "\(n)"
    }

    /// A group's name as a setup: "Group n" (or the old "Default") becomes the next number;
    /// a name the user gave is kept.
    private static func configName(fromGroup name: String, taken: [String]) -> String {
        let numbered = name.hasPrefix("Group ") && Int(name.dropFirst(6)) != nil
        return numbered || name == "Default" ? nextConfigName(taken: taken) : name
    }

    /// Writes the Auto-save over the setup it started from (not Default), which is then checked in
    /// its place (the Auto-save goes, see `checkSetupLikeAutoSave`).
    func overwriteAutoSaveSource() {
        guard let o = outputIndex, outputs[o].isAutoSaveChecked, let src = outputs[o].autoSaveSource,
              let i = outputs[o].configs.firstIndex(where: { $0.id == src.id }) else { return }
        var c = current
        c.id = src.id
        c.name = src.name
        c.pinnedOutputs = []
        outputs[o].configs[i] = c
        log.notice("saved \(c.name, privacy: .public) for \(self.outputName, privacy: .public)")
        checkSetupLikeAutoSave(o)
    }

    /// Saves the settings in use as a new setup of the current output, and checks it. From the
    /// Auto-save it is a copy, checked in the Auto-save's place (see `checkSetupLikeAutoSave`).
    func saveAsNewConfig(named name: String) {
        guard let o = outputIndex else { return }
        var c = current
        c.id = UUID()
        c.name = Self.cleanName(name) ?? Self.nextConfigName(taken: outputs[o].configs.map(\.name))
        c.pinnedOutputs = []
        if outputs[o].isAutoSaveChecked {
            for i in c.layers.indices { c.layers[i].id = UUID() }
            outputs[o].configs.append(c)
            outputs[o].autoSaveSourceID = c.id
            checkSetupLikeAutoSave(o)
        } else {
            // Layer ids stay, so the screen stays on the EQ being edited.
            outputs[o].configs.append(c)
            outputs[o].activeID = c.id
            current = c
        }
        log.notice("saved new \(c.name, privacy: .public) for \(self.outputName, privacy: .public)")
    }

    /// The name a new setup gets by default.
    var nextConfigNameForCurrentOutput: String {
        Self.nextConfigName(taken: currentOutput?.configs.map(\.name) ?? [])
    }

    private static func cleanName(_ name: String?) -> String? {
        let n = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return n.isEmpty ? nil : n
    }

    /// Checks `id` among `uid`'s setups. For the current output it loads now, as saved.
    func selectConfig(_ id: UUID, of uid: String) {
        guard let o = outputs.firstIndex(where: { $0.uid == uid }),
              outputs[o].configs.contains(where: { $0.id == id }) else { return }
        outputs[o].activeID = id
        if uid == outputUID { current = outputs[o].active }
        checkSetupLikeAutoSave(o)
    }

    /// Uses setup `id` of another output (`uid`) on the current output, loaded now; the other
    /// output keeps its own. If the current output has a setup that sounds the same (its Auto-save
    /// only when the source is an Auto-save), that one is checked instead. Otherwise another
    /// output's Auto-save becomes the current output's Auto-save, replacing it, with no setup it
    /// started from; a saved setup is copied into the current output's setups, checked. The copy
    /// keeps its name unless the current output has one by that name, then "<name> (<other
    /// output>)" (numbered if that is taken too); another output's Default gets the next number.
    func useOnCurrentOutput(_ id: UUID, from uid: String) {
        guard let use = usePlan(id, from: uid) else { return }
        let (o, from, source) = (use.o, use.from, use.source)
        var p = source
        p.pinnedOutputs = []
        for i in p.layers.indices { p.layers[i].id = UUID() }
        switch use.plan {
        case .check(let same):
            selectConfig(same.id, of: outputUID)
            return
        case .lastUsed:
            setAutoSave(o, to: p, from: nil)
            log.notice("\(from.name, privacy: .public)'s Last used is Last used for \(self.outputName, privacy: .public)")
            return
        case .add(let name):
            p.id = UUID()
            p.name = name
        }
        outputs[o].configs.append(p)
        outputs[o].activeID = p.id
        current = p
        log.notice("\(from.name, privacy: .public)'s \(source.name, privacy: .public) -> \(p.name, privacy: .public) for \(self.outputName, privacy: .public)")
    }

    /// What `useOnCurrentOutput` does with another output's setup: check a setup here that sounds
    /// the same, make it this output's Last used, or add a copy named `name`.
    private enum UsePlan { case check(Profile), lastUsed, add(String) }

    private func usePlan(_ id: UUID, from uid: String)
        -> (o: Int, from: OutputConfigs, source: Profile, plan: UsePlan)? {
        guard uid != outputUID, let o = outputIndex,
              let from = outputs.first(where: { $0.uid == uid }),
              let source = from.configs.first(where: { $0.id == id }) else { return nil }
        let fromAutoSave = from.isAutoSave(id)
        let here = outputs[o]
        if let same = here.configs.first(where: { !here.isAutoSave($0.id) && $0.sameSettings(as: source) })
            ?? (fromAutoSave ? here.autoSave.flatMap { $0.sameSettings(as: source) ? $0 : nil } : nil) {
            return (o, from, source, .check(same))
        }
        if fromAutoSave { return (o, from, source, .lastUsed) }
        let taken = here.configs.map(\.name)
        var name = source.name
        if from.isDefault(id) {
            name = Self.nextConfigName(taken: taken)
        } else if taken.contains(source.name) {
            let base = "\(source.name) (\(from.name))"
            name = base
            var n = 2
            while taken.contains(name) { name = "\(base) \(n)"; n += 1 }
        }
        return (o, from, source, .add(name))
    }

    /// The pop-up's text before `useOnCurrentOutput`: what it will do.
    func useOnCurrentOutputMessage(_ id: UUID, from uid: String) -> String {
        guard let use = usePlan(id, from: uid) else { return "" }
        let here = outputs[use.o]
        switch use.plan {
        case .check(let same):
            return "\(outputName) already has it as “\(here.displayName(same))”, so that one is checked."
        case .lastUsed:
            return (here.autoSave == nil ? "It becomes \(outputName)'s Last used."
                    : "It replaces \(outputName)'s Last used.") + " \(use.from.name) keeps its own."
        case .add(let name):
            return "It's added to \(outputName)'s setups as “\(name)”. \(use.from.name) keeps its own."
        }
    }

    /// Adds a copy of `source` to `uid`'s setups and checks it.
    func duplicateConfig(_ source: Profile, of uid: String) {
        guard let o = outputs.firstIndex(where: { $0.uid == uid }) else { return }
        var p = source
        p.id = UUID()
        p.name = source.name + " copy"
        p.pinnedOutputs = []
        for i in p.layers.indices { p.layers[i].id = UUID() }
        outputs[o].configs.append(p)
        outputs[o].activeID = p.id
        if uid == outputUID { current = outputs[o].active }
    }

    /// Renames a saved setup (not Default or the Auto-save).
    func renameConfig(_ id: UUID, of uid: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let o = outputs.firstIndex(where: { $0.uid == uid }),
              !outputs[o].isDefault(id), !outputs[o].isAutoSave(id),
              let i = outputs[o].configs.firstIndex(where: { $0.id == id }) else { return }
        outputs[o].configs[i].name = name
        if uid == outputUID, current.id == id { current.name = name }
    }

    /// Deletes a setup (not Default). If it was checked, the setup the Auto-save started from (when
    /// deleting the Auto-save) or Default is checked and loads.
    func deleteConfig(_ id: UUID, of uid: String) {
        guard let o = outputs.firstIndex(where: { $0.uid == uid }), !outputs[o].isDefault(id) else { return }
        let source = outputs[o].isAutoSave(id) ? outputs[o].autoSaveSourceID : nil
        outputs[o].configs.removeAll { $0.id == id }
        if outputs[o].isAutoSave(id) { outputs[o].autoSaveID = nil; outputs[o].autoSaveSourceID = nil }
        if outputs[o].autoSaveSourceID == id { outputs[o].autoSaveSourceID = nil }
        if outputs[o].activeID == id {
            outputs[o].activeID = source.flatMap { s in outputs[o].configs.first { $0.id == s }?.id }
                ?? outputs[o].defaultID ?? outputs[o].configs[0].id
            if uid == outputUID { current = outputs[o].active }
        }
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

    /// The app's output changed: load the last setup used on it (Default for a new output).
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
        let isNew = !outputs.contains { $0.uid == uid }
        let o = outputs.firstIndex { $0.uid == uid } ?? addOutput(uid: uid, name: name)
        if outputs[o].name != name { outputs[o].name = name }
        // Set before the switch, so the engine never gets older settings in between.
        current = outputs[o].active
        outputName = name
        outputUID = uid
        if parametricOnForFirstOutput {
            parametricOnForFirstOutput = false
            if isNew { edit(Self.withParametricOn(current)) }
        }
        log.notice("output \(name, privacy: .public) -> \(self.current.name, privacy: .public)")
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
            outputChanged()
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
            // Older builds read the settings in use as their only group.
            var group = active
            group.pinnedOutputs = []
            let s = Saved(profiles: [group], activeID: group.id, bypass: bypass, presets: presets)
            let o = SavedOutputs(outputs: outputs, unsaved: current, current: current, outputUID: outputUID, outputName: outputName,
                                 declined: [], legacyGroups: legacyGroups, slots: outputSlots)
            do {
                try JSONEncoder().encode(s).write(to: Self.stateURL, options: .atomic)
                try JSONEncoder().encode(o).write(to: Self.outputsURL, options: .atomic)
            } catch {
                log.error("save failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
