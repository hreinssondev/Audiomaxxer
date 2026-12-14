import DSPKit
import SwiftUI

/// The EQ screen: the EQ dropdown, the gain, the selected EQ's graph (with the combined curve)
/// and its controls.
struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var io: AudioIO

    @State private var selectedLayerID: UUID?
    @State private var selectedBand = 0
    @State private var sheet: Sheet?
    /// A built-in setup waiting for "Load" in its confirmation.
    @State private var loading: Premade?

    enum Sheet: Identifiable {
        case profiles, outputGuide
        /// Pick a headphone for the AutoEq tab.
        case autoEq
        case importText(layer: UUID)

        var id: String {
            switch self {
            case .profiles: "profiles"
            case .outputGuide: "outputGuide"
            case .autoEq: "autoEq"
            case .importText(let id): "import\(id)"
            }
        }
    }

    /// The selected layer; the main parametric EQ (layers[0]) unless another tab was chosen.
    private var layer: EQLayer {
        model.active.layers.first { $0.id == selectedLayerID } ?? model.active.layers[0]
    }

    /// All enabled EQs together, drawn on every graph.
    private var totalBands: [EQBand] { model.active.activeBands }

    var body: some View {
        // While the EQ is off, only the power button, the "EQ off" pill, the output status line and
        // the EQ dropdown can be touched.
        eqPage
        .overlayPreferenceValue(GraphBoundsKey.self) { anchor in
            if model.bypass, let anchor {
                GeometryReader { g in
                    let r = g[anchor]
                    eqOffButton.position(x: r.midX, y: r.midY)
                }
                .transition(.opacity)
            }
        }
        .background(Theme.background.ignoresSafeArea())
        #if DEBUG
        // For screenshots on a device: `devicectl device process launch … -- -openOutputGuide` (etc.)
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-openOutputGuide") { sheet = .outputGuide }
            if args.contains("-showGraphic") { selectedLayerID = model.active.layers.first { $0.kind.isGraphic }?.id }
            if args.contains("-showAutoEq") { selectedLayerID = model.active.layers.first { $0.kind == .autoEq }?.id }
        }
        #endif
        .onChange(of: model.activeID) { selectedLayerID = nil; selectedBand = 0 }
        .onChange(of: layer.bands.count) { selectedBand = min(selectedBand, max(layer.bands.count - 1, 0)) }
        .sheet(item: $sheet) { s in
            sheetContent(s)
                .environmentObject(model)
                .environmentObject(io)
        }
        .alert("Load \(loading?.name ?? "")?",
               isPresented: Binding(get: { loading != nil }, set: { if !$0 { loading = nil } })) {
            Button("Load") {
                if let p = loading {
                    model.load(p)
                    selectedLayerID = nil
                    selectedBand = 0
                }
                loading = nil
            }
            Button("Cancel", role: .cancel) { loading = nil }
        } message: {
            Text("Replaces \(model.active.name)'s EQs, gain and crossfeed. This can't be undone.")
        }
    }

    private var eqPage: some View {
        VStack(spacing: 12) {
            header.padding(.horizontal, 16)

            // Locks its own Save | Load while the EQ is off; the dropdown stays usable.
            LayerPicker(selected: layer.id, select: select)

            PreGainBar()
                .lockedWhileOff(model.bypass)

            EQGraph(layer: model.layerBinding(layer.id), total: totalBands, sampleRate: model.outputRate,
                    bypassed: model.bypass, selectedBand: $selectedBand)
                .frame(height: 280)
                .anchorPreference(key: GraphBoundsKey.self, value: .bounds) { $0 }
                .padding(.horizontal, 10)
                .lockedWhileOff(model.bypass)

            ScrollView {
                VStack(spacing: 14) {
                    if io.loopback { loopbackWarning }
                    panel.id(layer.id)
                }
                .padding(.horizontal, 14)
                .padding(.top, 2)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            .lockedWhileOff(model.bypass)
        }
        .padding(.top, 6)
        .background(Theme.background.ignoresSafeArea())
    }

    /// Shown on the graph while the EQ is off; tapping it (or a margin around it) turns it on.
    private var eqOffButton: some View {
        Button { model.bypass = false } label: {
            Label("EQ off", systemImage: "power")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().fill(.black.opacity(0.7)))
                .padding(20)  // tap margin
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("EQ off")
        .accessibilityHint("Turns the EQ on")
    }

    private func select(_ id: UUID) {
        guard id != layer.id else { return }
        selectedLayerID = id
        selectedBand = 0
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            StatusLine { sheet = .outputGuide }
            Spacer(minLength: 8)
            Button {
                model.bypass.toggle()
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(model.bypass ? Color.secondary : Color.black)
                    .frame(width: 42, height: 42)
                    .background(Circle().fill(model.bypass ? Theme.panel : Theme.accent))
                    .shadow(color: model.bypass ? .clear : Theme.accent.opacity(0.5), radius: 8)
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.impact(weight: .medium), trigger: model.bypass)
            .accessibilityLabel(model.bypass ? "EQ off" : "EQ on")
            Menu {
                // A plain button, not a submenu: the menu opens on its own items.
                Button { sheet = .profiles } label: {
                    Label { Text("Groups"); Text(model.active.name) } icon: { Image(systemName: "square.stack") }
                }
                ForEach(Premade.all) { p in
                    Button(p.name, systemImage: "wand.and.stars") { loading = p }
                }
                Divider()
                // Equalizer APO / ParametricEQ.txt text, into the parametric EQ.
                Button("Import", systemImage: "square.and.arrow.down") {
                    sheet = .importText(layer: model.active.layers[0].id)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 42, height: 42)
                    .background(Circle().fill(Theme.panel))
            }
            .accessibilityLabel("More")
            .lockedWhileOff(model.bypass)
        }
    }

    // MARK: - Selected layer

    @ViewBuilder private var panel: some View {
        let binding = model.layerBinding(layer.id)
        switch layer.kind {
        case .parametric:
            ParametricPanel(layer: binding, selectedBand: $selectedBand)
        case .graphic10, .graphic32:
            GraphicPanel(layer: binding)
        case .autoEq:
            AutoEqPanel(layer: layer, choose: { sheet = .autoEq }, remove: { model.clearAutoEq() })
        case .crossfeed:
            CrossfeedPanel(layer: binding)
        }
    }

    private var loopbackWarning: some View {
        Label("Audiomaxxer's own output is set to the Audiomaxxer device, so it is muted. In Control Center, choose your headphones or speaker for this app.",
              systemImage: "exclamationmark.triangle.fill")
            .font(.footnote)
            .foregroundStyle(.orange)
            .card()
    }

    // MARK: - Sheets

    @ViewBuilder private func sheetContent(_ s: Sheet) -> some View {
        switch s {
        case .profiles:
            NavigationStack { ProfilesView().doneButton() }
        case .outputGuide:
            OutputGuideView()
        case .autoEq:
            NavigationStack {
                AutoEqSearchView { model.setAutoEq($0) }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { sheet = nil } }
                }
            }
        case .importText(let id):
            ImportSheet { bands in
                model.layerBinding(id).wrappedValue.bands = bands
                select(id)
                selectedBand = 0
            }
        }
    }
}

