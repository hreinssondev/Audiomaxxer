import DSPKit
import SwiftUI

/// The EQ screen: Save as | Load saved for the output's configs, the gain, the selected EQ's graph
/// (with the combined curve), the EQ dropdown, and the selected EQ's controls.
struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var io: AudioIO

    @State private var selectedLayerID: UUID?
    @State private var selectedBand = 0
    @State private var sheet: Sheet?
    @AppStorage(BandCard.slidersOpenKey) private var bandSlidersOpen = false
    @Environment(\.verticalSizeClass) private var heightClass

    /// The iPhone is on its side: the EQ picker and the gain move into the header, the graph takes
    /// the whole width, and the controls are a low strip under it.
    private var wide: Bool { heightClass == .compact }
    /// On its side, the panels that are tall and not used with the graph go beside it.
    private var beside: Bool { wide && (layer.kind == .autoEq || layer.kind == .crossfeed) }

    enum Sheet: Identifiable {
        case outputs, outputGuide, howToUse
        /// Pick a headphone for the AutoEq tab.
        case autoEq
        case importText(layer: UUID)

        var id: String {
            switch self {
            case .outputs: "outputs"
            case .outputGuide: "outputGuide"
            case .howToUse: "howToUse"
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
        // While the EQ is off, only the save, power and ⋯ buttons, Save as | Load saved, the
        // "EQ off" pill, the output status line and the EQ dropdown can be touched.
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
            if args.contains("-openOutputs") { sheet = .outputs }
            if args.contains("-openHowToUse") { sheet = .howToUse }
            if args.contains("-showGraphic") { selectedLayerID = model.active.layers.first { $0.kind.isGraphic }?.id }
            if args.contains("-showAutoEq") { selectedLayerID = model.active.layers.first { $0.kind == .autoEq }?.id }
        }
        #endif
        // Another config: back to its parametric EQ, unless it has the EQ being edited (the same
        // settings saved for a new output keep their ids).
        .onChange(of: model.active.id) {
            if !model.active.layers.contains(where: { $0.id == selectedLayerID }) { selectedLayerID = nil; selectedBand = 0 }
        }
        .onChange(of: layer.bands.count) { selectedBand = min(selectedBand, max(layer.bands.count - 1, 0)) }
        .sheet(item: $sheet) { s in
            sheetContent(s)
                .environmentObject(model)
                .environmentObject(io)
        }
    }

    private var eqPage: some View {
        let spacing: CGFloat = wide ? 8 : 12
        // One layout for the graph and the controls, so turning the iPhone keeps the graph.
        let content = beside ? AnyLayout(HStackLayout(spacing: spacing)) : AnyLayout(VStackLayout(spacing: spacing))
        return VStack(spacing: spacing) {
            header.padding(.horizontal, wide ? 0 : 16)

            if !wide {
                ConfigButtons()

                PreGainBar()
                    .padding(.horizontal, 14)
                    .lockedWhileOff(model.bypass)
            } else {
                warning
            }

            content {
                EQGraph(layer: model.layerBinding(layer.id), total: totalBands, sampleRate: model.outputRate,
                        bypassed: model.bypass, selectedBand: $selectedBand)
                    .frame(height: wide ? nil : 280)
                    .anchorPreference(key: GraphBoundsKey.self, value: .bounds) { $0 }
                    .padding(.horizontal, wide ? 0 : 10)
                    .lockedWhileOff(model.bypass)

                // Stays usable while the EQ is off.
                if !wide { LayerPicker(selected: layer.id, select: select).padding(.horizontal, 14) }

                if wide && !beside {
                    panel.id(layer.id).lockedWhileOff(model.bypass)
                } else {
                    scrollingPanel.frame(width: beside ? 310 : nil)
                }
            }
        }
        .padding(.top, wide ? 8 : 6)
        // The safe area keeps clear of the notch and the home bar; this is for iPhones without them.
        .padding(.horizontal, wide ? 6 : 0)
        .padding(.bottom, wide ? 4 : 0)
        .background(Theme.background.ignoresSafeArea())
    }

    private var scrollingPanel: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 14) {
                    if !wide { warning }
                    panel.id(layer.id)
                }
                .padding(.horizontal, wide ? 0 : 14)
                .padding(.top, wide ? 0 : 2)
                .padding(.bottom, wide ? 8 : 24)
            }
            .scrollIndicators(.hidden)
            // The band's frequency and gain sliders open below the fold on most iPhones.
            .onChange(of: bandSlidersOpen) { _, open in
                guard open else { return }
                withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo(BandCard.slidersID) }
            }
        }
        .lockedWhileOff(model.bypass)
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
                .frame(maxWidth: wide ? 150 : nil, alignment: .leading)
                .layoutPriority(1)
            if wide {
                // Save as | Load saved has no room here; the save button opens the same setups.
                LayerPicker(selected: layer.id, select: select).frame(width: 150)
                PreGainBar(height: 42).lockedWhileOff(model.bypass)
            } else {
                Spacer(minLength: 4)
            }
            // Save: the Your setups page (⋯ → Setups), which saves over the checked setup or as a new one.
            // Usable while the EQ is off too.
            Button { sheet = .outputs } label: {
                Image(systemName: Theme.icon(.graphic10))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 42, height: 42)
                    .background(Circle().fill(Theme.panel))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Save")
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
                Button { sheet = .outputs } label: {
                    Label { Text("Setups"); Text(outputsSubtitle) } icon: { Image(systemName: "hifispeaker") }
                }
                // Replaces Pre-made 1 (Premades.swift and AppModel.load(_:) stay, unused).
                Button("How to use", systemImage: "questionmark.circle") { sheet = .howToUse }
                Divider()
                // Equalizer APO / ParametricEQ.txt text, into the parametric EQ.
                Button("Import", systemImage: "square.and.arrow.down") {
                    sheet = .importText(layer: model.active.layers[0].id)
                }
                Divider()
                // For users reporting a problem (CarPlay, dropouts): what the audio did.
                ShareLink(item: LogFile(), preview: SharePreview(LogFile.name)) {
                    Label("Share log", systemImage: "square.and.arrow.up")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 42, height: 42)
                    .background(Circle().fill(Theme.panel))
            }
            .accessibilityLabel("More")   // usable while the EQ is off too
        }
    }

    /// "EQ 1 · AirPods Pro", or "Not saved for AirPods Pro".
    private var outputsSubtitle: String {
        if let o = model.currentOutput { return "\(o.active.name) · \(o.name)" }
        return model.outputUID.isEmpty ? "" : "Not saved for \(model.outputName)"
    }

    // MARK: - Selected layer

    @ViewBuilder private var panel: some View {
        let binding = model.layerBinding(layer.id)
        switch layer.kind {
        case .parametric:
            ParametricPanel(layer: binding, selectedBand: $selectedBand, wide: wide)
        case .graphic10, .graphic32:
            GraphicPanel(layer: binding, wide: wide)
        case .autoEq:
            AutoEqPanel(layer: layer, choose: { sheet = .autoEq }, remove: { model.clearAutoEq() })
        case .crossfeed:
            CrossfeedPanel(layer: binding)
        }
    }

    /// What keeps the EQ from being heard, if anything, and what to do about it.
    @ViewBuilder private var warning: some View {
        if io.loopback {
            warningCard("Audiomaxxer's own output is set to the Audiomaxxer device, so it is muted. In Control Center, choose your headphones or speaker for this app.",
                        icon: "exclamationmark.triangle.fill")
        } else if io.silentOnCarPlay {
            warningCard("iOS doesn't let Audiomaxxer work with CarPlay. To hear your music in the car, tap the status line at the top and choose Play without Audiomaxxer.",
                        icon: "car.fill")
        }
    }

    private func warningCard(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.footnote)
            .foregroundStyle(.orange)
            .card()
    }

    // MARK: - Sheets

    @ViewBuilder private func sheetContent(_ s: Sheet) -> some View {
        switch s {
        case .outputs:
            NavigationStack { OutputsView().doneButton() }
        case .outputGuide:
            OutputGuideView()
        case .howToUse:
            NavigationStack { HowToUseView().doneButton() }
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
/// opens by itself. It takes the whole row (Save | Load per EQ was removed: setups are the only saving).
struct LayerPicker: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: Store
    let selected: UUID
    var select: (UUID) -> Void
    @State private var open = false
    /// The first-launch tip, shown above the dropdown (outside its menu) after the first switch
    /// in the menu is flipped, until the menu closes.
    @State private var tip = false
    @Environment(\.verticalSizeClass) private var heightClass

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
                // No tip on its side: there is no room above the dropdown.
                LayerMenuList(selected: selected, tip: $tip, tipFits: heightClass != .compact) { id in
                    select(id)
                    open = false
                }
                .environmentObject(model)
                .presentationCompactAdaptation(.popover)
            }

        }
        // Just above the menu (which opens below the dropdown), over the graph's bottom edge: hung
        // from a zero-height line along the dropdown's top.
        .overlay(alignment: .top) {
            Color.clear.frame(height: 0)
                .overlay(alignment: .bottom) {
                    if tip && open {
                        FirstLaunchTip()
                            .padding(.bottom, 8)
                            .transition(.scale(scale: 0.9, anchor: .bottom).combined(with: .opacity))
                    }
                }
        }
        .onChange(of: open) { if !open { tip = false } }
        .task(id: store.access) {
            // First launch: show what can be switched on, once. Not over the paywall.
            guard store.access == .unlocked, model.firstLaunch, !model.introDropdownShown else { return }
            model.introDropdownShown = true
            try? await Task.sleep(for: .seconds(0.6))
            open = true
        }
        #if DEBUG
        // For screenshots on a device: `devicectl device process launch … -- -openLayerPicker`
        // (add `-showTip` for the first-launch tip above it)
        .task {
            let args = ProcessInfo.processInfo.arguments
            guard args.contains("-openLayerPicker") else { return }
            try? await Task.sleep(for: .seconds(0.6))
            open = true
            guard args.contains("-showTip") else { return }
            try? await Task.sleep(for: .seconds(0.4))
            withAnimation(.snappy(duration: 0.25)) { tip = true }
        }
        #endif
    }
}

