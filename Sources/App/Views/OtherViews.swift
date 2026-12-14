import DSPKit
import SwiftUI

struct ProfilesView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var io: AudioIO
    @State private var renaming: Profile?
    @State private var newName = ""

    var body: some View {
        List {
            Section {
                ForEach(model.profiles) { p in
                    Button {
                        model.activeID = p.id
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).foregroundStyle(.primary)
                                Text(summary(p)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer()
                            if p.id == model.activeID { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                        }
                    }
                    .swipeActions {
                        if model.profiles.count > 1 {
                            Button("Delete", role: .destructive) { model.deleteProfile(p.id) }
                        }
                        Button("Rename") { newName = p.name; renaming = p }.tint(.blue)
                        Button("Duplicate") { model.addProfile(named: p.name + " copy", copying: p) }.tint(.gray)
                    }
                }
            } footer: {
                Text("Swipe a group to rename, duplicate or delete it.")
            }
            Section {
                Button("New group", systemImage: "plus") { model.addProfile(named: model.nextProfileName) }
            }
            if !io.routeUID.isEmpty {
                Section {
                    Toggle(isOn: Binding(get: { model.isPinnedToCurrentOutput },
                                         set: { model.setPinnedToCurrentOutput($0) })) {
                        Label("Use \(model.active.name) for \(io.routeName)", systemImage: "hifispeaker")
                    }
                } footer: {
                    Text("Switches to this group whenever \(io.routeName) connects.")
                }
            }
        }
        .navigationTitle("Groups")
        .alert("Rename group", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Save") {
                if let r = renaming, let i = model.profiles.firstIndex(where: { $0.id == r.id }),
                   !newName.trimmingCharacters(in: .whitespaces).isEmpty {
                    model.profiles[i].name = newName
                }
                renaming = nil
            }
        }
    }

    private func summary(_ p: Profile) -> String {
        var parts = p.layers.filter { !$0.isFlat }.map {
            ($0.autoEq.map { "AutoEq: \($0.headphone)" } ?? $0.name) + ($0.enabled ? "" : " (off)")
        }
        if !p.pinnedOutputs.isEmpty { parts.append("for " + p.pinnedOutputs.map(\.name).joined(separator: ", ")) }
        return parts.isEmpty ? "Flat" : parts.joined(separator: " · ")
    }
}

/// Opened from the status line: how to choose Audiomaxxer as the output, with a live status that
/// turns green once audio arrives. The status line normally opens iOS's own output picker
/// (RoutePicker.swift); this shows only when it can't (audio not running, or our output looped).
struct OutputGuideView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var io: AudioIO
    @Environment(\.dismiss) private var dismiss

    private var receiving: Bool { model.meters?.receiving ?? false }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Choose Audiomaxxer as the output in Control Center. Your music then plays through the EQ to your current headphones or speaker.")
                        .font(.subheadline).foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 14) {
                        step(1, "music.note", "Start music in any app", "Apple Music, Spotify, Tidal, podcasts…")
                        step(2, "switch.2", "Open Control Center", "Swipe down from the top-right corner.")
                        step(3, "hand.tap", "Long-press the music player", nil)
                        step(4, "airplay.audio", "Tap the AirPlay icon", "Or use the AirPlay button in the music app.")
                        step(5, "checkmark.circle", "Choose “Audiomaxxer”", nil)
                    }
                    .card(padding: 16)

                    status

                    tips

                    Text("Leave Audiomaxxer running in the background. After restarting the iPhone, choose it again.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(16)
            }
            .background(Theme.background)
            .navigationTitle("Choose the output")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.large])
        .presentationBackground(Theme.background)
        .sensoryFeedback(.success, trigger: receiving) { _, now in now }
    }

    private func step(_ n: Int, _ icon: String, _ title: String, _ detail: String?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(.subheadline.weight(.bold)).foregroundStyle(Theme.accent)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Theme.accent.opacity(0.15)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            Image(systemName: icon).font(.title3).foregroundStyle(.secondary).frame(width: 28)
        }
    }

    private var status: some View {
        let (color, title, detail): (Color, String, String) =
            !io.running
                ? io.interrupted
                    ? (.orange, "Interrupted", "A call or another app took the audio. Audiomaxxer starts again by itself.")
                    : (.red, "Starting the audio", io.audioProblem != nil ? "\(io.status). Retrying…" : "One moment…")
            : receiving ? (.green, "Working", "Sound goes through Audiomaxxer to \(io.routeName).")
            : io.connection == .connecting ? (.yellow, "Connecting…", "Audiomaxxer was chosen. Setting it up.")
            : io.connection == .reconnecting ? (.yellow, "Reconnecting…", "The link to Audiomaxxer dropped. It normally comes back at once.")
            : io.extensionConnected ? (.yellow, "Audiomaxxer is chosen", "Waiting for audio: start playback.")
            : io.failure != nil ? (.orange, "Didn't connect", failureDetail)
            : io.coolingDown ? (.gray, "One moment…", "Getting ready for the next try.")
            : (.gray, "Waiting for you to choose Audiomaxxer", "This turns green when it's working.")
        let done = receiving || (io.failure != nil && !io.coolingDown)
        return HStack(spacing: 12) {
            Circle().fill(color).frame(width: 10, height: 10)
                .shadow(color: color.opacity(0.8), radius: receiving ? 4 : 0)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if !done { ProgressView().controlSize(.small) }
        }
        .card(padding: 14)
        .animation(.snappy, value: receiving)
        .accessibilityElement(children: .combine)
    }

    private var failureDetail: String {
        let wait = io.coolingDown ? "Wait a moment, then choose it again." : "Choose it again."
        return io.failure?.repeated == true
            ? "iOS keeps dropping Audiomaxxer. If a video is playing (YouTube, Spotify's Canvas…), pause it or close that app, then choose Audiomaxxer again."
            : "iOS dropped Audiomaxxer right after it was chosen. \(wait)"
    }

    /// What to do about "Unable to Connect" (AudioIO's header: why it happens).
    private var tips: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("If iOS says “Unable to Connect”").font(.subheadline.weight(.semibold))
            tip("clock.arrow.circlepath", "Wait two seconds and choose Audiomaxxer again. It usually works on the next try.")
            tip("play.rectangle", "Video blocks it: pause or close YouTube, or turn off Spotify's Canvas.")
            tip("arrow.clockwise", "Still no luck? Close and reopen the app that plays, then Audiomaxxer.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14)
    }

    private func tip(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.subheadline).foregroundStyle(Theme.accent).frame(width: 22)
            Text(text).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