private struct DismissButton: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View { Button("Done") { dismiss() } }
}

private extension View {
    /// Not touchable (nor read by VoiceOver) while the EQ is off.
    func lockedWhileOff(_ off: Bool) -> some View {
        allowsHitTesting(!off).accessibilityHidden(off)
    }

    func doneButton() -> some View {
        toolbar { ToolbarItem(placement: .confirmationAction) { DismissButton() } }
    }
}

// MARK: - Layer tabs

/// Which EQ is shown and edited: a dropdown button. Its popover lists the EQs and crossfeed with an
/// on/off switch each; tap a name to edit that EQ. On the first launch it
/// opens by itself. Save | Load for the selected EQ takes the other half of the row.
struct LayerPicker: View {
    @EnvironmentObject private var model: AppModel
    let selected: UUID
    var select: (UUID) -> Void
    @State private var open = false

    private var current: EQLayer { model.active.layers.first { $0.id == selected } ?? model.active.layers[0] }

    var body: some View {
        HStack(spacing: 10) {
            // While the selected EQ is off, an off switch takes the place of its dot and icon, so
            // it can be turned on here. A sibling of the dropdown button, not inside its label.
            HStack(spacing: 6) {
                if !current.enabled {
                    MiniSwitch(isOn: model.layerBinding(current.id).enabled, label: "\(current.name) on")
                        .padding(.leading, 6)
                        .transition(.opacity)
                }
                Button { open = true } label: {
                    HStack(spacing: 6) {
                        if current.enabled {
                            Circle().fill(Theme.accent).frame(width: 7, height: 7)
                            Image(systemName: Theme.icon(current.kind)).font(.caption.weight(.semibold))
                        }
                        Text(current.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(open ? 180 : 0))
                    }
                    .foregroundStyle(Color.primary.opacity(current.enabled ? 1 : 0.5))
                    .padding(.leading, current.enabled ? 12 : 0)
                    .padding(.trailing, 12)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("EQ: \(current.name), \(current.enabled ? "on" : "off")")
                .accessibilityHint("Choose which EQ to edit and turn EQs on or off")
            }
            .frame(height: 36)
            .background(Capsule().fill(Theme.panelHighlight))
            .overlay(Capsule().stroke(Theme.accent.opacity(0.7), lineWidth: 1.2))
            .popover(isPresented: $open, arrowEdge: .top) {
                LayerMenuList(selected: selected) { id in
                    select(id)
                    open = false
                }
                .environmentObject(model)
                .presentationCompactAdaptation(.popover)
            }

            // Crossfeed is only a choice of three, so there is nothing to save.
            if current.kind != .crossfeed { PresetButtons(layer: current).lockedWhileOff(model.bypass) }
        }
        .padding(.horizontal, 14)
        .task {
            // First launch: show what can be switched on, once.
            guard model.firstLaunch, !model.introDropdownShown else { return }
            model.introDropdownShown = true
            try? await Task.sleep(for: .seconds(0.6))
            open = true
        }
        #if DEBUG
        // For screenshots on a device: `devicectl device process launch … -- -openLayerPicker`
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-openLayerPicker") else { return }
            try? await Task.sleep(for: .seconds(0.6))
            open = true
        }
        #endif
    }
}

