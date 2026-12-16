import DSPKit
import SwiftUI

/// Save | Load, one capsule split in two, beside the EQ dropdown. Save names and keeps the
/// selected EQ as it is now; Load lists the saved EQs of its kind and switches to one.
struct PresetButtons: View {
    @EnvironmentObject private var model: AppModel
    let layer: EQLayer
    @State private var saving = false
    @State private var loading = false

    private var canSave: Bool { layer.kind != .autoEq || layer.autoEq != nil }

    var body: some View {
        HStack(spacing: 0) {
            Button { saving = true } label: {
                half {
                    Image(systemName: "square.and.arrow.down").font(.caption.weight(.semibold))
                    Text("Save")
                }
            }
            .buttonStyle(.plain)
            .disabled(!canSave)
            .opacity(canSave ? 1 : 0.4)
            .accessibilityHint("Saves the \(EQPreset.Group(layer.kind).label) EQ under a name")
            // Above the button: below it, the keyboard pushed the popover aside and under the keys.
            .popover(isPresented: $saving, arrowEdge: .bottom) {
                SavePresetView(layer: layer) { saving = false }
                    .environmentObject(model)
                    .presentationCompactAdaptation(.popover)
            }

            Rectangle().fill(Color.white.opacity(0.14)).frame(width: 1, height: 18)

            Button { loading = true } label: {
                half {
                    Text("Load")
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(loading ? 180 : 0))
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the saved \(EQPreset.Group(layer.kind).label) EQs")
            .popover(isPresented: $loading, arrowEdge: .top) {
                PresetList(layer: layer) { loading = false }
                    .environmentObject(model)
                    .presentationCompactAdaptation(.popover)
            }
        }
        .frame(height: 36)
        .background(Capsule().fill(Theme.panelHighlight))
        #if DEBUG
        // For screenshots on a device: `devicectl device process launch … -- -openSave` / `-openLoad`
        .task {
            let args = ProcessInfo.processInfo.arguments
            guard args.contains("-openSave") || args.contains("-openLoad") else { return }
            try? await Task.sleep(for: .seconds(0.6))
            if args.contains("-openSave") { saving = true } else { loading = true }
        }
        #endif
    }

    private func half<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 6) { content() }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
    }
}

/// Name field; Enter (or Save) keeps the EQ. Opens with the name of the saved EQ it matches.
struct SavePresetView: View {
    @EnvironmentObject private var model: AppModel
    let layer: EQLayer
    var done: () -> Void
    @State private var name = ""
    @FocusState private var focused: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var replaces: Bool {
        model.presets(for: layer.kind).contains { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save \(EQPreset.Group(layer.kind).label)").font(.headline)
            TextField("Name", text: $name)
                .font(.body)
                .padding(.horizontal, 12)
                .frame(height: 42)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.08)))
                .focused($focused)
                .submitLabel(.done)
                .onSubmit(save)
            if replaces {
                Text("Replaces the saved “\(trimmed)”.").font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button("Cancel", action: done)
                Spacer()
                Button("Save", action: save).fontWeight(.semibold).disabled(trimmed.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 290)
        .onAppear { name = model.matchingPreset(layer)?.name ?? "" }
        .task {
            try? await Task.sleep(for: .seconds(0.15))
            focused = true
        }
    }

    private func save() {
        guard !trimmed.isEmpty else { return }
        model.savePreset(named: trimmed, from: layer.id)
        done()
    }
}

/// The saved EQs of the selected EQ's kind. Tap one to switch to it; long-press to rename or delete.
struct PresetList: View {
    @EnvironmentObject private var model: AppModel
    let layer: EQLayer
    var done: () -> Void
    @State private var renaming: EQPreset?
    @State private var renameText = ""

    private static let rowHeight: CGFloat = 52

    var body: some View {
        let list = model.presets(for: layer.kind)
        let current = model.matchingPreset(layer)?.id
        VStack(alignment: .leading, spacing: 6) {
            Text("SAVED \(EQPreset.Group(layer.kind).label.uppercased())")
                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.top, 6)
            if list.isEmpty {
                Text("Nothing saved yet. Tap Save to keep this EQ as it is now.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.bottom, 8)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(list) { row($0, isCurrent: $0.id == current) }
                    }
                }
                .frame(height: min(CGFloat(list.count) * (Self.rowHeight + 4), 340))
                .scrollBounceBehavior(.basedOnSize)
                Text("Long-press to rename or delete.")
                    .font(.caption2).foregroundStyle(.tertiary)
                    .padding(.horizontal, 12).padding(.bottom, 4)
            }
        }
        .padding(8)
        .frame(width: 290)
        .alert("Rename saved EQ", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Rename") {
                if let r = renaming { model.renamePreset(r.id, to: renameText) }
                renaming = nil
            }
        }
    }

    private func row(_ p: EQPreset, isCurrent: Bool) -> some View {
        Button {
            model.loadPreset(p, into: layer.id)
            done()
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.name).font(.body.weight(isCurrent ? .semibold : .regular)).lineLimit(1)
                    Text(p.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if isCurrent {
                    Image(systemName: "checkmark").font(.subheadline.weight(.bold)).foregroundStyle(Theme.accent)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: Self.rowHeight)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isCurrent ? Theme.accent.opacity(0.12) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isCurrent ? "Current" : "")
        .contextMenu {
            Button("Rename", systemImage: "pencil") { renameText = p.name; renaming = p }
            Button("Delete", systemImage: "trash", role: .destructive) { model.deletePreset(p.id) }
        }
    }
}
