import AVKit
import SwiftUI
import os

/// iOS's own output picker (AVRoutePickerView), laid invisibly over the status line so a tap
/// lands on its own button.
///
/// Having it in the view tree links this app's audio session to the shared output: once
/// Audiomaxxer is chosen, our own output could be dragged onto the Audiomaxxer device too and
/// loop (see `.reference/effectdeck/.../RoutePicker.swift`). Tested on the iPhone 2026-12-13:
/// choosing Audiomaxxer here kept our output on the speaker, but leaving the picker mounted
/// afterwards seemed to make iOS switch the output straight back. So it is mounted only while the
/// app isn't in the background and Audiomaxxer isn't the output. If our output is ever dragged
/// along, the picker comes off and `AudioIO.leaveLoop` restarts the session.
///
/// It can't switch away from Audiomaxxer: it marks the app's own output (the speaker) as
/// selected. Once Audiomaxxer is chosen the status line is a menu instead, whose "Play without
/// Audiomaxxer" asks the extension to end its session (`AudioIO.release`).
///
/// It must stay mounted while the app is merely inactive: iOS makes the app inactive while it
/// opens the picker, and removing the view then cancels it ("Error occurred while attempting to
/// present remote view controller"; the tap only flickers).
///
/// It tells AudioIO when it opens and closes (a choice made in it can be retried by opening it
/// again, `AudioIO.queuePicker`) and registers itself so AudioIO can open it.
struct SystemRoutePicker: UIViewRepresentable {
    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            MainActor.assumeIsolated { AudioIO.shared.pickerWillPresent() }
        }

        func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            MainActor.assumeIsolated { AudioIO.shared.pickerDidDismiss() }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> FilledRoutePickerView {
        let v = FilledRoutePickerView()
        // Invisible: the status line shows through; the picker's button takes the tap.
        v.tintColor = .clear
        v.activeTintColor = .clear
        v.delegate = context.coordinator
        AudioIO.shared.pickerView = v
        return v
    }

    func updateUIView(_ v: FilledRoutePickerView, context: Context) {}

    static func dismantleUIView(_ v: FilledRoutePickerView, coordinator: Coordinator) {
        if AudioIO.shared.pickerView === v { AudioIO.shared.pickerView = nil }
    }
}

/// Stretches the picker's button over the whole view, so all of the status line opens it.
final class FilledRoutePickerView: AVRoutePickerView {
    private var logged = false

    override func layoutSubviews() {
        super.layoutSubviews()
        for s in subviews { s.frame = bounds }
        if !logged, bounds.width > 0 {
            logged = true
            let tree = subviews.map { "\(type(of: $0)) \($0.frame)" }.joined(separator: ", ")
            Logger(subsystem: "com.hreinsson.SoundMaXXer", category: "picker")
                .notice("route picker \(self.bounds.debugDescription, privacy: .public): \(tree, privacy: .public)")
        }
    }

    /// Opens iOS's picker as a tap on it would. AVRoutePickerView has no call for that, so the
    /// tap's action goes to its button. Returns what was done, for the connection log.
    func present() -> String {
        guard let b = Self.button(in: self) else {
            let tree = subviews.map { "\(type(of: $0))" }.joined(separator: ", ")
            return "no button to tap (\(tree))"
        }
        // A target on touchUpInside, or a UIAction (primaryActionTriggered); not both, or it
        // would open twice.
        let events = b.allControlEvents
        let event: UIControl.Event = events.contains(.touchUpInside) || !events.contains(.primaryActionTriggered)
            ? .touchUpInside : .primaryActionTriggered
        b.sendActions(for: event)
        return "sent \(event == .touchUpInside ? "touchUpInside" : "primaryActionTriggered") to \(type(of: b))"
            + " (events \(events.rawValue))"
    }

    private static func button(in v: UIView) -> UIButton? {
        for s in v.subviews {
            if let b = s as? UIButton { return b }
            if let b = button(in: s) { return b }
        }
        return nil
    }
}

/// The status line's menu while Audiomaxxer is the output: an invisible UIKit button whose
/// native menu has "AirPlay" (where the processed sound plays: this iPhone or a receiver, see
/// AudioIO.startAirPlay) and "Play without Audiomaxxer" (`AudioIO.release`). The menu is set once
/// and only replaced when the output changes, so SwiftUI's redraws never touch it; the AirPlay
/// list is built each time it opens.
struct ReleaseMenuButton: UIViewRepresentable {
    /// Where the processed sound plays now, and the phone's own output.
    let routeName: String
    let localRouteName: String
    let airPlayName: String?
    let enabled: Bool
    let action: () -> Void

    final class Coordinator {
        var key: String?
        var action: (() -> Void)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIButton {
        let b = UIButton(type: .custom)
        b.showsMenuAsPrimaryAction = true
        return b
    }

    func updateUIView(_ b: UIButton, context: Context) {
        let c = context.coordinator
        c.action = action
        if b.isEnabled != enabled { b.isEnabled = enabled }
        let key = "\(routeName)|\(localRouteName)|\(airPlayName ?? "")"
        guard c.key != key else { return }
        c.key = key
        let receivers = UIDeferredMenuElement.uncached { completion in
            Task { @MainActor in
                await AudioIO.shared.airPlayBrowser.ready()
                completion(Self.airPlayItems())
            }
        }
        let airPlay = UIMenu(title: "AirPlay", subtitle: airPlayName ?? "Off",
                             image: UIImage(systemName: "airplay.audio"), children: [receivers])
        let item = UIAction(title: "Play without Audiomaxxer", subtitle: "Back to \(localRouteName)",
                            image: UIImage(systemName: "speaker.wave.2")) { _ in c.action?() }
        b.menu = UIMenu(children: [airPlay, item])
    }

    @MainActor private static func airPlayItems() -> [UIMenuElement] {
        let io = AudioIO.shared
        let current = io.airPlay?.id
        var items: [UIMenuElement] = [
            UIAction(title: "This iPhone", subtitle: io.localRouteName, image: UIImage(systemName: "iphone"),
                     state: current == nil ? .on : .off) { _ in io.stopAirPlay() },
        ]
        let receivers = io.airPlayBrowser.receivers
        for r in receivers {
            items.append(UIAction(title: r.name, subtitle: r.supported ? nil : "Not supported (needs pairing)",
                                  image: UIImage(systemName: "hifireceiver"),
                                  attributes: r.supported ? [] : .disabled,
                                  state: current == r.id ? .on : .off) { _ in
                if io.airPlay?.id != r.id { io.startAirPlay(r) }
            })
        }
        if receivers.isEmpty {
            items.append(UIAction(title: "No AirPlay receivers found", attributes: .disabled) { _ in })
        }
        return items
    }
}
