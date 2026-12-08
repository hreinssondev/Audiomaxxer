import DSPKit
import SwiftUI

/// Search AutoEq's catalogue; `onChoose` gets the chosen headphone's correction as a layer.
struct AutoEqSearchView: View {
    var onChoose: (EQLayer) -> Void
    @StateObject private var catalog = AutoEqCatalog.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var fetching: String?
    @State private var error: String?

    var body: some View {
        List {
            if catalog.loading && catalog.entries.isEmpty {
                HStack { ProgressView(); Text("Loading catalogue…").foregroundStyle(.secondary) }
            }
            if let e = catalog.error ?? error {
                Text(e).foregroundStyle(.red).font(.footnote)
            }
            ForEach(AutoEq.search(catalog.entries, query: query)) { entry in
                Button {
                    Task { await choose(entry) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name).foregroundStyle(.primary)
                            Text(entry.source).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if fetching == entry.id { ProgressView() }
                    }
                }
                .disabled(fetching != nil)
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Headphone model")
        .navigationTitle("Headphones")
        .navigationBarTitleDisplayMode(.inline)
        .task { await catalog.load() }
        .refreshable { await catalog.load(force: true) }
    }

    private func choose(_ entry: AutoEq.Entry) async {
        fetching = entry.id
        defer { fetching = nil }
        do {
            onChoose(try await catalog.preset(for: entry))
            dismiss()
        } catch {
            self.error = "Could not load \(entry.name): \(error.localizedDescription)"
        }
    }
}