/// The first-launch tip: the EQs add up. Shown above the EQ dropdown's menu, over the graph, so it
/// is opaque; the menu's width. A tap outside the menu closes the menu, and the tip with it.
private struct FirstLaunchTip: View {
    static let text = "Enable one or more filters at a time! They get combined as one curve at the output."

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill").font(.subheadline)
                .foregroundStyle(Theme.accent)
            Text(Self.text).font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: 290)
        .background(shape.fill(Theme.background).overlay(shape.fill(Theme.accent.opacity(0.14))))
        .overlay(shape.stroke(Theme.accent.opacity(0.5), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

/// The dropdown's rows: icon, name, a detail and the on/off switch.
struct LayerMenuList: View {
    @EnvironmentObject private var model: AppModel
    let selected: UUID
    /// The first-launch tip, shown by `LayerPicker` above the menu after the first switch is flipped.
    @Binding var tip: Bool
    var tipFits = true
    var choose: (UUID) -> Void
    @State private var resetting: EQLayer?

    var body: some View {
        // Scrolls when the popover gets less room than the rows need; no bounce when they fit.
        ScrollView {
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
            }
            .padding(8)
        }
        .scrollBounceBehavior(.basedOnSize)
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
        guard tipFits, model.firstLaunch, !model.introTipShown else { return }
        model.introTipShown = true
        withAnimation(.snappy(duration: 0.25)) { tip = true }
        AccessibilityNotification.Announcement(FirstLaunchTip.text).post()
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
                        .frame(width: 32, height: 20)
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
    /// For App Store screenshots (see Demo).
    private static let demo = Demo.on

    @Environment(\.scenePhase) private var scenePhase
    /// "Change Output" was chosen: iOS's picker is mounted until it closes (see RoutePicker).
    @State private var changingOutput = false

    /// Not chosen yet: the status line opens iOS's output picker (see RoutePicker). Not while our
    /// own output is dragged onto Audiomaxxer (`loopback`), so the session restart can free it.
    private var pickerShown: Bool {
        // Not `== .active`: the app goes inactive while iOS opens its picker, and taking the
        // picker away then cancels it (the tap only flickered).
        scenePhase != .background && io.running && !io.loopback && !io.extensionConnected && !Self.demo
    }

    var body: some View {
        status
            .overlay {
                // Outside the if below: choosing another output there ends Audiomaxxer, and the
                // picker must not go while it is still open.
                if changingOutput {
                    SystemRoutePicker(openNow: true) { changingOutput = false }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { changingOutput = false }
            }
    }

    @ViewBuilder private var status: some View {
        // Chosen: the picker isn't kept mounted (it shows Audiomaxxer's own output, the speaker,
        // as selected, and leaving it mounted made iOS drop Audiomaxxer); "Change Output" mounts
        // it for one opening only. A menu ends Audiomaxxer instead:
        // UIKit's (ReleaseMenuButton, invisible over the label). SwiftUI's Menu here lost taps
        // and needed a second one, even shielded from the meters' ~10 redraws a second.
        if io.extensionConnected && !Self.demo {
            label(icon: "chevron.down")
                .overlay {
                    ReleaseMenuButton(routeName: io.routeName, localRouteName: io.localRouteName,
                                      airPlayName: io.airPlay?.name, enabled: !io.releasing,
                                      changeOutput: { changingOutput = true }) { io.release() }
                        .accessibilityLabel("Output")
                        .accessibilityHint("AirPlay, change the output, or play without Audiomaxxer")
                }
        } else {
            Button { showSetup() } label: { label(icon: nil, alert: pickerShown) }
                .buttonStyle(.plain)
                .disabled(receiving)
                .overlay {
                    // Over the status line, invisible: a tap lands on iOS's own picker button.
                    if pickerShown { SystemRoutePicker().accessibilityLabel("Choose the output") }
                }
        }
    }

    @ViewBuilder private func label(icon: String?, alert: Bool = false) -> some View {
        if alert && !io.releasing { callout } else { line(icon: icon) }
    }

    /// Not chosen yet ("Select Audiomaxxer as the output"): a pulsing yellow pill the height of
    /// the header's buttons, with a "!" and the text on up to two lines.
    private var callout: some View {
        let shape = RoundedRectangle(cornerRadius: 21, style: .continuous)
        let chosen = text == Self.notChosen
        return HStack(spacing: 7) {
            AlertBadge(size: 20)
            Group {
                if chosen {
                    // Broken where it reads best; the pill is too narrow for "Audiomaxxer as the
                    // output". The name in yellow, the rest white.
                    Text("Select \(Text("Audiomaxxer").foregroundStyle(AlertBadge.light))\nas the output")
                } else {
                    Text(text)
                }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            // Its own width, or the header squeezes it into "Audiomaxxer…".
            .fixedSize(horizontal: chosen, vertical: true)
        }
        .padding(.leading, 8)
        .padding(.trailing, 11)
        .padding(.vertical, 4)
        .frame(minHeight: 42)
        // The whole pill pulses: fill, outline and glow brighten, and it swells a little.
        .phaseAnimator([false, true]) { pill, lit in
            pill.background(shape.fill(AlertBadge.yellow.opacity(lit ? 0.26 : 0.12)))
                .overlay(shape.stroke(AlertBadge.yellow.opacity(lit ? 1 : 0.6), lineWidth: 1.2))
                .shadow(color: AlertBadge.yellow.opacity(lit ? 0.55 : 0.1), radius: lit ? 9 : 3)
                .scaleEffect(lit ? 1.03 : 0.98)
        } animation: { _ in .easeInOut(duration: 0.8) }
        .contentShape(shape)
    }

    private func line(icon: String?) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
                .shadow(color: color.opacity(0.8), radius: receiving ? 3 : 0)
            // A new id per text: a changed text starts over at its beginning.
            MarqueeText(text: text).font(.caption).foregroundStyle(.secondary).id(text)
            if io.releasing {
                ReleaseSpinner()   // "Play without Audiomaxxer" under way; the "!" comes after
            } else if let icon {
                Image(systemName: icon).font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
            }
        }
        .contentShape(Rectangle())
    }

    private var color: Color {
        if !io.running && !Self.demo { return .red }
        if receiving { return .green }
        if io.silentOnCarPlay { return .orange }
        return io.extensionConnected ? .yellow : .gray
    }

    private var text: String {
        if Self.demo { return "Processing · iPhone Speaker" }
        if !io.running { return io.status }
        if io.releasing && io.extensionConnected { return "Switching to \(io.routeName)…" }
        if let m = io.airPlayMessage { return m }
        if let a = io.airPlay, !a.connected { return "Connecting to \(a.name)…" }
        if let v = io.volumeMessage { return "\(io.routeName) · \(v)" }
        if receiving { return "Processing · \(io.routeName)" }
        if io.silentOnCarPlay { return "No EQ on CarPlay" }
        if io.extensionConnected { return "Waiting for audio · \(io.routeName)" }
        return Self.notChosen
    }

    private static let notChosen = "Select Audiomaxxer as the output"
}

/// "!" cut out of a dark yellow disc, before "Select Audiomaxxer as the output" (the pill
/// around them pulses).
private struct AlertBadge: View {
    static let yellow = Color(red: 0.80, green: 0.60, blue: 0.05)
    /// For text on the dark background.
    static let light = Color(red: 1.0, green: 0.83, blue: 0.30)
    var size: CGFloat = 17

    var body: some View {
        Circle().fill(Self.yellow)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: "exclamationmark").font(.system(size: size * 0.7, weight: .heavy))
                    .blendMode(.destinationOut)
            }
            .compositingGroup()
    }
}

