import StoreKit
import SwiftUI

/// Shown instead of the app until it is unlocked. It can't be closed: the only ways past it are
/// buying, a code, or restoring an earlier purchase.
struct PaywallView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.purchase) private var purchase
    @State private var redeeming = false

    /// The app was used on this phone before it had a price.
    let hasSetups: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                CurveSketch()
                    .frame(height: 150)
                    .padding(.top, 20)

                VStack(spacing: 8) {
                    Text("Unlock Audiomaxxer")
                        .font(.largeTitle.weight(.bold))
                    Text("Your EQ on the sound of every app.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)

                VStack(alignment: .leading, spacing: 18) {
                    feature("slider.vertical.3", "Three EQs that add up",
                            "Parametric, graphic and AutoEq, plus crossfeed for headphones.")
                    feature("headphones", "A setup for each output",
                            hasSetups ? "The setups you already have are kept."
                                      : "Headphones, speaker, car and AirPlay each keep their own.")
                    feature("checkmark.seal", "Pay once",
                            "No subscription, no account, no ads.")
                }
                .card(padding: 18)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .bottom) { buttons }
        .background(Theme.background.ignoresSafeArea())
        .offerCodeRedemption(options: [], isPresented: $redeeming) { result in
            Task { await store.codeRedeemed(result) }
        }
        .task { if store.product == nil { await store.loadProduct() } }
        // Back in the app: online again?
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, store.productFailed { Task { await store.loadProduct() } }
        }
    }

    private var buttons: some View {
        VStack(spacing: 14) {
            if let message = store.message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
            }
            Button {
                Task { if store.product == nil { await store.loadProduct() } else { await store.buy { try await purchase($0) } } }
            } label: {
                ZStack {
                    if store.busy || (store.product == nil && !store.productFailed) {
                        ProgressView().tint(.black)
                    } else if let product = store.product {
                        Text("Unlock for \(product.displayPrice)")
                    } else {
                        Text("Try again")
                    }
                }
                .font(.headline)
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(Capsule().fill(Theme.accent))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(store.busy || (store.product == nil && !store.productFailed))

            Text(store.productFailed ? "Can't reach the App Store. Check your connection."
                                     : "One-time purchase")
                .font(.footnote)
                .foregroundStyle(.secondary)

            HStack(spacing: 28) {
                Button("Redeem code") { redeeming = true }
                Button("Restore purchase") { Task { await store.restore() } }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Theme.accent)
            .buttonStyle(.plain)
            .disabled(store.busy)

            Link("Privacy policy", destination: URL(string: "https://github.com/hreinssondev/Audiomaxxer/blob/main/PRIVACY.md")!)
                .font(.caption)
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .background(Theme.background.ignoresSafeArea())
    }

    private func feature(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(Theme.accent)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// An EQ curve with its band dots on a grid, like the app's graph.
private struct CurveSketch: View {
    /// The dots: x and height, 0…1 (0.5 is 0 dB).
    private static let nodes: [(x: Double, y: Double)] = [(0.12, 0.78), (0.32, 0.42), (0.52, 0.56), (0.72, 0.30), (0.89, 0.68)]

    var body: some View {
        Canvas { ctx, size in
            func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * size.width, y: (1 - y) * size.height) }

            var grid = Path()
            for i in 1..<8 { grid.move(to: at(Double(i) / 8, 0)); grid.addLine(to: at(Double(i) / 8, 1)) }
            for i in 1..<4 { grid.move(to: at(0, Double(i) / 4)); grid.addLine(to: at(1, Double(i) / 4)) }
            ctx.stroke(grid, with: .color(.white.opacity(0.07)), lineWidth: 1)

            let points = [(x: 0.0, y: 0.72)] + Self.nodes + [(x: 1.0, y: 0.62)]
            var curve = Path()
            curve.move(to: at(points[0].x, points[0].y))
            for (a, b) in zip(points, points.dropFirst()) {
                let mid = (a.x + b.x) / 2
                curve.addCurve(to: at(b.x, b.y), control1: at(mid, a.y), control2: at(mid, b.y))
            }
            var fill = curve
            fill.addLine(to: at(1, 0))
            fill.addLine(to: at(0, 0))
            fill.closeSubpath()
            ctx.fill(fill, with: .linearGradient(Gradient(colors: [Theme.accent.opacity(0.28), Theme.accent.opacity(0)]),
                                                 startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            ctx.stroke(curve, with: .color(Theme.accent), style: StrokeStyle(lineWidth: 3, lineCap: .round))

            for (i, n) in Self.nodes.enumerated() {
                let c = at(n.x, n.y)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16)), with: .color(Theme.band(i)))
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16)), with: .color(.white), lineWidth: 2)
            }
        }
        .background(LinearGradient(colors: [Theme.graphTop, Theme.graphBottom], startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityHidden(true)
    }
}