/// The dropdown's rows: icon, name, a detail and the on/off switch.
struct LayerMenuList: View {
    @EnvironmentObject private var model: AppModel
    let selected: UUID
    var choose: (UUID) -> Void
    @State private var resetting: EQLayer?
    /// The first-launch tip, shown after the first switch is flipped.
    @State private var tip = false

    private static let tipText = "Enable one or more filters at a time! They get combined as one curve at the output."

    var body: some View {
        VStack(spacing: 4) {
            ForEach(model.active.layers) { l in
                let sel = l.id == selected
                HStack(spacing: 10) {
                    Button { choose(l.id) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: Theme.icon(l.kind)).font(.subheadline.weight(.semibold))
                                .foregroundStyle(sel ? Theme.accent : .secondary)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(l.name).font(.body.weight(sel ? .semibold : .regular))
                                    .foregroundStyle(Color.primary.opacity(l.enabled ? 1 : 0.5))
                                Text(detail(l)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 8)
                        }
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    MiniSwitch(isOn: enabledBinding(l.id), label: "\(l.name) on", height: 48)
                }
                .padding(.horizontal, 12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(sel ? Theme.accent.opacity(0.12) : .clear))
                .contextMenu {
                    if l.kind == .autoEq {
                        if l.autoEq != nil {
                            Button("Remove headphone", systemImage: "xmark.circle") { model.clearAutoEq() }
                        }
                    } else {
                        Button("Reset", systemImage: "arrow.counterclockwise") { resetting = l }
                    }
                }
            }
            if tip { tipView.transition(.scale(scale: 0.9, anchor: .top).combined(with: .opacity)) }
        }
        .padding(8)
        .frame(width: 290)
        .alert("Reset \(resetting?.name ?? "")?",
               isPresented: Binding(get: { resetting != nil }, set: { if !$0 { resetting = nil } })) {
            Button("Reset", role: .destructive) {
                if let l = resetting { model.layerBinding(l.id).wrappedValue.reset() }
                resetting = nil
            }
            Button("Cancel", role: .cancel) { resetting = nil }
        } message: {
            switch resetting?.kind {
            case .parametric: Text("All bands go back to the five flat starting bands. This can't be undone.")
            case .crossfeed: Text("Crossfeed goes back to \(CrossfeedPreset.bs2bDefault.label).")
            default: Text("All bands go back to 0 dB. This can't be undone.")
            }
        }
    }

    /// A layer's switch; flipping it may show the first-launch tip.
    private func enabledBinding(_ id: UUID) -> Binding<Bool> {
        let b = model.layerBinding(id).enabled
        return Binding(get: { b.wrappedValue }, set: { b.wrappedValue = $0; switched() })
    }

    // MARK: First-launch tip

    private func switched() {
        guard model.firstLaunch, !model.introTipShown else { return }
        model.introTipShown = true
        withAnimation(.snappy(duration: 0.25)) { tip = true }
        AccessibilityNotification.Announcement(Self.tipText).post()
    }

    private var tipView: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill").font(.subheadline)
                .foregroundStyle(Theme.accent)
            Text(Self.tipText).font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.accent.opacity(0.14)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.accent.opacity(0.5), lineWidth: 1))
        .padding(.top, 4)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.snappy(duration: 0.2)) { tip = false } }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Hides this tip")
    }

    private func detail(_ l: EQLayer) -> String {
        switch l.kind {
        case .parametric:
            let n = l.bands.count
            return l.isFlat ? "\(n) bands · flat" : "\(n) bands"
        case .graphic10, .graphic32:
            return "\(l.kind == .graphic10 ? 10 : 32) bands" + (l.isFlat ? " · flat" : "")
        case .autoEq:
            return l.autoEq?.headphone ?? "No headphone chosen"
        case .crossfeed:
            let p = l.crossfeedPreset
            return "\(p.name) · \(Int(p.cutoffHz)) Hz, \(String(format: "%g", p.levelDB)) dB"
        }
    }
}