/// Turns in the "!" badge's place while "Play without Audiomaxxer" is under way.
private struct ReleaseSpinner: View {
    var body: some View {
        TimelineView(.animation) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
            Circle().trim(from: 0, to: 0.72)
                .stroke(AlertBadge.yellow, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                .frame(width: 13, height: 13)
                .rotationEffect(.degrees(turn * 360))
        }
        .frame(width: 17, height: 17)
        .accessibilityHidden(true)
    }
}

/// One line of text. When it doesn't fit, it slides left after a few seconds to show its end,
/// then back to its start, where it rests a while before the next pass.
private struct MarqueeText: View {
    let text: String

    @State private var fullWidth: CGFloat = 0
    @State private var boxWidth: CGFloat = 0
    @State private var offset: CGFloat = 0
    @State private var place = Place.start
    private enum Place { case start, moving, end }

    private var overflow: CGFloat { max(0, (fullWidth - boxWidth).rounded(.up)) }

    var body: some View {
        // Takes the width a truncated line would get; the whole text slides on top of it.
        Text(text).lineLimit(1).hidden()
            .overlay(alignment: .leading) {
                Text(text).lineLimit(1).fixedSize()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { fullWidth = $0 }
                    .offset(x: offset)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { boxWidth = $0 }
            .mask { fadeEdges }
            .task(id: overflow) { await run() }
    }

    /// Hidden parts fade out at the edge they're cut at.
    private var fadeEdges: some View {
        let fade: CGFloat = overflow > 1 ? 10 : 0
        return HStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: place == .start ? 0 : fade)
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: place == .end ? 0 : fade)
        }
    }

    private func run() async {
        if offset != 0 || place != .start {
            withAnimation(.easeInOut(duration: 0.3)) { offset = 0; place = .start }
        }
        let distance = overflow
        guard distance > 1 else { return }
        let slide = Double(distance / 30)   // 30 pt a second
        var rest = 3.0                      // first pass after 3 s, then every 6 s
        do {
            while true {
                try await Task.sleep(for: .seconds(rest))
                withAnimation(.easeOut(duration: 0.2)) { place = .moving }
                withAnimation(.linear(duration: slide)) { offset = -distance }
                try await Task.sleep(for: .seconds(slide))
                withAnimation(.easeIn(duration: 0.2)) { place = .end }
                try await Task.sleep(for: .seconds(1.5))
                withAnimation(.easeInOut(duration: 0.5)) { offset = 0; place = .start }
                try await Task.sleep(for: .seconds(0.5))
                rest = 6
            }
        } catch {}   // cancelled: the text or its room changed
    }
}

/// Where the EQ graph is, so the "EQ off" pill can sit on it above everything else.
private struct GraphBoundsKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}
