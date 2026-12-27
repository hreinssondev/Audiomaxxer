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
    /// The trial's start, in place of the Keychain.
    private var trialStart: Date?
    private var trial: TrialRecord { TrialRecord { self.trialStart } write: { self.trialStart = $0 } }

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
        let store = Store(defaults: defaults, trial: trial)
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
        let next = Store(defaults: defaults, trial: trial)
        XCTAssertEqual(next.access, .unlocked)
        await next.check()
        XCTAssertEqual(next.access, .unlocked)
    }

    func testOpensApplesSheetOnce() async throws {
        let store = Store(defaults: defaults, trial: trial)
        await wait("nothing bought", store, for: .locked)
        XCTAssertTrue(store.offering)
        var asked = 0
        await store.offer { _ in asked += 1; return .userCancelled }
        XCTAssertEqual(asked, 1)
        XCTAssertFalse(store.offering, "cancelled: our pop-up")
        XCTAssertNil(store.message)
        await store.offer { _ in asked += 1; return .userCancelled }
        XCTAssertEqual(asked, 1, "not again in this run")
        await store.buy(pay)
        XCTAssertEqual(store.access, .unlocked, "the pop-up's button still buys")
    }

    func testOfferUnlocksWhenPaid() async throws {
        let store = Store(defaults: defaults, trial: trial)
        await wait("nothing bought", store, for: .locked)
        await store.offer(pay)
        XCTAssertEqual(store.access, .unlocked)
    }

    func testNoSheetWithoutTheAppStore() async throws {
        try await session.setSimulatedError(.generic(.networkError(URLError(.notConnectedToInternet))), forAPI: .loadProducts)
        let store = Store(defaults: defaults, trial: trial)
        await wait("nothing bought", store, for: .locked)
        var asked = 0
        await store.offer { _ in asked += 1; return .userCancelled }
        XCTAssertEqual(asked, 0)
        XCTAssertFalse(store.offering, "our pop-up, with Try again")
        XCTAssertTrue(store.productFailed)
        try await session.setSimulatedError(nil, forAPI: .loadProducts)
    }

    func testTrialOpensTheAppOnce() async throws {
        let store = Store(defaults: defaults, trial: trial, trialLength: 3)
        await wait("nothing bought", store, for: .locked)
        XCTAssertTrue(store.trialOffered)
        store.startTrial()
        XCTAssertEqual(store.access, .trial)
        XCTAssertTrue(store.isOpen)
        XCTAssertFalse(store.trialOffered)
        await store.check()
        XCTAssertEqual(store.access, .trial, "back in the app")
        await wait("the app started again during the trial", Store(defaults: defaults, trial: trial, trialLength: 3), for: .trial)
        await wait("the time is up", store, for: .locked)
        XCTAssertFalse(store.trialOffered)
        store.startTrial()
        XCTAssertEqual(store.access, .locked, "not a second time")
        // Set back, the clock would say there is time left.
        let next = Store(defaults: defaults, trial: trial, trialLength: 600)
        await wait("over is over", next, for: .locked)
        XCTAssertFalse(next.trialOffered)
        await next.loadProduct()
        await next.buy(pay)
        XCTAssertEqual(next.access, .unlocked, "it can still be bought")
    }

    func testBuyingDuringTheTrial() async throws {
        let store = Store(defaults: defaults, trial: trial, trialLength: 2)
        await wait("nothing bought", store, for: .locked)
        store.startTrial()
        XCTAssertEqual(store.access, .trial)
        try await session.buyProduct(identifier: Store.productID)
        await wait("code redeemed or bought elsewhere", store, for: .unlocked)
        try await Task.sleep(for: .seconds(2.5))
        await store.check()
        XCTAssertEqual(store.access, .unlocked, "after the trial's time")
    }

    func testNoTrialWithoutTheKeychain() async throws {
        let unreadable = TrialRecord { throw TrialRecord.KeychainError(status: -1) } write: { _ in }
        let store = Store(defaults: defaults, trial: unreadable)
        await wait("nothing bought", store, for: .locked)
        XCTAssertFalse(store.trialOffered, "it may have been used")
        let unwritable = TrialRecord { nil } write: { _ in throw TrialRecord.KeychainError(status: -1) }
        let other = Store(defaults: defaults, trial: unwritable)
        await wait("nothing bought", other, for: .locked)
        other.startTrial()
        XCTAssertEqual(other.access, .locked)
        XCTAssertNotNil(other.message)
    }

    /// The real one, under a name of its own.
    func testTrialRecordInTheKeychain() throws {
        let record = TrialRecord.keychain(service: "com.hreinsson.storetest.\(UUID().uuidString)")
        defer { try? record.write(nil) }
        XCTAssertNil(try record.read())
        let now = Date.now
        try record.write(now)
        XCTAssertEqual(try XCTUnwrap(record.read()).timeIntervalSince(now), 0, accuracy: 0.001)
        try record.write(.distantPast)
        XCTAssertEqual(try record.read(), .distantPast)
        try record.write(nil)
        XCTAssertNil(try record.read())
    }

    func testPriceText() {
        for (from, to) in [("$2.00", "2.00$"), ("€1,99", "1,99€"), ("29,00 kr", "29,00 kr"), ("CHF 2.00", "2.00CHF"), ("¥300", "300¥")] {
            XCTAssertEqual(Store.priceText(from), to)
        }
        for (from, to) in [("$2.00", "$2"), ("29,00 kr", "29 kr"), ("$1.99", "$1.99"), ("¥300", "¥300"),
                           ("₩3,000", "₩3,000"), ("1.000,00 €", "1.000 €"), ("₹1,00,000.00", "₹1,00,000")] {
            XCTAssertEqual(Store.shortPriceText(from), to)
        }
    }

    func testReinstalledAppFindsThePurchase() async throws {
        try await session.buyProduct(identifier: Store.productID)
        let store = Store(defaults: defaults, trial: trial)
        await wait("bought earlier, nothing remembered", store, for: .unlocked)
    }

    func testPurchaseFromElsewhereUnlocksByItself() async throws {
        let store = Store(defaults: defaults, trial: trial)
        await wait("nothing bought", store, for: .locked)
        try await session.buyProduct(identifier: Store.productID)
        await wait("code redeemed or bought elsewhere", store, for: .unlocked)
    }

    /// The free code of the test store, which its redeem sheet lists.
    func testOfferCodeUnlocks() async throws {
        let store = Store(defaults: defaults, trial: trial)
        await wait("nothing bought", store, for: .locked)
        let t = try await session.buyProduct(identifier: Store.productID, options: [.codeOffer(referenceName: "Friends and family")])
        XCTAssertEqual(t.offer?.type, .code)
        XCTAssertEqual(t.price, 0)
        await wait("code redeemed", store, for: .unlocked)
    }

    func testRefundLocks() async throws {
        let store = Store(defaults: defaults, trial: trial)
        await wait("nothing bought", store, for: .locked)
        await store.loadProduct()
        await store.buy(pay)
        XCTAssertEqual(store.access, .unlocked)
        let id = try XCTUnwrap(session.allTransactions().first?.identifier)
        try session.refundTransaction(identifier: id)
        await wait("refunded while running", store, for: .locked)
        let next = Store(defaults: defaults, trial: trial)
        await wait("still locked at the next launch", next, for: .locked)
    }

    func testRefundWhileClosedLocksAtLaunch() async throws {
        // Now and then StoreKit's test server doesn't pass a refund on (it has it, but the purchase
        // stays valid in here for good): buy and refund again then.
        var refunded = false
        for _ in 0..<5 where !refunded {
            session.clearTransactions()
            try await Task.sleep(for: .milliseconds(200))
            try await session.buyProduct(identifier: Store.productID)
            let id = try XCTUnwrap(session.allTransactions().first?.identifier)
            try session.refundTransaction(identifier: id)
            for _ in 0..<10 where !refunded {
                try await Task.sleep(for: .milliseconds(100))
                if case .verified(let t)? = await Transaction.latest(for: Store.productID) { refunded = t.revocationDate != nil }
            }
        }
        XCTAssertTrue(refunded, "StoreKit knows of the refund")
        defaults.set("Production", forKey: "unlockedIn")
        let store = Store(defaults: defaults, trial: trial)
        XCTAssertEqual(store.access, .unlocked)
        await wait("refunded while closed", store, for: .locked)
    }

    func testStaysUnlockedWhenStoreKitFindsNothing() async throws {
        defaults.set("Production", forKey: "unlockedIn")
        let store = Store(defaults: defaults, trial: trial)
        await store.check()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(store.access, .unlocked)
    }

    func testAskToBuy() async throws {
        session.askToBuyEnabled = true
        let store = Store(defaults: defaults, trial: trial)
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
        let store = Store(defaults: defaults, trial: trial)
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
        let store = Store(defaults: defaults, trial: trial)
        await wait("nothing bought", store, for: .locked)
        await store.restore()
        XCTAssertEqual(store.access, .locked)
        XCTAssertEqual(store.message, "No purchase found on this Apple Account.")
    }

    /// A click beside the pop-up makes it swell and settle; it stays.
    func testTapOutsideBounces() async throws {
        let store = Store(defaults: defaults, trial: trial)
        await wait("nothing bought", store, for: .locked)
        await store.offer { _ in .userCancelled }
        let size = NSSize(width: 390, height: 844)
        let view = NSHostingView(rootView: PaywallView().environmentObject(store).tint(Theme.accent)
            .environment(\.colorScheme, .dark).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func frame() throws -> NSBitmapImageRep {
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep
        }
        /// Width of the pop-up's text and buttons (all that is bright), in pixels. Slow: after the
        /// frames have been taken.
        func contentWidth(_ rep: NSBitmapImageRep) -> Int {
            var widest = 0
            for y in stride(from: rep.pixelsHigh / 4, to: rep.pixelsHigh * 3 / 4, by: 6) {
                let row = (0..<rep.pixelsWide).filter {
                    guard let c = rep.colorAt(x: $0, y: y)?.usingColorSpace(.sRGB) else { return false }
                    return c.greenComponent > 0.6
                }
                if let a = row.first, let b = row.last { widest = max(widest, b - a) }
            }
            return widest
        }
        try await Task.sleep(for: .seconds(1))
        let before = contentWidth(try frame())
        XCTAssertGreaterThan(before, 100)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: 20, y: 60), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        var frames: [NSBitmapImageRep] = []
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(15)); frames.append(try frame()) }
        try await Task.sleep(for: .milliseconds(700))
        let widths = frames.map(contentWidth), after = contentWidth(try frame())
        if let path = ProcessInfo.processInfo.environment["PAYWALL_PNG"] {
            // Right after the click: "Only $2 🥺".
            try frames.last?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + ".tapped.png"))
        }
        print("BOUNCE \(before) -> \(widths) -> \(after)")
        XCTAssertGreaterThan(try XCTUnwrap(widths.max()), before + before / 50)
        XCTAssertEqual(Double(after), Double(before), accuracy: 4, "back to its size")
        XCTAssertEqual(store.access, .locked)
    }

    /// Draws the paywall at iPhone size into $PAYWALL_PNG, over the screenshot $PAYWALL_BACK.
    func testDrawPaywall() async throws {
        guard let path = ProcessInfo.processInfo.environment["PAYWALL_PNG"] else { throw XCTSkip("no PAYWALL_PNG") }
        let store = Store(defaults: defaults, trial: trial)
        await wait("nothing bought", store, for: .locked)
        await store.offer { _ in .userCancelled }
        // An iPhone 12 Pro's screen: 390 x 844 points at 3x, with its safe areas.
        let size = NSSize(width: 390, height: 844)
        let view = NSHostingView(rootView: PaywallView().environmentObject(store)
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
