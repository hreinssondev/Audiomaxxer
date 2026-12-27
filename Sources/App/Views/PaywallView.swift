import StoreKit
import SwiftUI

/// Over the dimmed app until it is unlocked: Apple's payment sheet, opened by itself, then a pop-up
/// if that was cancelled. The pop-up can't be closed: the only ways past it are buying, the trial
/// (once), a code, or restoring an earlier purchase.
struct PaywallView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.purchase) private var purchase
    @State private var redeeming = false
    /// Taps beside the pop-up.
    @State private var tapsOutside = 0
    /// For a moment after such a tap the Unlock button says "Only $2 🥺".
    @State private var saysOnly = false

    /// The App Store hasn't answered yet, or a purchase is under way.
    private var waiting: Bool { store.busy || (store.product == nil && !store.productFailed) }

    var body: some View {
        ZStack {
            Color.black.opacity(0.5).ignoresSafeArea()
                .onTapGesture { tapsOutside += 1 }
                .accessibilityHidden(true)
            // Scrolls only if it doesn't fit (very large text).
            Group {
                if store.offering {
                    ProgressView().controlSize(.large)
                } else {
                    ViewThatFits(in: .vertical) {
                        popup
                        ScrollView { popup }.scrollIndicators(.hidden)
                    }
                    .transition(.scale(scale: 1.1).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: store.offering)
            .padding(.vertical, 12)
            // A tap beside it doesn't close it: it swells and settles, with a light tap back.
            .keyframeAnimator(initialValue: 1.0, trigger: tapsOutside) { popup, scale in
                popup.scaleEffect(scale)
            } keyframes: { _ in
                CubicKeyframe(1.05, duration: 0.1)
                CubicKeyframe(0.98, duration: 0.12)
                SpringKeyframe(1, duration: 0.25, spring: .snappy)
            }
            .sensoryFeedback(.impact(weight: .light), trigger: tapsOutside)
            .task(id: tapsOutside) {
                guard tapsOutside > 0 else { return }
                withAnimation(.snappy) { saysOnly = true }
                // Another tap cancels this and starts the time over.
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                withAnimation(.snappy) { saysOnly = false }
            }
        }
        .accessibilityAddTraits(.isModal)
        .offerCodeRedemption(options: [], isPresented: $redeeming) { result in
            Task { await store.codeRedeemed(result) }
        }
        // In a task of its own: Apple's sheet makes the app inactive, which would cancel `.task(id:)`.
        .onChange(of: scenePhase, initial: true) { _, phase in
            guard phase == .active else { return }
            Task {
                await store.offer { try await purchase($0) }
                // Refunded, or back in the app and maybe online again.
                if store.product == nil, !store.busy { await store.loadProduct() }
            }
        }
    }

    /// Laid out like iOS's own alerts, from system parts: glass, text at the leading edge, and
    /// full-width capsule buttons.
    private var popup: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Unlock Audiomaxxer")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                if let problem = store.message ?? (store.productFailed ? "Can't reach the App Store. Check your connection." : nil) {
                    Text(problem).foregroundStyle(.orange)
                }
            }
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 8) {
                Button {
                    Task {
                        if store.product == nil { await store.loadProduct() } else { await store.buy { try await purchase($0) } }
                    }
                } label: {
                    ZStack {
                        // Keeps the button's height while the spinner shows.
                        Text(store.product.map { saysOnly ? "Only \(Store.shortPriceText($0.displayPrice)) 🥺" : "Unlock for \(Store.priceText($0.displayPrice))" } ?? "Try again")
                            .contentTransition(.interpolate)
                            .opacity(waiting ? 0 : 1)
                        if waiting { ProgressView() }
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(waiting ? Color.primary : .black)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(waiting)

                if store.trialOffered {
                    Button { Task { await store.startTrial { try await purchase($0) } } } label: { Text("10min trial").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered)
                        .tint(.primary)
                        .disabled(store.busy)
                    // App Review wants this said before the trial starts (guideline 3.1.1).
                    Text("After 10 minutes the EQ stops until you unlock.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 4)
                }

                Group {
                    Button { redeeming = true } label: { Text("Redeem code").frame(maxWidth: .infinity) }
                    Button { Task { await store.restore() } } label: { Text("Restore purchase").frame(maxWidth: .infinity) }
                }
                .buttonStyle(.bordered)
                .tint(.primary)
                .disabled(store.busy)
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
        }
        .padding(20)
        .frame(width: 300)
        .glassEffect(.regular, in: .rect(cornerRadius: 34, style: .continuous))
    }
}
