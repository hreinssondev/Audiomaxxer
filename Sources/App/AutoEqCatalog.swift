import DSPKit
import Foundation

/// Downloads and caches AutoEq's results index; fetches individual presets.
@MainActor
final class AutoEqCatalog: ObservableObject {

    static let shared = AutoEqCatalog()

    @Published private(set) var entries: [AutoEq.Entry] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?

    private static var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("autoeq-index.md")
    }

    /// Uses the cached index if it is less than a week old, otherwise downloads it
    /// (falling back to the stale cache when offline).
    func load(force: Bool = false) async {
        guard !loading else { return }
        let url = Self.cacheURL
        let fm = FileManager.default
        let age = (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
            .map { Date().timeIntervalSince($0) } ?? .infinity
        if !force, entries.isEmpty, age < 7 * 86400, let text = try? String(contentsOf: url, encoding: .utf8) {
            entries = AutoEq.parseIndex(text)
            if !entries.isEmpty { return }
        }
        if !force, !entries.isEmpty, age < 7 * 86400 { return }

        loading = true
        error = nil
        defer { loading = false }
        do {
            let (data, resp) = try await URLSession.shared.data(from: AutoEq.indexURL)
            guard (resp as? HTTPURLResponse)?.statusCode == 200, let text = String(data: data, encoding: .utf8)
            else { throw URLError(.badServerResponse) }
            let parsed = AutoEq.parseIndex(text)
            guard !parsed.isEmpty else { throw URLError(.cannotParseResponse) }
            entries = parsed
            try? data.write(to: url, options: .atomic)
        } catch {
            if entries.isEmpty, let text = try? String(contentsOf: url, encoding: .utf8) {
                entries = AutoEq.parseIndex(text)
            }
            if entries.isEmpty { self.error = "Could not load the AutoEq catalogue: \(error.localizedDescription)" }
        }
    }

    func preset(for entry: AutoEq.Entry) async throws -> EQLayer {
        guard let url = entry.parametricURL else { throw URLError(.badURL) }
        let (data, resp) = try await URLSession.shared.data(from: url)
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let text = String(data: data, encoding: .utf8)
        else { throw URLError(.fileDoesNotExist) }
        let parsed = AutoEq.parseParametric(text)
        guard !parsed.bands.isEmpty else { throw URLError(.cannotParseResponse) }
        return .autoEq(AutoEqSource(headphone: entry.name, source: entry.source, filePreampDB: parsed.preampDB),
                       bands: parsed.bands)
    }
}
