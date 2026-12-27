import Foundation
import os
import StoreKit

/// The one-time purchase that unlocks the app (StoreKit 2). Until it is bought, or unlocked with an
/// offer code made in App Store Connect, only the paywall shows and the audio never starts
/// (`AudioIO.locked`), so iOS isn't offered Audiomaxxer as an output either.
///
/// The trial opens the app for 10 minutes, once. It is a purchase too, a free one (guideline 3.1.1),
/// so the App Store remembers for the Apple Account that it was used, and when it started.
///
/// Whether it is unlocked is remembered on the phone, so a paid app starts at once, also offline
/// and in the background. After that only a refund locks it again: StoreKit finding nothing (signed
/// out of the Apple Account, say) doesn't.
@MainActor
final class Store: ObservableObject {

    static let shared = Store()

    nonisolated static let productID = "com.hreinsson.SoundMaXXer.unlock"

    nonisolated static let trialID = "com.hreinsson.SoundMaXXer.trial10min"

    enum Access { case checking, locked, trial, unlocked }

    /// `.checking` only for a moment at launch, when no purchase is remembered on this phone.
    @Published private(set) var access: Access {
        didSet { if access != oldValue { onAccess?(access) } }
    }
    /// The app can be used: unlocked, or in its trial.
    var isOpen: Bool { access == .unlocked || access == .trial }
    /// The product, with its price in the user's currency. nil until the App Store has answered.
    @Published private(set) var product: Product?
    @Published private var trialProduct: Product?
    @Published private var trialUsed = false
    /// The App Store has the trial and this Apple Account hasn't used it.
    var trialOffered: Bool { trialProduct != nil && !trialUsed }
    /// The App Store gave no product: offline, or the purchase isn't set up there.
    @Published private(set) var productFailed = false
    /// A purchase or restore is under way.
    @Published private(set) var busy = false
    /// What the last try came to, when it needs saying.
    @Published private(set) var message: String?

    /// Apple's payment sheet is opening by itself (`offer`): no pop-up of ours yet.
    @Published private(set) var offering = true
    private var offered = false

    /// Called at every change of `access`.
    var onAccess: ((Access) -> Void)?

