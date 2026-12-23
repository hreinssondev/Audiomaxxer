import AppIntents

/// "Start Audiomaxxer": the Control Center button, also an action in Shortcuts. Gets the app
/// running again (launching it if needed), its audio going and its connection to the output
/// checked, without opening it. iOS lets no app choose the output, so if iOS has gone back to
/// the speaker the user still picks Audiomaxxer in the output list.
///
/// Compiled into the app and the widget extension: the button needs the type, but iOS runs it in
/// the app (`allowedExecutionTargets`), the only one with the audio.
struct StartIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Start Audiomaxxer"
    static let description = IntentDescription(
        "Starts Audiomaxxer in the background, or restarts its audio and connection if it is already running.")

    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    /// In the background; the app only opens if its audio can't be started from there.
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        // Before the first unlock after a reboot the setups can't be read yet.
        guard !AppModel.settingsLocked else { throw StartError.locked }
        let model = AppModel.shared
        guard await Store.shared.isUnlocked() else {
            ConnectionLog.add("Start button: not unlocked, opening the app")
            try await continueInForeground(alwaysConfirm: false)
            return .result()
        }
        if await !model.io.startFromButton() {
            ConnectionLog.add("Start button: the audio doesn't start in the background, opening the app")
            try await continueInForeground(alwaysConfirm: false)
        }
        #endif
        return .result()
    }
}

enum StartError: Error, CustomLocalizedStringResourceConvertible {
    case locked

    var localizedStringResource: LocalizedStringResource { "Unlock your iPhone first." }
}
