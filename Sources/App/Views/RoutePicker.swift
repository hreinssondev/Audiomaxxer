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
/// "Change Output" (2026-12-16, the status-line menu while Audiomaxxer is the output): `openNow`
/// mounts it only for one opening. It opens itself and calls `onClose` once iOS's picker has
/// closed (or never opened), so the status line can take it away again at once.
///
/// "Play without Audiomaxxer" opens it too (0.5.0) and ends Audiomaxxer while it is open. When iOS
/// ends an extension's session while it isn't looking for devices, it kills the app as well; it
/// looks for them while its picker is open and about 3 s after. In the system logs of 2026-12-14
/// the app survived every release made then, and none of the others (18 of 18).
struct SystemRoutePicker: UIViewRepresentable {
    var openNow = false
    var onOpen: (() -> Void)?
    /// Whether iOS's picker had opened at all.
    var onClose: ((_ opened: Bool) -> Void)?

    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        var onOpen: (() -> Void)?
        var onClose: ((Bool) -> Void)?
        var opened = false
        private var closed = false

        func close() {
            guard !closed else { return }
            closed = true
            onClose?(opened)
        }

        func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            MainActor.assumeIsolated {
                guard !opened else { return }
                opened = true
                onOpen?()
            }
        }

        func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            MainActor.assumeIsolated { close() }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> FilledRoutePickerView {
        let v = FilledRoutePickerView()
        // Invisible: the status line shows through; the picker's button takes the tap.
        v.tintColor = .clear
        v.activeTintColor = .clear
        if openNow {
            let c = context.coordinator
            c.onOpen = onOpen
            c.onClose = onClose
            v.delegate = c
            Task { @MainActor [weak v] in
                // After the menu has gone: iOS won't present over a menu still closing.
                try? await Task.sleep(for: .milliseconds(400))
                guard let v, v.window != nil else { c.close(); return }
                let result = v.present()
                Logger(subsystem: "com.hreinsson.SoundMaXXer", category: "picker")
                    .notice("change output: \(result, privacy: .public)")
                try? await Task.sleep(for: .seconds(1.5))
                if !c.opened { c.close() }
            }
        }
        return v
    }

    func updateUIView(_ v: FilledRoutePickerView, context: Context) {
        context.coordinator.onOpen = onOpen
        context.coordinator.onClose = onClose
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
    /// tap's action goes to its button (worked on iOS 27.2, 2026-12-14). Returns what was done.
    func present() -> String {
        guard let b = Self.button(in: self) else {
            return "no button to tap (\(subviews.map { "\(type(of: $0))" }.joined(separator: ", ")))"
        }
        // A target on touchUpInside, or a UIAction (primaryActionTriggered); not both, or it
        // would open twice.
        let events = b.allControlEvents
        let event: UIControl.Event = events.contains(.touchUpInside) || !events.contains(.primaryActionTriggered)
            ? .touchUpInside : .primaryActionTriggered
        b.sendActions(for: event)
        return "sent \(event == .touchUpInside ? "touchUpInside" : "primaryActionTriggered") to \(type(of: b))"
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
/// AudioIO.startAirPlay), "Change Output" (where the processed sound plays, with Audiomaxxer
/// kept as the output: the speaker, the connected device, AirPlay receivers, or iOS's own picker
/// via "Other Device…", `SystemRoutePicker(openNow:)`) and "Play without Audiomaxxer"
/// (`AudioIO.release`). The menu is set once
/// and only replaced when the output changes, so SwiftUI's redraws never touch it; the AirPlay
/// list is built each time it opens.
struct ReleaseMenuButton: UIViewRepresentable {
    /// Where the processed sound plays now, and the phone's own output.
    let routeName: String
    let localRouteName: String
    let airPlayName: String?
    let enabled: Bool
    let changeOutput: () -> Void
    let action: () -> Void

    final class Coordinator {
        var key: String?
        var changeOutput: (() -> Void)?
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
        c.changeOutput = changeOutput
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
        // Separate parts, so the local outputs don't wait for the AirPlay search.
        let local = UIDeferredMenuElement.uncached { completion in
            Task { @MainActor in completion(Self.localItems()) }
        }
        let remote = UIDeferredMenuElement.uncached { completion in
            Task { @MainActor in
                await AudioIO.shared.airPlayBrowser.ready()
                completion([UIMenu(title: "AirPlay", options: .displayInline,
                                   children: Self.receiverItems())])
            }
        }
        let other = UIAction(title: "Other Device…", subtitle: "Then choose Audiomaxxer again",
                             image: UIImage(systemName: "list.bullet")) { _ in c.changeOutput?() }
        let change = UIMenu(title: "Change Output", subtitle: routeName,
                            image: UIImage(systemName: "hifispeaker.2"),
                            children: [UIMenu(options: .displayInline, children: [local]), remote,
                                       UIMenu(options: .displayInline, children: [other])])
        let item = UIAction(title: "Play without Audiomaxxer", subtitle: "Back to \(localRouteName)",
                            image: UIImage(systemName: "speaker.wave.2")) { _ in c.action?() }
        b.menu = UIMenu(children: [airPlay, change, item])
    }

    /// Change Output: the iPhone's speaker and the device iOS has connected (AudioIO.playOnSpeaker).
    @MainActor private static func localItems() -> [UIMenuElement] {
        let io = AudioIO.shared
        let local = io.airPlay == nil
        let onSpeaker = io.routeKind == .speaker
        var items: [UIMenuElement] = [
            UIAction(title: "iPhone Speaker", image: UIImage(systemName: "iphone"),
                     state: local && onSpeaker ? .on : .off) { _ in io.playOnSpeaker() },
        ]
        if let d = io.externalDevice {
            items.append(UIAction(title: d.name, image: UIImage(systemName: icon(d.kind)),
                                  state: local && !onSpeaker ? .on : .off) { _ in io.playOnDevice() })
        } else {
            items.append(UIAction(title: "No headphones or Bluetooth connected", attributes: .disabled) { _ in })
        }
        return items
    }

    private static func icon(_ kind: OutputKind) -> String {
        switch kind {
        case .bluetooth, .wired: "headphones"
        case .usb: "cable.connector"
        case .carPlay: "car"
        default: "hifispeaker"
        }
    }

    @MainActor private static func airPlayItems() -> [UIMenuElement] {
        let io = AudioIO.shared
        return [
            UIAction(title: "This iPhone", subtitle: io.localRouteName, image: UIImage(systemName: "iphone"),
                     state: io.airPlay == nil ? .on : .off) { _ in io.stopAirPlay() },
        ] + receiverItems()
    }

    /// The AirPlay receivers found, or a line saying there are none.
    @MainActor private static func receiverItems() -> [UIMenuElement] {
        let io = AudioIO.shared
        let current = io.airPlay?.id
        var items: [UIMenuElement] = []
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
