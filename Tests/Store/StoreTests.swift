import StoreKit
import StoreKitTest
import SwiftUI
import XCTest
@testable import StoreTestHost

/// The purchase logic (Sources/App/Store.swift) against StoreKit's local test server.
@MainActor
final class StoreTests: XCTestCase {
    private var session: SKTestSession!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Unlock", withExtension: "storekit"))
        session = try SKTestSession(contentsOf: url)
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
        UserDefaults().removePersistentDomain(forName: "storetest")
        defaults = UserDefaults(suiteName: "storetest")
        try await Task.sleep(for: .milliseconds(300))
    }

    /// Buys over the test app's window, as the paywall does.
    private func pay(_ product: Product) async throws -> Product.PurchaseResult {
        let window = try XCTUnwrap(NSApp.windows.first)
        return try await product.purchase(confirmIn: window)
    }

    private func wait(_ what: String, _ store: Store, for access: Store.Access) async {
        for _ in 0..<100 where store.access != access { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(store.access, access, what)
    }

    func testStartsLockedAndBuyingUnlocks() async throws {
        let store = Store(defaults: defaults)
        XCTAssertEqual(store.access, .checking)
        var changes: [Store.Access] = []
        store.onAccess = { changes.append($0) }
        let unlocked = await store.isUnlocked()
        XCTAssertFalse(unlocked)
        await store.loadProduct()
        XCTAssertEqual(store.product?.displayPrice, "$2.00")
        await store.buy(pay)
        XCTAssertEqual(store.access, .unlocked)
        XCTAssertEqual(changes, [.locked, .unlocked])
        XCTAssertNil(store.message)
        // Next launch: unlocked from the first moment, and still after StoreKit answered.
        let next = Store(defaults: defaults)
        XCTAssertEqual(next.access, .unlocked)
        await next.check()
        XCTAssertEqual(next.access, .unlocked)
    }

    func testReinstalledAppFindsThePurchase() async throws {
        try await session.buyProduct(identifier: Store.productID)
        let store = Store(defaults: defaults)
        await wait("bought earlier, nothing remembered", store, for: .unlocked)
    }

    func testPurchaseFromElsewhereUnlocksByItself() async throws {
        let store = Store(defaults: defaults)
        await wait("nothing bought", store, for: .locked)
        try await session.buyProduct(identifier: Store.productID)
        await wait("code redeemed or bought elsewhere", store, for: .unlocked)
    }

    func testRefundLocks() async throws {
        let store = Store(defaults: defaults)
        await wait("nothing bought", store, for: .locked)
        await store.loadProduct()
        await store.buy(pay)
        XCTAssertEqual(store.access, .unlocked)
        let id = try XCTUnwrap(session.allTransactions().first?.identifier)
        try session.refundTransaction(identifier: id)
        await wait("refunded while running", store, for: .locked)
        let next = Store(defaults: defaults)
        await wait("still locked at the next launch", next, for: .locked)
    }

    func testRefundWhileClosedLocksAtLaunch() async throws {
        try await session.buyProduct(identifier: Store.productID)
        let id = try XCTUnwrap(session.allTransactions().first?.identifier)
        try session.refundTransaction(identifier: id)
        try await Task.sleep(for: .milliseconds(500))
        defaults.set("Production", forKey: "unlockedIn")
        let store = Store(defaults: defaults)
        XCTAssertEqual(store.access, .unlocked)
        await wait("refunded while closed", store, for: .locked)
    }

    func testStaysUnlockedWhenStoreKitFindsNothing() async throws {
        defaults.set("Production", forKey: "unlockedIn")
        let store = Store(defaults: defaults)
        await store.check()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(store.access, .unlocked)
    }

    func testAskToBuy() async throws {
        session.askToBuyEnabled = true
        let store = Store(defaults: defaults)
        await wait("nothing bought", store, for: .locked)
        await store.loadProduct()
        await store.buy(pay)
        XCTAssertEqual(store.access, .locked)
        XCTAssertNotNil(store.message)
        let id = try XCTUnwrap(session.allTransactions().first?.identifier)
        try session.approveAskToBuyTransaction(identifier: id)
        await wait("approved", store, for: .unlocked)
        XCTAssertNil(store.message)
    }

    func testFailures() async throws {
        let store = Store(defaults: defaults)
        await wait("nothing bought", store, for: .locked)
        try await session.setSimulatedError(.generic(.networkError(URLError(.notConnectedToInternet))), forAPI: .loadProducts)
        await store.loadProduct()
        XCTAssertTrue(store.productFailed)
        try await session.setSimulatedError(nil, forAPI: .loadProducts)
        await store.loadProduct()
        XCTAssertFalse(store.productFailed)
        try await session.setSimulatedError(.generic(.userCancelled), forAPI: .purchase)
        await store.buy(pay)
        XCTAssertNil(store.message, "cancelling says nothing")
        try await session.setSimulatedError(.generic(.networkError(URLError(.notConnectedToInternet))), forAPI: .purchase)
        await store.buy(pay)
        XCTAssertNotNil(store.message)
        XCTAssertEqual(store.access, .locked)
        XCTAssertFalse(store.busy)
    }

    func testRestore() async throws {
        let store = Store(defaults: defaults)
        await wait("nothing bought", store, for: .locked)
        await store.restore()
        XCTAssertEqual(store.access, .locked)
        XCTAssertEqual(store.message, "No purchase found on this Apple Account.")
    }

    /// Draws the paywall at iPhone size into $PAYWALL_PNG, over the screenshot $PAYWALL_BACK.
    func testDrawPaywall() async throws {
        guard let path = ProcessInfo.processInfo.environment["PAYWALL_PNG"] else { throw XCTSkip("no PAYWALL_PNG") }
        let store = Store(defaults: defaults)
        await wait("nothing bought", store, for: .locked)
        await store.loadProduct()
        // An iPhone 12 Pro's screen: 390 x 844 points at 3x, with its safe areas.
        let size = NSSize(width: 390, height: 844)
        let view = NSHostingView(rootView: PaywallView(hasSetups: true).environmentObject(store)
            .frame(width: size.width, height: size.height)
            .background {
                // The app behind it isn't built for the Mac: a screenshot of it, if there is one.
                if let back = ProcessInfo.processInfo.environment["PAYWALL_BACK"].flatMap(NSImage.init(contentsOfFile:)) {
                    Image(nsImage: back).resizable()
                }
            }
            .background(Theme.background)
            .environment(\.colorScheme, .dark))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .seconds(1))
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1170, pixelsHigh: 2532,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }
}
