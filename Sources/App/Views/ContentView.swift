import DSPKit
import SwiftUI

enum Route: Hashable {
    case autoEq, parametric, graphic, profiles, diagnostics
}

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var io: AudioIO
    @State private var path: [Route] = []
    @State private var showSetup = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section { StatusCard(showSetup: $showSetup) }

                Section {
                    CurveView(bands: model.bypass ? [] : model.active.activeBands,
                              sampleRate: model.outputRate,
                              preampDB: model.preampDB)
                        .frame(height: 170)
                        .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                    Toggle("EQ", isOn: Binding(get: { !model.bypass }, set: { model.bypass = !$0 }))
                } footer: {
                    Text("Turn EQ off to compare with the unprocessed sound (flat, unity gain).")
                }

                Section("Profile") {
                    Picker("Profile", selection: $model.activeID) {
                        ForEach(model.profiles) { Text($0.name).tag($0.id) }
                    }
                    rowButton("Manage profiles", systemImage: "list.bullet") { path.append(.profiles) }
                }

                Section {
                    layerRow(title: "AutoEq",
                             detail: model.active.autoEq.map { "\($0.headphone) · \($0.source)" } ?? "No headphone chosen",
                             isOn: autoEqEnabled, available: model.active.autoEq != nil) { path.append(.autoEq) }
                    layerRow(title: "Parametric EQ",
                             detail: bandCount(model.active.parametric.bands),
                             isOn: model.activeBinding.parametric.enabled, available: true) { path.append(.parametric) }
                    layerRow(title: "Graphic EQ",
                             detail: model.active.graphic.isFlat ? "Flat" : "10 bands",
                             isOn: model.activeBinding.graphic.enabled, available: true) { path.append(.graphic) }
                } header: {
                    Text("Layers")
                } footer: {
                    Text("Layers add up: use AutoEq alone, or put your own parametric and graphic EQ on top of it.")
                }

                PreampSection()

                Section {
                    Toggle(isOn: Binding(get: { model.isPinnedToCurrentOutput },
                                         set: { model.setPinnedToCurrentOutput($0) })) {
                        VStack(alignment: .leading) {
                            Text("Use “\(model.active.name)” for this output")
                            Text(io.routeName).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(io.routeUID.isEmpty)
                } header: {
                    Text("Output")
                } footer: {
                    Text("When this output connects again, MobileDSP switches to this profile automatically.")
                }

                Section {
                    rowButton("Diagnostics", systemImage: "waveform.path.ecg") { path.append(.diagnostics) }
                }
            }
            .navigationTitle("MobileDSP")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Setup", systemImage: "questionmark.circle") { showSetup = true }
                }
            }
            .navigationDestination(for: Route.self) { r in
                switch r {
                case .autoEq: AutoEqView()
                case .parametric: ParametricView()
                case .graphic: GraphicView()
                case .profiles: ProfilesView()
                case .diagnostics: DiagnosticsView()
                }
            }
            .sheet(isPresented: $showSetup) { SetupView() }
        }
    }

    private var autoEqEnabled: Binding<Bool> {
        Binding(get: { model.active.autoEq?.enabled ?? false },
                set: { v in model.active.autoEq?.enabled = v })
    }

    private func bandCount(_ b: [EQBand]) -> String {
        b.isEmpty ? "No bands" : "\(b.count) band\(b.count == 1 ? "" : "s")"
    }

    private func rowButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: systemImage)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func layerRow(title: String, detail: String, isOn: Binding<Bool>, available: Bool,
                          open: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Button(action: open) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.primary)
            Toggle(title, isOn: isOn).labelsHidden().disabled(!available)
        }
    }
}

struct StatusCard: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var io: AudioIO
    @Binding var showSetup: Bool

    private var receiving: Bool { model.meters?.receiving ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Circle().fill(color).frame(width: 10, height: 10)
                Text(title).font(.headline)
                Spacer()
                if receiving { LevelMeter(db: model.meters?.outputPeakDB ?? -180).frame(width: 70, height: 6) }
            }
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            if io.loopback {
                Label("MobileDSP's own output is pointed at the MobileDSP device, so it is muted. Pick your headphones or speaker for this app in Control Center.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote).foregroundStyle(.orange)
            }
            if !receiving && !io.extensionConnected {
                Button("How to turn it on") { showSetup = true }.font(.subheadline)
            }
        }
        .padding(.vertical, 4)
    }

    private var color: Color {
        if !io.running { return .red }
        if receiving { return .green }
        return io.extensionConnected ? .yellow : .gray
    }

    private var title: String {
        if !io.running { return "Audio stopped" }
        if receiving { return "Processing" }
        if io.extensionConnected { return "Connected, waiting for audio" }
        return "Not selected as output"
    }

    private var subtitle: String {
        if !io.running { return io.status }
        let khz = String(format: "%g kHz", io.sampleRate / 1000)
        if receiving || io.extensionConnected { return "Playing on \(io.routeName) · \(khz)" }
        return "Choose “MobileDSP” in Control Center’s audio output picker. Output: \(io.routeName)."
    }
}

struct LevelMeter: View {
    var db: Double
    var body: some View {
        GeometryReader { g in
            let frac = min(max((db + 60) / 60, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(db > -0.5 ? Color.orange : Color.green)
                    .frame(width: g.size.width * frac)
            }
        }
    }
}
