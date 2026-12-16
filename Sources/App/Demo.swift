import Foundation

/// For App Store screenshots: `devicectl device process launch … -- -demoStatus` shows the app as
/// if audio were coming in and going to the iPhone speaker ("iPhone Speaker", whatever the phone's
/// language), so the status line and the output's buttons look as in use. Always off in release
/// builds.
enum Demo {
    #if DEBUG
    static let on = ProcessInfo.processInfo.arguments.contains("-demoStatus")
    #else
    static let on = false
    #endif
}
