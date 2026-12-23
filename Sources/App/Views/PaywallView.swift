import StoreKit
import SwiftUI

/// A pop-up over the dimmed app until it is unlocked. It can't be closed: the only ways past it are
/// buying, a code, or restoring an earlier purchase.
struct PaywallView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.purchase) private var purchase
    @State private var redeeming = false

    /// The app was used on this phone before it had a price.
    let hasSetups: Bool

    /// The App Store hasn't answered yet, or a purchase is under way.
    private var waiting: Bool { store.busy || (store.product == nil && !store.productFailed) }

    var body: some View {
        ZStack {
            Color.black.opacity(0.65).ignoresSafeArea()
            // Scrolls only if it doesn't fit (very large text).
            ViewThatFits(in: .vertical) {
                popup
                ScrollView { popup }.scrollIndicators(.hidden)
            }
            .padding(.vertical, 12)
        }
        .accessibilityAddTraits(.isModal)
        .offerCodeRedemption(options: [], isPresented: $redeeming) { result in
            Task { await store.codeRedeemed(result) }
        }
        .task { if store.product == nil { await store.loadProduct() } }
        // Back in the app: online again?
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, store.productFailed { Task { await store.loadProduct() } }
        }
    }

    private var popup: some View {
        VStack(spacing: 0) {
            CurveSketch().frame(height: 92)

            VStack(spacing: 16) {
                VStack(spacing: 6) {
                    Text("Unlock Audiomaxxer")
                        .font(.title3.weight(.bold))
                    Text(hasSetups ? "Pay once, no subscription.\nYour setups are kept." : "Pay once, no subscription.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if let problem = store.message ?? (store.productFailed ? "Can't reach the App Store. Check your connection." : nil) {
                    Text(problem)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }

                Button {
                    Task {
                        if store.product == nil { await store.loadProduct() } else { await store.buy { try await purchase($0) } }
                    }
                } label: {
                    ZStack {
                        if waiting {
                            ProgressView().tint(.black)
                        } else if let product = store.product {
                            Text("Unlock for \(product.displayPrice)")
                        } else {
                            Text("Try again")
                        }
                    }
                    .font(.headline)
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Capsule().fill(Theme.accent))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(waiting)

                HStack(spacing: 24) {
                    Button("Redeem code") { redeeming = true }
                    Button("Restore purchase") { Task { await store.restore() } }
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.accent)
                .buttonStyle(.plain)
                .disabled(store.busy)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(20)
        }
        .frame(width: 300)
        .background(Theme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(.white.opacity(0.1), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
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
            ctx.stroke(curve, with: .color(Theme.accent), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))

            for (i, n) in Self.nodes.enumerated() {
                let c = at(n.x, n.y)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12)), with: .color(Theme.band(i)))
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12)), with: .color(.white), lineWidth: 1.5)
            }
        }
        .background(LinearGradient(colors: [Theme.graphTop, Theme.graphBottom], startPoint: .top, endPoint: .bottom))
        .accessibilityHidden(true)
    }
}
