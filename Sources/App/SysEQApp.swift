import SwiftUI

@main
struct SysEQApp: App {
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .environmentObject(model.io)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}