/// "10 | 32" for the graphic EQ.
struct GraphicSizePicker: View {
    @Binding var layer: EQLayer

    var body: some View {
        HStack(spacing: 2) {
            ForEach([LayerKind.graphic10, .graphic32], id: \.self) { k in
                let on = layer.kind == k
                Button {
                    withAnimation(.snappy(duration: 0.2)) { layer.setGraphicKind(k) }
                } label: {
                    Text(k == .graphic10 ? "10" : "32")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(on ? Color.black : .secondary)
                        .frame(width: 32, height: 22)
                        .background(Capsule().fill(on ? Theme.accent : .clear))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(k == .graphic10 ? "10 bands" : "32 bands")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.white.opacity(0.07)))
        .sensoryFeedback(.selection, trigger: layer.kind)
    }
}

/// A compact on/off switch that fits inside a 36 pt tab.
struct MiniSwitch: View {
    @Binding var isOn: Bool
    let label: String
    var tint: Color = Theme.accent
    /// Height of the tap area; the switch itself is 34 × 20.
    var height: CGFloat = 36

    var body: some View {
        Button {
            withAnimation(.snappy(duration: 0.18)) { isOn.toggle() }
        } label: {
            Capsule()
                .fill(isOn ? tint : Color.white.opacity(0.18))
                .frame(width: 34, height: 20)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle()
                        .fill(.white)
                        .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                        .frame(width: 16, height: 16)
                        .padding(2)
                }
                .frame(height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: isOn)
        .accessibilityRepresentation { Toggle(label, isOn: $isOn) }
    }
}

// MARK: - Status

struct StatusLine: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var io: AudioIO
    var showSetup: () -> Void

    private var receiving: Bool { model.meters?.receiving ?? false || Self.demo }
    /// For App Store screenshots: `devicectl device process launch … -- -demoStatus` shows the
    /// status as if audio were coming in through the speaker.
    #if DEBUG
    private static let demo = ProcessInfo.processInfo.arguments.contains("-demoStatus")
    #else
    private static let demo = false
    #endif

    @Environment(\.scenePhase) private var scenePhase

    /// Not chosen yet: the status line opens iOS's output picker (see RoutePicker). Not while our
    /// own output is dragged onto Audiomaxxer (`loopback`), so the session restart can free it.
    /// Not while the last extension process is ending (`coolingDown`): a choice then reaches it
    /// and fails, so a tap waits for it instead (`AudioIO.queuePicker`). An open picker stays.
    private var pickerShown: Bool {
        // Not `== .active`: the app goes inactive while iOS opens its picker, and taking the
        // picker away then cancels it (the tap only flickered).
        scenePhase != .background && io.running && !io.loopback && !io.extensionConnected && !Self.demo
            && (!io.coolingDown || io.pickerPresented)
    }

    var body: some View {
        // Chosen: the picker is no use (it shows Audiomaxxer's own output, the speaker, as
        // selected), and leaving it mounted made iOS drop Audiomaxxer. A menu ends it instead:
        // UIKit's (ReleaseMenuButton, invisible over the label). SwiftUI's Menu here lost taps
        // and needed a second one, even shielded from the meters' ~10 redraws a second.
        if io.extensionConnected && !Self.demo {
            label(icon: "chevron.down")
                .overlay {
                    ReleaseMenuButton(routeName: io.routeName, localRouteName: io.localRouteName,
                                      airPlayName: io.airPlay?.name, enabled: !io.releasing) { io.release() }
                        .accessibilityLabel("Output")
                        .accessibilityHint("AirPlay, or play without Audiomaxxer")
                }
        } else {
            Button(action: tapped) { label(icon: nil, alert: pickerShown) }
                .buttonStyle(.plain)
                .disabled(receiving)
                .overlay {
                    // Over the status line, invisible: a tap lands on iOS's own picker button.
                    if pickerShown { SystemRoutePicker().accessibilityLabel("Choose the output") }
                }
        }
    }

