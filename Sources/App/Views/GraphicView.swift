import DSPKit
import SwiftUI

struct GraphicView: View {
    @EnvironmentObject private var model: AppModel

    private var layer: Binding<GraphicLayer> { model.activeBinding.graphic }

    var body: some View {
        List {
            Section {
                CurveView(bands: graphicBands, sampleRate: model.outputRate).frame(height: 150)
                Toggle("Enabled", isOn: layer.enabled)
            }
            Section {
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(GraphicLayer.frequencies.indices, id: \.self) { i in
                        VStack(spacing: 6) {
                            Text(String(format: "%+.0f", layer.wrappedValue.gains[i]))
                                .font(.caption2).monospacedDigit()
                            VerticalSlider(value: layer.gains[i], range: GraphicLayer.range)
                                .frame(height: 220)
                            Text(label(GraphicLayer.frequencies[i])).font(.caption2).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, 8)
                .disabled(!layer.wrappedValue.enabled)
            } footer: {
                Text("±12 dB per octave band, applied after AutoEq and the parametric EQ. Steps of 0.5 dB.")
            }
            Section {
                Button("Reset to flat") { layer.wrappedValue.gains = GraphicLayer().gains }
            }
        }
        .navigationTitle("Graphic EQ")
    }

    private var graphicBands: [EQBand] {
        var p = Profile(name: "")
        p.graphic = layer.wrappedValue
        p.parametric.enabled = false
        return p.activeBands
    }

    private func label(_ f: Double) -> String { f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))" }
}

struct VerticalSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        GeometryReader { g in
            let h = g.size.height
            let t = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            let y = h * (1 - t)
            let mid = h / 2
            ZStack(alignment: .top) {
                Capsule().fill(.quaternary).frame(width: 4).frame(maxWidth: .infinity)
                Rectangle().fill(Color.accentColor)
                    .frame(width: 4, height: abs(y - mid))
                    .offset(y: min(y, mid))
                    .frame(maxWidth: .infinity)
                Circle().fill(.background).overlay(Circle().stroke(Color.accentColor, lineWidth: 2))
                    .frame(width: 22, height: 22)
                    .offset(y: y - 11)
                    .frame(maxWidth: .infinity)
            }
            .contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { d in
                let tt = 1 - min(max(d.location.y / h, 0), 1)
                let v = range.lowerBound + tt * (range.upperBound - range.lowerBound)
                value = (v * 2).rounded() / 2
            })
        }
    }
}
