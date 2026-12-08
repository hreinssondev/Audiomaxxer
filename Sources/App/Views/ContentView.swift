import DSPKit
import SwiftUI

/// Main screen: the graph of the selected layer up top, layer tabs above it, and that layer's
/// controls, the preamp and the output below. Layer 1 is the 5-band parametric EQ.
struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var io: AudioIO

    @State private var selectedLayerID: UUID?
    @State private var selectedBand = 0
    @State private var sheet: Sheet?
    @State private var renamingID: UUID?
    @State private var renameText = ""

    enum Sheet: Identifiable {
        case profiles, diagnostics, setup, preamp
        /// Pick a headphone: replaces that layer's correction, or adds a new AutoEq layer (nil).
        case autoEq(replacing: UUID?)
        case importText(layer: UUID)

        var id: String {
            switch self {
            case .profiles: "profiles"
            case .diagnostics: "diagnostics"
            case .setup: "setup"
            case .preamp: "preamp"
            case .autoEq(let id): "autoEq\(id?.uuidString ?? "")"
            case .importText(let id): "import\(id)"
            }
        }
    }

    private var layer: EQLayer {
        model.active.layers.first { $0.id == selectedLayerID } ?? model.active.layers[0]
    }

    /// Draw the combined curve when it differs from the selected layer's.
    private var totalBands: [EQBand]? {
        let others = model.active.layers.contains { $0.id != layer.id && $0.enabled && !$0.isFlat }
        return others || (!layer.enabled && !model.active.activeBands.isEmpty) ? model.active.activeBands : nil
    }

    var body: some View {
        VStack(spacing: 12) {
            header.padding(.horizontal, 16)

            LayerTabs(selected: layer.id, select: select, add: add,
                      rename: { renameText = $0.name; renamingID = $0.id })

            EQGraph(layer: model.layerBinding(layer.id), total: totalBands, sampleRate: model.outputRate,
                    bypassed: model.bypass, selectedBand: $selectedBand)
                .frame(height: 280)
                .padding(.horizontal, 10)

            ScrollView {
                VStack(spacing: 14) {
                    if io.loopback { loopbackWarning }
                    layerHeader
                    panel
                    PreampCard { sheet = .preamp }
                    OutputCard()
                }
                .padding(.horizontal, 14)
                .padding(.top, 2)
                .padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.top, 6)
        .background(Theme.background.ignoresSafeArea())
        .onChange(of: model.activeID) { selectedLayerID = nil; selectedBand = 0 }
        .onChange(of: layer.bands.count) { selectedBand = min(selectedBand, max(layer.bands.count - 1, 0)) }
        .sheet(item: $sheet) { s in
            sheetContent(s)
                .environmentObject(model)
                .environmentObject(io)
        }
        .alert("Rename layer", isPresented: Binding(get: { renamingID != nil }, set: { if !$0 { renamingID = nil } })) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) { renamingID = nil }
            Button("Save") {
                let name = renameText.trimmingCharacters(in: .whitespaces)
                if let id = renamingID, !name.isEmpty { model.layerBinding(id).wrappedValue.name = name }
                renamingID = nil
            }
        }
    }

    private func select(_ id: UUID) {
        guard id != layer.id else { return }
        selectedLayerID = id
        selectedBand = 0
    }

    private func add(_ kind: LayerKind) {
        if kind == .autoEq {
            sheet = .autoEq(replacing: nil)
        } else if let id = model.addLayer(kind) {
            select(id)
        }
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
                        model.addProfile(named: "Profile \(model.profiles.count + 1)")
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

    private var layerHeader: some View {
        let binding = model.layerBinding(layer.id)
        let isMain = layer.id == model.active.layers.first?.id
        return HStack(spacing: 12) {
            Image(systemName: Theme.icon(layer.kind))
                .font(.body.weight(.semibold))
                .foregroundStyle(layer.enabled ? Theme.accent : .secondary)
                .frame(width: 36, height: 36)
                .background(Circle().fill(Theme.panel))
            VStack(alignment: .leading, spacing: 1) {
                Text(layer.name).font(.headline).lineLimit(1)
                Text(subtitle(isMain: isMain)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            LayerMenu(layer: layer, isMain: isMain,
                      rename: { renameText = layer.name; renamingID = layer.id },
                      duplicate: { if let id = model.duplicateLayer(layer.id) { select(id) } },
                      remove: { model.removeLayer(layer.id); selectedLayerID = nil })
            Toggle("Layer on", isOn: binding.enabled).labelsHidden().tint(Theme.accent)
        }
        .padding(.horizontal, 2)
    }

    private func subtitle(isMain: Bool) -> String {
        switch layer.kind {
        case .parametric:
            let n = layer.bands.count
            return "\(n) band\(n == 1 ? "" : "s") · drag the points, pinch for Q"
        case .graphic10: return "10 bands, one octave apart"
        case .graphic32: return "32 bands, a third of an octave apart"
        case .autoEq: return "Headphone correction · \(layer.bands.count) filters"
        }
    }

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
            AutoEqPanel(layer: binding) { sheet = .autoEq(replacing: layer.id) }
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
        case .preamp:
            NavigationStack {
                Form { PreampSection() }
                    .navigationTitle("Preamp")
                    .navigationBarTitleDisplayMode(.inline)
                    .doneButton()
            }
            .presentationDetents([.medium, .large])
        case .autoEq(let replacing):
            NavigationStack {
                AutoEqSearchView { chosen in
                    if let id = replacing {
                        let b = model.layerBinding(id)
                        b.wrappedValue.bands = chosen.bands
                        b.wrappedValue.autoEq = chosen.autoEq
                        b.wrappedValue.name = chosen.name
                    } else if let id = model.addLayer(chosen) {
                        select(id)
                    }
                }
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

struct LayerTabs: View {
    @EnvironmentObject private var model: AppModel
    let selected: UUID
    var select: (UUID) -> Void
    var add: (LayerKind) -> Void
    var rename: (EQLayer) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(model.active.layers.enumerated()), id: \.element.id) { i, l in
                        tab(l, isMain: i == 0).id(l.id)
                    }
                    addMenu.id("add")
                }
                .padding(.horizontal, 14)
            }
            .onChange(of: selected) { withAnimation { proxy.scrollTo(selected) } }
        }
    }

    private func tab(_ l: EQLayer, isMain: Bool) -> some View {
        let sel = l.id == selected
        return HStack(spacing: 8) {
            Button {
                model.layerBinding(l.id).wrappedValue.enabled.toggle()
            } label: {
                Circle()
                    .fill(l.enabled ? Theme.accent : .clear)
                    .overlay(Circle().stroke(l.enabled ? Theme.accent : .secondary, lineWidth: 1.5))
                    .frame(width: 9, height: 9)
                    .frame(width: 22, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(l.enabled ? "Turn \(l.name) off" : "Turn \(l.name) on")

            Button { select(l.id) } label: {
                HStack(spacing: 6) {
                    Image(systemName: Theme.icon(l.kind)).font(.caption.weight(.semibold))
                    Text(l.name).font(.subheadline.weight(sel ? .semibold : .regular)).lineLimit(1)
                }
                .foregroundStyle(sel ? .primary : .secondary)
                .frame(maxWidth: 150)
                .padding(.trailing, 14)
                .frame(height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 6)
        .background(Capsule().fill(sel ? Theme.panelHighlight : Theme.panel))
        .overlay(Capsule().stroke(sel ? Theme.accent.opacity(0.7) : .clear, lineWidth: 1.2))
        .opacity(l.enabled ? 1 : 0.65)
        .contextMenu {
            Button(l.enabled ? "Turn off" : "Turn on", systemImage: "power") {
                model.layerBinding(l.id).wrappedValue.enabled.toggle()
            }
            Button("Rename", systemImage: "pencil") { rename(l) }
            if model.canAddLayer {
                Button("Duplicate", systemImage: "plus.square.on.square") {
                    if let id = model.duplicateLayer(l.id) { select(id) }
                }
            }
            if !isMain {
                Button("Delete", systemImage: "trash", role: .destructive) { model.removeLayer(l.id) }
            }
        }
    }

    private var addMenu: some View {
        Menu {
            Section("Add an EQ layer") {
                ForEach(LayerKind.allCases, id: \.self) { k in
                    Button(k == .autoEq ? "AutoEq headphone…" : k == .parametric ? "Parametric" : "\(k.label) graphic",
                           systemImage: Theme.icon(k)) { add(k) }
                }
            }
        } label: {
            Label("Add layer", systemImage: "plus")
                .labelStyle(.iconOnly)
                .font(.body.weight(.semibold))
                .foregroundStyle(model.canAddLayer ? Theme.accent : .secondary)
                .frame(width: 44, height: 36)
                .background(Capsule().fill(Theme.panel))
        }
        .disabled(!model.canAddLayer)
    }
}

struct LayerMenu: View {
    @EnvironmentObject private var model: AppModel
    let layer: EQLayer
    let isMain: Bool
    var rename: () -> Void
    var duplicate: () -> Void
    var remove: () -> Void

    var body: some View {
        Menu {
            Button("Rename", systemImage: "pencil", action: rename)
            if model.canAddLayer { Button("Duplicate", systemImage: "plus.square.on.square", action: duplicate) }
            if layer.kind != .autoEq {
                Button("Reset to flat", systemImage: "arrow.counterclockwise") {
                    model.layerBinding(layer.id).wrappedValue.reset()
                }
            }
            if !isMain { Button("Delete layer", systemImage: "trash", role: .destructive, action: remove) }
        } label: {
            Image(systemName: "ellipsis.circle").font(.title3).foregroundStyle(.secondary)
                .frame(width: 36, height: 36)
        }
        .accessibilityLabel("Layer options")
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
        return "Not selected as output · how to turn on"
    }
}

struct PreampCard: View {
    @EnvironmentObject private var model: AppModel
    var open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("PREAMP").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    Text(dbText(model.preampDB)).font(.title3.monospacedDigit().weight(.semibold))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(mode).font(.subheadline)
                    if model.limiterActive {
                        Label("Limiting", systemImage: "waveform.badge.exclamationmark")
                            .font(.caption).foregroundStyle(.orange)
                    } else {
                        Text("Highest boost \(dbText(model.curvePeakDB))").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if let m = model.meters, m.receiving {
                    LevelMeter(db: m.outputPeakDB).frame(width: 54, height: 5)
                }
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .card()
    }

    private var mode: String {
        let p = model.active.preamp
        if p.mode == .manual { return "Manual" }
        return "Auto · \(p.strategy.label)"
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