    /// The picker isn't over the status line. While the last extension is ending, the tap opens
    /// it as soon as that's done; otherwise it shows how to choose the output.
    private func tapped() {
        if io.coolingDown && io.running && !io.loopback && !Self.demo {
            io.queuePicker("tap while the last extension was ending")
        } else {
            showSetup()
        }
    }

    private func label(icon: String?, alert: Bool = false) -> some View {
        let s = shown
        return HStack(spacing: 6) {
            // Same footprint either way, so the text doesn't jump.
            ZStack {
                if s.busy {
                    ProgressView().controlSize(.small).tint(s.color).scaleEffect(0.7)
                } else {
                    Circle().fill(s.color).frame(width: 7, height: 7)
                        .shadow(color: s.color.opacity(0.8), radius: receiving ? 3 : 0)
                }
            }
            .frame(width: 14, height: 14)
            Text(s.text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if let icon {
                Image(systemName: icon).font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
            }
            if alert && s.alert { AlertBadge() }
        }
        .contentShape(Rectangle())
        .animation(.snappy(duration: 0.2), value: s.busy)
    }

    /// What the status line says. `busy`: a spinner instead of the dot (the app is working on it).
    /// `alert`: the "!" badge, while a tap opens the picker.
    private struct Shown {
        var text: String
        var color: Color
        var busy = false
        var alert = false
    }

    private var shown: Shown {
        if Self.demo { return Shown(text: "Processing · iPhone Speaker", color: .green) }
        if !io.running {
            // It is retried every few seconds (AudioIO.tick).
            if io.interrupted { return Shown(text: "Interrupted · Resuming…", color: .orange, busy: true) }
            if let p = io.audioProblem { return Shown(text: "\(p) · Retrying…", color: .red, busy: true) }
            return Shown(text: "Starting audio…", color: .gray, busy: true)
        }
        let color: Color = receiving ? .green : io.extensionConnected ? .yellow : .gray
        if io.fixingLoop { return Shown(text: "Fixing the output…", color: .orange, busy: true) }
        if io.releasing && io.extensionConnected {
            return Shown(text: "Switching to \(io.routeName)…", color: color, busy: true)
        }
        if let m = io.airPlayMessage { return Shown(text: m, color: color) }
        if let a = io.airPlay, !a.connected {
            return Shown(text: "Connecting to \(a.name)…", color: color, busy: true)
        }
        if let v = io.volumeMessage { return Shown(text: "\(io.routeName) · \(v)", color: color) }
        switch io.connection {
        case .connecting: return Shown(text: "Connecting…", color: .yellow, busy: true)
        case .reconnecting: return Shown(text: "Reconnecting…", color: .yellow, busy: true)
        case .chosen, .notChosen: break
        }
        if receiving { return Shown(text: "Processing · \(io.routeName)", color: .green) }
        if io.extensionConnected { return Shown(text: "Waiting for audio · \(io.routeName)", color: .yellow) }
        if let f = io.failure {
            return f.retrying || io.pickerQueued
                ? Shown(text: "Didn't connect · Trying again…", color: .orange, busy: true)
                : Shown(text: "Didn't connect · Tap to try again", color: .orange, alert: true)
        }
        if io.coolingDown || io.pickerQueued { return Shown(text: "One moment…", color: .gray, busy: true) }
        if !io.listening { return Shown(text: "Getting ready…", color: .gray, busy: true) }
        return Shown(text: "Currently not selected as output", color: .gray, alert: true)
    }
}

/// "!" cut out of a dark yellow disc, after "Currently not selected as output".
private struct AlertBadge: View {
    var body: some View {
        Circle().fill(Color(red: 0.80, green: 0.60, blue: 0.05))
            .frame(width: 17, height: 17)
            .overlay {
                Image(systemName: "exclamationmark").font(.system(size: 12, weight: .heavy))
                    .blendMode(.destinationOut)
            }
            .compositingGroup()
    }
}

/// Where the EQ graph is, so the "EQ off" pill can sit on it above everything else.
private struct GraphBoundsKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}
