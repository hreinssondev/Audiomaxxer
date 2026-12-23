import SwiftUI

@main
struct AudiomaxxerApp: App {
    @StateObject private var model = AppModel.shared
    @StateObject private var store = Store.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            // The paywall takes the app's place, so there is nothing behind it to get to.
            ZStack {
                switch store.access {
                case .unlocked:
                    ContentView()
                        .environmentObject(model)
                        .environmentObject(model.io)
                case .locked:
                    PaywallView(hasSetups: !model.firstLaunch)
                        .environmentObject(store)
                        .transition(.opacity)
                case .checking:
                    Theme.background.ignoresSafeArea()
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
