import DSPKit
import SwiftUI

/// One row under the EQ dropdown: the gain slider and the distortion guard's switch.
struct PreGainBar: View {
    @EnvironmentObject private var model: AppModel

    private static let range = PreampSettings.gainRange
    private var pre: Binding<PreampSettings> { model.activeBinding.preamp }
    private var guardOn: Bool { pre.wrappedValue.distortionGuard }
    /// The distortion guard is turning the bass down right now.
    private var guarding: Bool { guardOn && !model.bypass && model.guardDB > 0 }

    var body: some View {
        HStack(spacing: 12) {
            label

            Slider(value: gain, in: Self.range).tint(Theme.accent)
                .accessibilityLabel("Gain")
                .accessibilityValue(dbText(pre.wrappedValue.gainDB))

            guardButton
        }
        .padding(.trailing, 6)
        .frame(height: 48)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.panel))
        .padding(.horizontal, 14)
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Gain").font(.caption).foregroundStyle(.secondary)
            // As wide as the widest value, so the slider doesn't shift while dragging.
            Text(dbText(pre.wrappedValue.gainDB))
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .contentTransition(.numericText())
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Text(dbText(-24)).font(.subheadline.monospacedDigit().weight(.semibold)).hidden())
        }
        .fixedSize()
        .padding(.leading, 14)
        .accessibilityHidden(true)  // the slider says it
    }

    /// Switches the distortion guard: teal when on, orange while it turns the bass down.
    private var guardButton: some View {
        Button { pre.wrappedValue.distortionGuard.toggle() } label: {
            Image(systemName: guardOn ? "shield.lefthalf.filled" : "shield.slash")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(guarding ? Color.orange : guardOn ? Theme.accent : Color.secondary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 36, height: 36)
                .background(Circle().fill(Color.white.opacity(0.07)))
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.2), value: guarding)
        .sensoryFeedback(.selection, trigger: guardOn)
        .accessibilityLabel("Distortion guard")
        .accessibilityValue(!guardOn ? "Off"
            : guarding ? "On, turning the bass down by \(String(format: "%g", model.guardDB)) dB" : "On")
        .accessibilityHint("Turns the bass down a little when it would distort badly")
    }

    private var gain: Binding<Double> {
        Binding(get: { min(max(pre.wrappedValue.gainDB, Self.range.lowerBound), Self.range.upperBound) },
                set: { pre.wrappedValue.gainDB = Snap.gain($0, range: Self.range, step: 0.5) })
    }
}