    private let log = Logger(subsystem: "com.hreinsson.SoundMaXXer", category: "store")
    /// The store the remembered purchase was made in ("Production", "Sandbox", "Xcode").
    private static let rememberedKey = "unlockedIn"
    /// The trial that has run out, so that setting the clock back doesn't bring it back.
    private static let trialOverKey = "trialOver"
    private let defaults: UserDefaults
    private let trialLength: TimeInterval
    private var trialEnd: Task<Void, Never>?
    private var updates: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, trialLength: TimeInterval = 10 * 60) {
        self.defaults = defaults
        self.trialLength = trialLength
        access = defaults.string(forKey: Self.rememberedKey) == nil ? .checking : .unlocked
        // Purchases that arrive by themselves: an offer code, Ask to Buy approved, one made on
        // another device, a refund.
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                guard case .verified(let t) = result, [Self.productID, Self.trialID].contains(t.productID) else { continue }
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

    deinit {
        updates?.cancel()
        trialEnd?.cancel()
    }

    /// Whether the app is unlocked, or in its trial, once StoreKit has answered.
    func isUnlocked() async -> Bool {
        while access == .checking { try? await Task.sleep(for: .milliseconds(50)) }
        return isOpen
    }

    /// Looks the purchase up on the phone, or else the trial.
    func check() async {
        for await result in Transaction.currentEntitlements(for: Self.productID) {
            if case .verified(let t) = result, t.revocationDate == nil { return apply(t) }
        }
        guard access == .unlocked else {
            let trial = await Transaction.latest(for: Self.trialID)
            // Bought meanwhile.
            guard access != .unlocked else { return }
            if case .verified(let t)? = trial { apply(t) } else if access != .trial { access = .locked }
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
        if t.productID == Self.trialID { return applyTrial(t) }
        if t.revocationDate != nil { return lock("the purchase was refunded") }
        defaults.set(t.environment.rawValue, forKey: Self.rememberedKey)
        message = nil
        if access != .unlocked { log.notice("unlocked (\(t.environment.rawValue, privacy: .public))") }
        access = .unlocked
        trialEnd?.cancel()
    }

    /// Open until 10 minutes after the trial was first started, on whichever phone that was.
    private func applyTrial(_ t: Transaction) {
        trialUsed = true
        guard access != .unlocked else { return }
        trialEnd?.cancel()
        // Not more than the whole trial, if the phone's clock is behind.
        let left = min(trialLength, t.originalPurchaseDate.addingTimeInterval(trialLength).timeIntervalSinceNow)
        let over = defaults.string(forKey: Self.trialOverKey) == String(t.originalID)
        guard t.revocationDate == nil, left > 0, !over else { return endTrial(t) }
        trialEnd = Task { [weak self] in
            // Goes on counting while the app is suspended.
            do { try await Task.sleep(for: .seconds(left)) } catch { return }
            self?.endTrial(t)
        }
        message = nil
        if access != .trial { log.notice("trial: \(Int(left)) s left") }
        access = .trial
    }

    private func endTrial(_ t: Transaction) {
        defaults.set(String(t.originalID), forKey: Self.trialOverKey)
        guard access != .unlocked else { return }
        if access == .trial { log.notice("locked: the trial is over") }
        access = .locked
    }

    private func lock(_ why: String) {
        log.notice("locked: \(why, privacy: .public)")
        defaults.removeObject(forKey: Self.rememberedKey)
        // Somebody who just got a refund isn't asked to pay by itself.
        offered = true
        offering = false
        access = .locked
    }

    /// The App Store's price with the currency sign after the amount: "$2.00" becomes "2.00$".
    /// Prices that already end with it ("29,00 kr") stay as they are.
    nonisolated static func priceText(_ displayPrice: String) -> String {
        guard let first = displayPrice.firstIndex(where: \.isNumber), first != displayPrice.startIndex else { return displayPrice }
        let sign = displayPrice[..<first].trimmingCharacters(in: .whitespaces)
        return displayPrice[first...].trimmingCharacters(in: .whitespaces) + sign
    }

    /// The App Store's price without empty decimals: "$2.00" becomes "$2", "29,00 kr" becomes "29 kr".
    nonisolated static func shortPriceText(_ displayPrice: String) -> String {
        displayPrice.replacingOccurrences(of: #"[.,]00(?![\d.,])"#, with: "", options: .regularExpression)
    }

    func loadProduct() async {
        productFailed = false
        do {
            let products = try await Product.products(for: [Self.productID, Self.trialID])
            product = products.first { $0.id == Self.productID }
            trialProduct = products.first { $0.id == Self.trialID }
        } catch {
            log.error("product not loaded: \(error.localizedDescription, privacy: .public)")
        }
        productFailed = product == nil
    }

    /// Opens Apple's payment sheet without a tap, once per launch. Our pop-up comes after it, if it
    /// was cancelled or the purchase failed, or instead of it if the App Store doesn't answer.
    func offer(_ purchase: (Product) async throws -> Product.PurchaseResult) async {
        guard !offered else { return }
        offered = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if self?.product == nil { self?.offering = false }
        }
        if product == nil { await loadProduct() }
        log.notice("offer: product \(self.product != nil), offering \(self.offering)")
        if offering, access == .locked { await buy(purchase) }
        offering = false
    }

    /// `purchase` shows Apple's payment sheet over the window it was called from (SwiftUI's
    /// `\.purchase` action).
    func buy(_ purchase: (Product) async throws -> Product.PurchaseResult) async {
        await pay(for: product, purchase)
    }

    /// The same sheet, for the free trial.
    func startTrial(_ purchase: (Product) async throws -> Product.PurchaseResult) async {
        await pay(for: trialProduct, purchase)
    }

    private func pay(for product: Product?, _ purchase: (Product) async throws -> Product.PurchaseResult) async {
        guard let product, !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        let started = ContinuousClock.now
        do {
            let result = try await purchase(product)
            log.notice("payment sheet: \(product.id == Self.trialID ? "trial " : "", privacy: .public)\(Self.name(result), privacy: .public) after \(started.duration(to: .now), privacy: .public)")
            switch result {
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
            log.notice("payment sheet: cancelled (error) after \(started.duration(to: .now), privacy: .public)")
        } catch {
            log.error("payment sheet: \(String(describing: error), privacy: .public) after \(started.duration(to: .now), privacy: .public)")
            message = "\(product.id == Self.trialID ? "The trial didn't start" : "The purchase didn't go through"): \(error.localizedDescription)"
        }
    }

    private static func name(_ r: Product.PurchaseResult) -> String {
        switch r {
        case .success: "bought"
        case .pending: "pending"
        case .userCancelled: "cancelled"
        @unknown default: "unknown"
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
        if access == .locked { message = "No purchase found on this Apple Account." }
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
