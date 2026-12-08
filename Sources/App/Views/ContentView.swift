import DSPKit
import SwiftUI

/// Two pages. The EQ page: layer tabs, the selected layer's graph and its controls (layer 1 is the
/// 5-band parametric EQ). Pull up past its bottom and the output page (`OutputView`) slides up
/// with the combined response, levels, preamp and output; pull down at its top to come back.
struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var io: AudioIO

    @State private var selectedLayerID: UUID?
    @State private var selectedBand = 0
    @State private var sheet: Sheet?
    /// The output page is up.
    @State private var outputShown = false
    /// How far the EQ page is pulled past its bottom; the output page peeks this much.
    @State private var pull: CGFloat = 0

    enum Sheet: Identifiable {
        case profiles, diagnostics, setup
        /// Pick a headphone for the AutoEq tab.
        case autoEq
        case importText(layer: UUID)

        var id: String {
            switch self {
            case .profiles: "profiles"
            case .diagnostics: "diagnostics"
            case .setup: "setup"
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
        GeometryReader { g in
            let screen = g.size.height + g.safeAreaInsets.top + g.safeAreaInsets.bottom
            ZStack(alignment: .top) {
                eqPage
                    .scaleEffect(outputShown ? 0.92 : 1)
                    .opacity(outputShown ? 0.4 : 1)
                    .allowsHitTesting(!outputShown)
                    .accessibilityHidden(outputShown)

                OutputView(peek: outputShown ? 0 : pull, back: { showOutput(false) },
                           edit: { id in select(id); showOutput(false) })
                    .offset(y: outputShown ? 0 : screen - pull)
                    .opacity(outputShown || pull > 0.5 ? 1 : 0)
                    .allowsHitTesting(outputShown)
                    .accessibilityHidden(!outputShown)
            }
        }
        .background(Theme.background.ignoresSafeArea())
        #if DEBUG
        // For screenshots on a device: `devicectl device process launch … -showOutputPage`
        .onAppear { if ProcessInfo.processInfo.arguments.contains("-showOutputPage") { outputShown = true } }
        #endif
        .onChange(of: model.activeID) { selectedLayerID = nil; selectedBand = 0 }
        .onChange(of: layer.bands.count) { selectedBand = min(selectedBand, max(layer.bands.count - 1, 0)) }
        .sheet(item: $sheet) { s in
            sheetContent(s)
                .environmentObject(model)
                .environmentObject(io)
        }
    }

    private var eqPage: some View {
        VStack(spacing: 12) {
            header.padding(.horizontal, 16)

            LayerPicker(selected: layer.id, select: select)

            EQGraph(layer: model.layerBinding(layer.id), total: totalBands, sampleRate: model.outputRate,
                    bypassed: model.bypass, selectedBand: $selectedBand)
                .frame(height: 280)
                .padding(.horizontal, 10)

            ScrollView {
                VStack(spacing: 14) {
                    if io.loopback { loopbackWarning }
                    panel.id(layer.id)
                    outputHint
                }
                .padding(.horizontal, 14)
                .padding(.top, 2)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.always, axes: .vertical)
            .onScrollGeometryChange(for: CGFloat.self) { g in
                let bottom = max(g.contentSize.height + g.contentInsets.bottom - g.containerSize.height,
                                 -g.contentInsets.top)
                return g.contentOffset.y - bottom
            } action: { _, v in
                pull = max(0, v)
            }
            .onScrollPhaseChange { old, new in
                if old == .interacting, new != .interacting, pull > OutputView.threshold { showOutput(true) }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: pull > OutputView.threshold) { _, armed in armed }
        }
        .padding(.top, 6)
    }

    /// The end of the EQ page: shows how to reach the output page (or tap it).
    private var outputHint: some View {
        let armed = pull > OutputView.threshold
        return Button { showOutput(true) } label: {
            VStack(spacing: 2) {
                Image(systemName: "chevron.compact.up").font(.title2)
                Text(armed ? "Release for combined output" : "Combined output").font(.caption.weight(.semibold))
            }
            .foregroundStyle(armed ? Theme.accent : .secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, 6)
            .padding(.bottom, 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show combined output")
    }

    private func showOutput(_ on: Bool) {
        withAnimation(.spring(response: 0.55, dampingFraction: 0.9)) { outputShown = on }
    }

    private func select(_ id: UUID) {
        guard id != layer.id else { return }
        selectedLayerID = id
        selectedBand = 0
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Menu {
                    Picker("Profile", selection: $model.activeID) {
                        ForEach(model.profiles) { Text($0.name).tag($0.id) }
                    }
                    Divider()
                    Button("New profile", systemImage: "plus") {
                        model.addProfile(named: model.nextProfileName)
                    }
                    Button("Manage profiles…", systemImage: "list.bullet") { sheet = .profiles }
                } label: {
                    HStack(spacing: 6) {
                        Text(model.active.name).font(.title2.weight(.bold)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.footnote.weight(.bold)).foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.primary)
                }
                StatusLine { sheet = .setup }
            }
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
                Button("Profiles", systemImage: "person.2") { sheet = .profiles }
                Button("Diagnostics", systemImage: "waveform.path.ecg") { sheet = .diagnostics }
                Button("Setup", systemImage: "questionmark.circle") { sheet = .setup }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 42, height: 42)
                    .background(Circle().fill(Theme.panel))
            }
            .accessibilityLabel("More")
        }
    }

    // MARK: - Selected layer

    @ViewBuilder private var panel: some View {
        let binding = model.layerBinding(layer.id)
        switch layer.kind {
        case .parametric:
            ParametricPanel(layer: binding, selectedBand: $selectedBand) {
                sheet = .importText(layer: layer.id)
            }
        case .graphic10, .graphic32:
            GraphicPanel(layer: binding)
        case .autoEq:
            AutoEqPanel(layer: layer, choose: { sheet = .autoEq }, remove: { model.clearAutoEq() })
        }
    }

    private var loopbackWarning: some View {
        Label("MobileDSP's own output is set to the MobileDSP device, so it is muted. In Control Center, choose your headphones or speaker for this app.",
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
        case .diagnostics:
            NavigationStack { DiagnosticsView().doneButton() }
        case .setup:
            SetupView()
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
    func doneButton() -> some View {
        toolbar { ToolbarItem(placement: .confirmationAction) { DismissButton() } }
    }
}

// MARK: - Layer tabs

/// Which EQ is shown and edited: a dropdown button. Its popover lists the three EQs (parametric,
/// graphic, AutoEq) with an on/off switch each; tap a name to edit that EQ. With the graphic EQ
/// selected, its 10/32 band choice sits to the right of the button.
struct LayerPicker: View {
    @EnvironmentObject private var model: AppModel
    let selected: UUID
    var select: (UUID) -> Void
    @State private var open = false

    private var current: EQLayer { model.active.layers.first { $0.id == selected } ?? model.active.layers[0] }

    var body: some View {
        HStack(spacing: 10) {
            Button { open = true } label: {
                HStack(spacing: 9) {
                    Circle()
                        .fill(current.enabled ? Theme.accent : .clear)
                        .overlay(Circle().stroke(current.enabled ? Theme.accent : .secondary, lineWidth: 1.5))
                        .frame(width: 7, height: 7)
                    Image(systemName: Theme.icon(current.kind)).font(.caption.weight(.semibold))
                    Text(current.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .foregroundStyle(Color.primary.opacity(current.enabled ? 1 : 0.5))
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(Capsule().fill(Theme.panelHighlight))
                .overlay(Capsule().stroke(Theme.accent.opacity(0.7), lineWidth: 1.2))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("EQ: \(current.name), \(current.enabled ? "on" : "off")")
            .accessibilityHint("Choose which EQ to edit and turn EQs on or off")
            .popover(isPresented: $open, arrowEdge: .top) {
                LayerMenuList(selected: selected) { id in
                    select(id)
                    open = false
                }
                .environmentObject(model)
                .presentationCompactAdaptation(.popover)
            }

            Spacer(minLength: 0)

            if current.kind.isGraphic {
                GraphicSizePicker(layer: model.layerBinding(current.id))
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 14)
        .animation(.snappy(duration: 0.2), value: current.kind.isGraphic)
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
                    MiniSwitch(isOn: model.layerBinding(l.id).enabled, label: "\(l.name) on", height: 48)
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
        .frame(width: 290)
        .alert("Reset \(resetting?.name ?? "")?",
               isPresented: Binding(get: { resetting != nil }, set: { if !$0 { resetting = nil } })) {
            Button("Reset", role: .destructive) {
                if let l = resetting { model.layerBinding(l.id).wrappedValue.reset() }
                resetting = nil
            }
            Button("Cancel", role: .cancel) { resetting = nil }
        } message: {
            Text(resetting?.kind == .parametric ? "All bands go back to the five flat starting bands. This can't be undone."
                                                : "All bands go back to 0 dB. This can't be undone.")
        }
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

// MARK: - Status, preamp, output

struct StatusLine: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var io: AudioIO
    var showSetup: () -> Void

    private var receiving: Bool { model.meters?.receiving ?? false }

    var body: some View {
        Button(action: showSetup) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                    .shadow(color: color.opacity(0.8), radius: receiving ? 3 : 0)
                Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .disabled(receiving)
    }

    private var color: Color {
        if !io.running { return .red }
        if receiving { return .green }
        return io.extensionConnected ? .yellow : .gray
    }

    private var text: String {
        if !io.running { return io.status }
        if receiving { return "Processing · \(io.routeName)" }
        if io.extensionConnected { return "Waiting for audio · \(io.routeName)" }
        return "Not selected as output · Setup"
    }
}

struct OutputCard: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var io: AudioIO

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "hifispeaker.fill").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("OUTPUT").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    Text(io.routeName).font(.subheadline).lineLimit(1)
                }
            }
            Toggle(isOn: Binding(get: { model.isPinnedToCurrentOutput },
                                 set: { model.setPinnedToCurrentOutput($0) })) {
                Text("Use “\(model.active.name)” for this output").font(.subheadline)
            }
            .tint(Theme.accent)
            .disabled(io.routeUID.isEmpty)
            Text("MobileDSP switches to this profile when the output connects again.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .card()
    }
}

struct LevelMeter: View {
    var db: Double
    var body: some View {
        GeometryReader { g in
            let frac = min(max((db + 60) / 60, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.1))
                Capsule().fill(db > -0.5 ? Color.orange : Theme.accent)
                    .frame(width: g.size.width * frac)
            }
        }
    }
}
