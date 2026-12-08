import DSPKit
import SwiftUI

struct PreampSection: View {
    @EnvironmentObject private var model: AppModel

    private var pre: Binding<PreampSettings> { model.activeBinding.preamp }

    var body: some View {
        Section {
            Picker("Mode", selection: pre.mode) {
                Text("Auto").tag(PreampMode.auto)
                Text("Manual").tag(PreampMode.manual)
            }
            .pickerStyle(.segmented)

            if pre.wrappedValue.mode == .auto {
                Picker("Strategy", selection: pre.strategy) {
                    ForEach(AutoPreampStrategy.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                LabeledContent("Preamp", value: db(model.preampDB))
                if pre.wrappedValue.strategy == .adaptive, let a = model.adaptiveState {
                    LabeledContent("Safe would be", value: db(a.safeDB))
                    Button("Re-learn for this profile") { model.relearnPreamp() }
                }
            } else {
                HStack {
                    Text("Preamp")
                    Slider(value: pre.manualDB, in: -24...6, step: 0.1)
                    Text(db(pre.wrappedValue.manualDB)).monospacedDigit().frame(width: 64, alignment: .trailing)
                }
                if pre.wrappedValue.manualDB + model.curvePeakDB > 0.05 {
                    Text("Your EQ boosts up to \(db(model.curvePeakDB)); with this preamp loud music can exceed full scale.\(pre.wrappedValue.limiter ? " The limiter will catch it." : "")")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }

            Toggle("Limiter (−0.3 dBFS)", isOn: pre.limiter)
            LabeledContent("Highest EQ boost", value: db(model.curvePeakDB))
            if model.limiterActive {
                Label("Limiting", systemImage: "waveform.badge.exclamationmark").foregroundStyle(.orange)
            }
        } header: {
            Text("Preamp")
        } footer: {
            Text(footer)
        }
    }

    private var footer: String {
        let p = pre.wrappedValue
        var s: String
        switch (p.mode, p.strategy) {
        case (.auto, .adaptive):
            s = "Adaptive starts at the safe value and learns how much headroom your music really needs with this EQ. It lowers the level immediately when needed and raises it only slowly or between tracks. The limiter catches the first peaks."
        case (.auto, .safe):
            s = "Safe reserves the EQ's full boost, so nothing can ever clip."
        default:
            s = "Set the gain yourself."
        }
        if model.preampDB < -0.5 {
            s += String(format: " Everything is %.1f dB quieter than without EQ — turn the volume up to match.", -model.preampDB)
        }
        return s
    }

    private func db(_ v: Double) -> String { String(format: "%+.1f dB", v) }
}
