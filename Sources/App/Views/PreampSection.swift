import DSPKit
import SwiftUI

/// One row under the EQ dropdown: the pre-gain slider and a button for the full pre-gain setup.
/// The slider always shows the gain in use; moving it switches the profile to manual pre-gain.
struct PreGainBar: View {
    @EnvironmentObject private var model: AppModel
    var openSetup: () -> Void

    private static let range = PreampSettings.manualRange
    private var pre: Binding<PreampSettings> { model.activeBinding.preamp }
    private var isAuto: Bool { pre.wrappedValue.mode == .auto }
    /// What the slider shows: the manual value, or what auto mode is applying now.
    private var shown: Double { isAuto ? (model.bypass ? 0 : model.preampDB) : pre.wrappedValue.manualDB }
    /// The distortion guard is lowering the gain by a noticeable amount.
    private var guarding: Bool { !model.bypass && model.guardDB >= 0.5 }

    var body: some View {
        HStack(spacing: 12) {
            // Tap the label to switch between auto and manual.
            Button(action: toggleMode) { label }
                .buttonStyle(.plain)
                .accessibilityLabel("Gain")
                .accessibilityValue((isAuto ? "Auto" : dbText(shown))
                    + (guarding ? ", distortion guard lowering it by \(String(format: "%.1f", model.guardDB)) dB" : ""))
                .accessibilityHint(isAuto ? "Switches to manual gain" : "Switches to automatic gain")

            // Dimmed while auto sets the gain; dragging it takes over (switches to manual).
            Slider(value: sliderValue, in: Self.range).tint(isAuto ? Color.gray : Theme.accent)
                .compositingGroup()
                .opacity(isAuto ? 0.5 : 1)
                .accessibilityLabel("Gain")
                .accessibilityValue(dbText(shown) + (isAuto ? ", automatic" : ""))
                .accessibilityHint(isAuto ? "Adjusting switches to manual gain" : "")

            Button(action: openSetup) {
                Image(systemName: "slider.horizontal.3")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.white.opacity(0.07)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Pre-gain setup")
        }
        .padding(.trailing, 6)
        .frame(height: 48)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.panel))
        .padding(.horizontal, 14)
        .animation(.easeOut(duration: 0.2), value: isAuto)
        .sensoryFeedback(.selection, trigger: pre.wrappedValue.mode)
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 3) {
                Text("Gain").foregroundStyle(.secondary)
                // The distortion guard is turning the gain down right now.
                if guarding {
                    Image(systemName: "shield.lefthalf.filled").foregroundStyle(.orange)
                        .transition(.opacity)
                }
            }
            .font(.caption)
            .animation(.easeOut(duration: 0.2), value: guarding)
            if isAuto {
                // On auto the value is auto's to set, so it just says so.
                // The text lines up with "Gain"; its pill reaches out past it.
                Text("Auto")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Theme.accent.opacity(0.15)).padding(.horizontal, -6))
            } else {
                // As wide as the widest value, so the slider doesn't shift while dragging.
                Text(dbText(shown))
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .contentTransition(.numericText())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Text(dbText(-24)).font(.subheadline.monospacedDigit().weight(.semibold)).hidden())
            }
        }
        .fixedSize()
        .frame(maxHeight: .infinity)
        .padding(.leading, 14)   // the row's edge is part of the tap area
        .contentShape(Rectangle())
    }

    /// Auto → manual starts from the gain auto is applying, so nothing jumps.
    private func toggleMode() {
        var p = pre.wrappedValue
        if p.mode == .auto {
            p.manualDB = Snap.gain(shown, range: Self.range)
            p.mode = .manual
        } else {
            p.mode = .auto
        }
        pre.wrappedValue = p
    }

    private var sliderValue: Binding<Double> {
        Binding(get: { min(max(shown, Self.range.lowerBound), Self.range.upperBound) },
                set: { v in
                    var p = pre.wrappedValue
                    p.mode = .manual
                    p.manualDB = Snap.gain(v, range: Self.range, step: 0.5)
                    pre.wrappedValue = p
                })
    }
}

/// The full pre-gain setup (auto or manual, strategy, limiter) as a sheet.
struct PreGainSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                PreampPanel().padding(16)
            }
            .background(Theme.background)
            .navigationTitle("Pre-gain")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Theme.background)
    }
}

/// Pre-gain (preamp) and limiter of the active profile, shown in `PreGainSheet`.
struct PreampPanel: View {
    @EnvironmentObject private var model: AppModel

    private var pre: Binding<PreampSettings> { model.activeBinding.preamp }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("PRE-GAIN").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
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
                if pre.wrappedValue.strategy != .safe, let a = model.adaptiveState {
                    HStack {
                        Text("Safe would be \(dbText(a.safeDB))").font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        Button("Re-learn") { model.relearnPreamp() }.font(.subheadline)
                    }
                }
            } else {
                ParamSlider(title: "Gain", value: pre.manualDB, range: PreampSettings.manualRange,
                            text: dbText(pre.wrappedValue.manualDB), tint: Theme.accent,
                            nudge: { v, d in Snap.gain(v + 0.1 * Double(d), range: PreampSettings.manualRange) },
                            snap: { Snap.gain($0, range: PreampSettings.manualRange) })
                if pre.wrappedValue.manualDB + model.curvePeakDB > 0.05 {
                    Text("Your EQ boosts up to \(dbText(model.curvePeakDB)); with this pre-gain loud music can go over full scale.\(pre.wrappedValue.limiter ? " The limiter catches it." : "")")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }

            // Loud drives the music into the limiter, so it is always on there.
            let loud = pre.wrappedValue.mode == .auto && pre.wrappedValue.strategy == .loud
            Toggle(isOn: loud ? .constant(true) : pre.limiter) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Limiter").font(.subheadline)
                    Text(loud ? "Ceiling −0.3 dBFS · always on with Loud" : "Ceiling −0.3 dBFS")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .tint(Theme.accent)
            .disabled(loud)

            // Part of the limiter, so only shown while it is on.
            if pre.wrappedValue.limiterOn {
                Toggle(isOn: pre.bassLimiter) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Bass limiter").font(.subheadline)
                        Group {
                            if pre.wrappedValue.bassLimiter && model.bassLimiterActive && !model.bypass {
                                Text("Turning loud bass down now").foregroundStyle(Theme.accent)
                            } else {
                                Text("Turns loud bass notes down on their own, cleanly; the rest stays as loud")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .font(.caption)
                    }
                }
                .tint(Theme.accent)
                .padding(.leading, 14)
            }

            Toggle(isOn: pre.distortionGuard) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Distortion guard").font(.subheadline)
                    Group {
                        if pre.wrappedValue.distortionGuard && model.guardDB > 0 {
                            Text("Lowering the gain by \(String(format: "%.1f", model.guardDB)) dB to stop distortion")
                                .foregroundStyle(.orange)
                        } else {
                            Text("Lowers the gain when the bass or loud peaks would distort badly").foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)
                    .contentTransition(.numericText())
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
        case (.auto, .loud):
            s = "Loud learns like Adaptive but pushes the loudest peaks about 3 dB into the limiter and raises quiet music by up to 12 dB. Louder, but you may hear the limiter on dense music."
        default:
            s = "Set the gain yourself, from −24 to +24 dB."
        }
        if model.preampDB < -0.5 {
            s += String(format: " Everything is %.1f dB quieter than without EQ: turn the volume up to match.", -model.preampDB)
        }
        return s
    }
}
