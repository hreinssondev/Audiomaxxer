import Foundation
import os
import StoreKit

/// The one-time purchase that unlocks the app (StoreKit 2). Until it is bought, or unlocked with an
/// offer code made in App Store Connect, only the paywall shows and the audio never starts
/// (`AudioIO.locked`), so iOS isn't offered Audiomaxxer as an output either.
///
/// Whether it is unlocked is remembered on the phone, so a paid app starts at once, also offline
/// and in the background. After that only a refund locks it again: StoreKit finding nothing (signed
/// out of the Apple Account, say) doesn't.
@MainActor
final class Store: ObservableObject {

    static let shared = Store()

    nonisolated static let productID = "com.hreinsson.SoundMaXXer.unlock"

    enum Access { case checking, locked, unlocked }

    /// `.checking` only for a moment at launch, when no purchase is remembered on this phone.
    @Published private(set) var access: Access {
        didSet { if access != oldValue { onAccess?(access) } }
    }
    /// The product, with its price in the user's currency. nil until the App Store has answered.
    @Published private(set) var product: Product?
    /// The App Store gave no product: offline, or the purchase isn't set up there.
    @Published private(set) var productFailed = false
    /// A purchase or restore is under way.
    @Published private(set) var busy = false
    /// What the last try came to, when it needs saying.
    @Published private(set) var message: String?

    /// Called at every change of `access`.
    var onAccess: ((Access) -> Void)?

    private let log = Logger(subsystem: "com.hreinsson.SoundMaXXer", category: "store")
    /// The store the remembered purchase was made in ("Production", "Sandbox", "Xcode").
    private static let rememberedKey = "unlockedIn"
    private let defaults: UserDefaults
    private var updates: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        access = defaults.string(forKey: Self.rememberedKey) == nil ? .checking : .unlocked
        // Purchases that arrive by themselves: an offer code, Ask to Buy approved, one made on
        // another device, a refund.
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                guard case .verified(let t) = result, t.productID == Self.productID else { continue }
                self?.apply(t)
                await t.finish()
            }
        }
        Task { await check() }
        // StoreKit should answer at once. If it doesn't, show the paywall (with Restore) meanwhile.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if self?.access == .checking { self?.access = .locked }
        }
    }

    deinit { updates?.cancel() }

    /// Whether the app is unlocked, once StoreKit has answered.
    func isUnlocked() async -> Bool {
        while access == .checking { try? await Task.sleep(for: .milliseconds(50)) }
        return access == .unlocked
    }

    /// Looks the purchase up on the phone.
    func check() async {
        for await result in Transaction.currentEntitlements(for: Self.productID) {
            if case .verified(let t) = result, t.revocationDate == nil { return apply(t) }
        }
        guard access == .unlocked else {
            access = .locked
            return
        }
        // Remembered here, but StoreKit has no valid purchase.
        if case .verified(let t)? = await Transaction.latest(for: Self.productID), t.revocationDate != nil {
            return apply(t)
        }
        // A test purchase (TestFlight, Xcode) doesn't unlock the App Store's app.
        if defaults.string(forKey: Self.rememberedKey) != AppStore.Environment.production.rawValue,
           case .verified(let app)? = try? await AppTransaction.shared, app.environment == .production {
            lock("the remembered purchase was a test one")
        }
    }

    private func apply(_ t: Transaction) {
        if t.revocationDate != nil { return lock("the purchase was refunded") }
        defaults.set(t.environment.rawValue, forKey: Self.rememberedKey)
        message = nil
        if access != .unlocked { log.notice("unlocked (\(t.environment.rawValue, privacy: .public))") }
        access = .unlocked
    }

    private func lock(_ why: String) {
        log.notice("locked: \(why, privacy: .public)")
        defaults.removeObject(forKey: Self.rememberedKey)
        access = .locked
    }

    func loadProduct() async {
        productFailed = false
        do {
            product = try await Product.products(for: [Self.productID]).first
        } catch {
            log.error("product not loaded: \(error.localizedDescription, privacy: .public)")
        }
        productFailed = product == nil
    }

    /// `purchase` shows Apple's payment sheet over the window it was called from (SwiftUI's
    /// `\.purchase` action).
    func buy(_ purchase: (Product) async throws -> Product.PurchaseResult) async {
        guard let product, !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            switch try await purchase(product) {
            case .success(.verified(let t)):
                apply(t)
                await t.finish()
            case .success(.unverified):
                message = "The App Store couldn't confirm the purchase. Try Restore purchase."
            case .pending:
                message = "Waiting for approval. Audiomaxxer unlocks as soon as the purchase is approved."
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch StoreKitError.userCancelled {
        } catch {
            message = "The purchase didn't go through: \(error.localizedDescription)"
        }
    }

    /// Asks the App Store again (it may ask for the Apple Account's password).
    func restore() async {
        guard !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            return
        } catch {
            message = "Couldn't reach the App Store: \(error.localizedDescription)"
            return
        }
        await check()
        if access != .unlocked { message = "No purchase found on this Apple Account." }
    }

    /// What Apple's code sheet came to. (A code used in the App Store app comes in through
    /// `Transaction.updates`.)
    func codeRedeemed(_ result: Result<VerificationResult<Transaction>, any Error>) async {
        switch result {
        case .success(.verified(let t)):
            if t.productID == Self.productID { apply(t) }
            await t.finish()
        case .success(.unverified):
            message = "The App Store couldn't confirm the code. Try Restore purchase."
        case .failure(StoreKitError.userCancelled):
            break
        case .failure(let error):
            message = "The code couldn't be redeemed: \(error.localizedDescription)"
        }
    }
}
