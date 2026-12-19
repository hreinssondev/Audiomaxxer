import DSPKit
import SwiftUI

/// "Save setup for <output>" | "Setups", two capsules side by side at the top of the EQ screen,
/// for the current output's configs, the app's only saving (Save setup about 1.5× its
/// old half width, Setups just wide enough). Save setup keeps the settings in use as a new config
/// (named in a popover) and checks it; Setups lists the output's configs, loads one as saved, and
/// marks the Auto-load one. Without an outline and not touchable while Audiomaxxer isn't the output.
struct ConfigButtons: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var io: AudioIO
    @State private var saving = false
    @State private var loading = false

    private var enabled: Bool { (io.extensionConnected || Demo.on) && !io.loopback && !model.outputUID.isEmpty }

    var body: some View {
        HStack(spacing: 10) {
            Button { saving = true } label: {
                capsule(fill: true) {
                    Text(model.outputUID.isEmpty ? "Save setup" : "Save setup for \(model.outputName)")
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Image(systemName: "square.and.arrow.down").font(.caption.weight(.semibold))
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint(enabled ? "Saves the settings in use as a new setup for \(model.outputName)" : Self.offHint)
            .popover(isPresented: $saving, arrowEdge: .top) {
                SaveConfigView { saving = false }
                    .environmentObject(model)
                    .presentationCompactAdaptation(.popover)
            }

            Button { loading = true } label: {
                capsule(fill: false) {
                    Text("Setups")
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(loading ? 180 : 0))
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint(enabled ? "Shows the saved setups for \(model.outputName)" : Self.offHint)
            .popover(isPresented: $loading, arrowEdge: .top) {
                ConfigList { loading = false }
                    .environmentObject(model)
                    .presentationCompactAdaptation(.popover)
            }
        }
        .padding(.horizontal, 14)
        .disabled(!enabled)
        .animation(.easeInOut(duration: 0.25), value: enabled)
        .animation(.easeInOut(duration: 0.25), value: model.outputUID)
        .onChange(of: enabled) { if !enabled { saving = false; loading = false } }
        #if DEBUG
        // For screenshots on a device: `devicectl device process launch … -- -openSaveAs` / `-openLoadSaved`
        .task {
            let args = ProcessInfo.processInfo.arguments
            guard args.contains("-openSaveAs") || args.contains("-openLoadSaved") else { return }
            try? await Task.sleep(for: .seconds(1.2))
            if args.contains("-openSaveAs") { saving = true } else { loading = true }
        }
        #endif
    }

    private static let offHint = "Choose Audiomaxxer as the output first"

    /// `fill`: takes the width left over; else just its content's.
    private func capsule<C: View>(fill: Bool, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 6) { content() }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(enabled ? Color.primary : Color.secondary)
            .padding(.horizontal, fill ? 12 : 18)
            .frame(maxWidth: fill ? .infinity : nil)
            .frame(height: 36)
            .background(Capsule().fill(Theme.panelHighlight))
            .overlay(Capsule().stroke(enabled ? Theme.accent.opacity(0.7) : .clear, lineWidth: 1.2))
            .contentShape(Capsule())
    }
}

/// Name field for Save as; Enter (or Save) keeps the settings in use as a new config.
struct SaveConfigView: View {
    @EnvironmentObject private var model: AppModel
    var done: () -> Void
    @State private var name = ""
    @FocusState private var focused: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Save as new setup").font(.headline)
                Text("For \(model.outputName)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            TextField("Name", text: $name)
                .font(.body)
                .padding(.horizontal, 12)
                .frame(height: 42)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.08)))
                .focused($focused)
                .submitLabel(.done)
                .onSubmit(save)
            HStack {
                Button("Cancel", action: done)
                Spacer()
                Button("Save", action: save).fontWeight(.semibold).disabled(trimmed.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 290)
        .onAppear { name = model.nextConfigNameForCurrentOutput }
        .task {
            try? await Task.sleep(for: .seconds(0.15))
            focused = true
        }
    }

    private func save() {
        guard !trimmed.isEmpty else { return }
        model.saveAsNewConfig(named: trimmed)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        done()
    }
}

/// The current output's configs. Tap one to load it as saved (the checked one too, which drops
/// unsaved changes); long-press to rename or delete. Below, the other outputs' setups: tap one to
/// use it on the current output (`useOnCurrentOutput`).
struct ConfigList: View {
    @EnvironmentObject private var model: AppModel
    var done: () -> Void
    @State private var renaming: Profile?
    @State private var renameText = ""

    private static let rowHeight: CGFloat = 52
    private static let headerHeight: CGFloat = 26

