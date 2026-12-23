import SwiftUI

@main
struct AudiomaxxerApp: App {
    @StateObject private var model = AppModel.shared
    @StateObject private var store = Store.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .environmentObject(model.io)
                .environmentObject(store)
                // Behind the paywall it is only a picture.
                .allowsHitTesting(store.access == .unlocked)
                .accessibilityHidden(store.access != .unlocked)
                .overlay {
                    if store.access == .locked {
                        PaywallView(hasSetups: !model.firstLaunch)
                            .environmentObject(store)
                            .transition(.opacity)
                    }
                }
                .animation(.default, value: store.access)
                // Back in the app: unlocked elsewhere, or refunded, meanwhile.
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await store.check() } }
                }
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}
