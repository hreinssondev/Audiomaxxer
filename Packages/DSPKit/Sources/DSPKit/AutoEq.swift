import Foundation

/// AutoEq (github.com/jaakkopasanen/AutoEq) catalogue and preset parsing.
public enum AutoEq {

    public static let resultsBase = URL(string: "https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/")!
    public static let indexURL = resultsBase.appendingPathComponent("INDEX.md")

    public struct Entry: Hashable, Identifiable, Sendable {
        public var name: String
        /// e.g. "oratory1990" or "crinacle on 711"
        public var source: String
        /// Percent-encoded path relative to results/, e.g. "oratory1990/over-ear/Sennheiser%20HD%20600"
        public var path: String
        public var id: String { path }

        /// URL of "<name> ParametricEQ.txt".
        public var parametricURL: URL? {
            guard let last = path.split(separator: "/").last else { return nil }
            return URL(string: AutoEq.resultsBase.absoluteString + path + "/" + last + "%20ParametricEQ.txt")
        }
    }

    /// Parses results/INDEX.md lines like
    /// `- [Sennheiser HD 600](./oratory1990/over-ear/Sennheiser%20HD%20600) by oratory1990`
    public static func parseIndex(_ text: String) -> [Entry] {
        var out: [Entry] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard line.hasPrefix("- [") else { continue }
            // The name may contain ']' or ')' — split on the "](./" that starts the link.
            guard let mid = line.range(of: "](./") else { continue }
            let name = String(line[line.index(line.startIndex, offsetBy: 3)..<mid.lowerBound])
            let rest = line[mid.upperBound...]
            guard let close = rest.range(of: ") by ", options: .backwards) else { continue }
            let path = String(rest[..<close.lowerBound])
            let source = String(rest[close.upperBound...]).trimmingCharacters(in: .whitespaces)
            out.append(Entry(name: name, source: source, path: path))
        }
        return out
    }

    /// Parses Equalizer APO "ParametricEQ.txt".
    public static func parseParametric(_ text: String) -> (preampDB: Double, bands: [EQBand]) {
        var preamp = 0.0
        var bands: [EQBand] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.lowercased().hasPrefix("preamp:") {
                let t = line.dropFirst(7).split(separator: " ")
                if let v = t.first.flatMap({ Double($0) }) { preamp = v }
                continue
            }
            guard line.lowercased().hasPrefix("filter") else { continue }
            let tokens = line.split(separator: " ").map(String.init)
            guard let onIdx = tokens.firstIndex(where: { $0 == "ON" || $0 == "OFF" }),
                  onIdx + 1 < tokens.count else { continue }
            let enabled = tokens[onIdx] == "ON"
            let typeTok = tokens[onIdx + 1].uppercased()
            let type: FilterType
            switch typeTok {
            case "PK", "PEQ": type = .peak
            case "LSC", "LS", "LSQ": type = .lowShelf
            case "HSC", "HS", "HSQ": type = .highShelf
            case "LPQ", "LP": type = .lowPass
            case "HPQ", "HP": type = .highPass
            default: continue
            }
            func value(after key: String) -> Double? {
                guard let i = tokens.firstIndex(of: key), i + 1 < tokens.count else { return nil }
                return Double(tokens[i + 1])
            }
            guard let fc = value(after: "Fc") else { continue }
            let gain = value(after: "Gain") ?? 0
            let q = value(after: "Q") ?? (type == .peak ? 1.0 : 0.707)
            bands.append(EQBand(type: type, frequency: fc, gain: gain, q: q, enabled: enabled))
        }
        return (preamp, bands)
    }

    /// Search helper: every whitespace-separated term must appear in the name.
    public static func search(_ entries: [Entry], query: String, limit: Int = 200) -> [Entry] {
        let terms = query.lowercased().split(separator: " ").map(String.init)
        guard !terms.isEmpty else { return Array(entries.prefix(limit)) }
        var out: [Entry] = []
        for e in entries {
            let n = e.name.lowercased()
            if terms.allSatisfy({ n.contains($0) }) {
                out.append(e)
                if out.count >= limit { break }
            }
        }
        return out
    }
}