    /// The other outputs with setups.
    private var others: [OutputConfigs] { model.outputs.filter { $0.uid != model.outputUID } }

    var body: some View {
        let output = model.currentOutput
        VStack(alignment: .leading, spacing: 6) {
            Text(model.outputUID.isEmpty ? "SETUPS" : "SETUPS FOR \(model.outputName.uppercased())")
                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                .padding(.horizontal, 12).padding(.top, 6)
            if let output {
                let others = others
                let rows = output.configs.count + others.reduce(0) { $0 + $1.configs.count }
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(output.configs) {
                            row($0, isChecked: $0.id == output.activeID, isAutoLoad: $0.id == output.autoLoad.id)
                        }
                        ForEach(others) { other in
                            Text("FROM \(other.name.uppercased())")
                                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                                .frame(maxWidth: .infinity, minHeight: Self.headerHeight - 4, alignment: .bottomLeading)
                                .padding(.horizontal, 12)
                            ForEach(other.configs) { otherRow($0, of: other) }
                        }
                    }
                }
                .frame(height: min(CGFloat(rows) * (Self.rowHeight + 4) + CGFloat(others.count) * Self.headerHeight, 340))
                .scrollBounceBehavior(.basedOnSize)
                Text("Auto-load: loaded whenever \(model.outputName) is processed. Long-press to change it, rename or delete." + (others.isEmpty ? "" : " Tap another output's setup to use it here."))
                    .fixedSize(horizontal: false, vertical: true)
                    .font(.caption2).foregroundStyle(.tertiary)
                    .padding(.horizontal, 12).padding(.bottom, 4)
            } else {
                Text(model.outputUID.isEmpty ? "No output yet."
                     : "Nothing saved for \(model.outputName) yet. Tap Save setup to keep the settings in use.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.bottom, 8)
            }
        }
        .padding(8)
        .frame(width: 290)
        .alert("Rename setup", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Rename") {
                if let r = renaming { model.renameConfig(r.id, of: model.outputUID, to: renameText) }
                renaming = nil
            }
        }
    }

    private func row(_ p: Profile, isChecked: Bool, isAutoLoad: Bool) -> some View {
        let edited = isChecked && model.hasUnsavedChanges
        return Button {
            model.selectConfig(p.id, of: model.outputUID)
            done()
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.name).font(.body.weight(isChecked ? .semibold : .regular)).lineLimit(1)
                    // Under the name, which keeps the room it needs.
                    HStack(spacing: 6) {
                        if isAutoLoad { AutoLoadTag() }
                        Text(p.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if edited { Text("Edited").font(.caption).foregroundStyle(Theme.accent) }
                if isChecked {
                    Image(systemName: "checkmark").font(.subheadline.weight(.bold)).foregroundStyle(Theme.accent)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: Self.rowHeight)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isChecked ? Theme.accent.opacity(0.12) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue([isChecked ? (edited ? "Current, edited" : "Current") : nil,
                             isAutoLoad ? "Auto-load" : nil].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint(edited ? "Loads it as saved, dropping the changes" : "Loads it")
        .contextMenu {
            Button {
                model.setAutoLoad(p.id, of: model.outputUID)
            } label: {
                Label { Text("Auto-load"); Text("Loads whenever \(model.outputName) is processed") } icon: {
                    Image(systemName: isAutoLoad ? "checkmark" : "bolt")
                }
            }
            .disabled(isAutoLoad)
            Button("Rename", systemImage: "pencil") { renameText = p.name; renaming = p }
            Button("Delete", systemImage: "trash", role: .destructive) { model.deleteConfig(p.id, of: model.outputUID) }
        }
    }
}

extension ConfigList {
    /// Another output's setup: tap to use it on the current output.
    private func otherRow(_ p: Profile, of output: OutputConfigs) -> some View {
        Button {
            model.useOnCurrentOutput(p.id, from: output.uid)
            done()
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(p.name).font(.body).lineLimit(1)
                Text(p.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .frame(height: Self.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Uses it on \(model.outputName)")
    }
}

/// Marks the config an output loads whenever it is processed (OutputConfigs.autoLoad).
struct AutoLoadTag: View {
    var body: some View {
        Text("Auto-load")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Theme.accent.opacity(0.15)))
            .fixedSize()
    }
}

extension Profile {
    /// The EQs that do something, e.g. "Parametric · AutoEq: HD 600 (off)", or "Flat".
    var summary: String {
        let parts = layers.filter { !$0.isFlat }.map {
            ($0.autoEq.map { "AutoEq: \($0.headphone)" } ?? $0.name) + ($0.enabled ? "" : " (off)")
        }
        return parts.isEmpty ? "Flat" : parts.joined(separator: " · ")
    }
}
