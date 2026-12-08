import DSPKit
import SwiftUI

/// Preamp and limiter of the active profile, as a card on the output page.
struct PreampPanel: View {
    @EnvironmentObject private var model: AppModel

    private var pre: Binding<PreampSettings> { model.activeBinding.preamp }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("PREAMP").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text(dbText(model.preampDB)).font(.title3.monospacedDigit().weight(.semibold))
            }

            Picker("Mode", selection: pre.mode) {
                Text("Auto").tag(PreampMode.auto)
                Text("Manual").tag(PreampMode.manual)
            }
            .pickerStyle(.segmented)

            if pre.wrappedValue.mode == .auto {
                Picker("Strategy", selection: pre.strategy) {
                    ForEach(AutoPreampStrategy.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if pre.wrappedValue.strategy == .adaptive, let a = model.adaptiveState {
                    HStack {
                        Text("Safe would be \(dbText(a.safeDB))").font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        Button("Re-learn") { model.relearnPreamp() }.font(.subheadline)
                    }
                }
            } else {
                ParamSlider(title: "Gain", value: pre.manualDB, range: -24...6,
                            text: dbText(pre.wrappedValue.manualDB), tint: Theme.accent,
                            nudge: { v, d in Snap.gain(v + 0.1 * Double(d), range: -24...6) },
                            snap: { Snap.gain($0, range: -24...6) })
                if pre.wrappedValue.manualDB + model.curvePeakDB > 0.05 {
                    Text("Your EQ boosts up to \(dbText(model.curvePeakDB)); with this preamp loud music can go over full scale.\(pre.wrappedValue.limiter ? " The limiter catches it." : "")")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }

            Toggle(isOn: pre.limiter) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Limiter").font(.subheadline)
                    Text("Ceiling −0.3 dBFS").font(.caption).foregroundStyle(.secondary)
                }
            }
            .tint(Theme.accent)

            Text(footer).font(.caption).foregroundStyle(.secondary)
        }
        .card(padding: 16)
    }

    private var footer: String {
        let p = pre.wrappedValue
        var s: String
        switch (p.mode, p.strategy) {
        case (.auto, .adaptive):
            s = "Adaptive starts at the safe value and learns how much headroom your music really needs with this EQ. It lowers the level at once when needed and raises it only slowly or between tracks. The limiter catches the first peaks."
        case (.auto, .safe):
            s = "Safe reserves the EQ's full boost, so nothing can ever clip."
        default:
            s = "Set the gain yourself."
        }
        if model.preampDB < -0.5 {
            s += String(format: " Everything is %.1f dB quieter than without EQ: turn the volume up to match.", -model.preampDB)
        }
        return s
    }
}
