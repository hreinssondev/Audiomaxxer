import AppIntents
import SwiftUI
import WidgetKit

@main
struct AudiomaxxerWidgets: WidgetBundle {
    var body: some Widget {
        StartControl()
    }
}

/// The button for Control Center, the Lock Screen and the Action button.
struct StartControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.hreinsson.SoundMaXXer.start") {
            ControlWidgetButton(action: StartIntent()) {
                Label("Start Audiomaxxer", systemImage: "slider.vertical.3")
            } actionLabel: { starting in
                Label(starting ? "Starting…" : "Start Audiomaxxer", systemImage: "slider.vertical.3")
            }
        }
        .displayName("Start Audiomaxxer")
        .description("Gets the EQ running again without opening the app.")
    }
}
