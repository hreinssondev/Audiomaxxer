//  AirPlayBrowser.swift
//  Finds AirPlay receivers (Bonjour _raop._tcp) for the status-line menu's AirPlay list.
//  Starts on first use only, so the Local Network prompt shows when AirPlay is first opened.

import Foundation
import Network
import os

@MainActor
final class AirPlayBrowser: ObservableObject {

    struct Receiver: Identifiable, Hashable {
        /// The Bonjour service name, e.g. "001122AABBCC@Living Room".
        let id: String
        /// What follows the "@".
        let name: String
        let endpoint: NWEndpoint
        /// Takes an unencrypted stream (et has 0) without a password: what RAOPSession speaks.
        let supported: Bool
    }

    @Published private(set) var receivers: [Receiver] = []

    private var browser: NWBrowser?
    private var firstResults: [CheckedContinuation<Void, Never>] = []
    private var gotResults = false
    private let log = Logger(subsystem: "com.hreinsson.Audiomaxxer2", category: "airplay")

    func start() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: "_raop._tcp", domain: nil), using: NWParameters())
        b.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in self?.update(results) }
        }
        b.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                switch state {
                case .failed(let e), .waiting(let e):
                    self?.log.error("browser: \(e.localizedDescription, privacy: .public)")
                    self?.resumeWaiters()
                default: break
                }
            }
        }
        b.start(queue: .main)
        browser = b
    }

    /// Starts browsing if needed and waits up to `timeout` for the first answers.
    func ready(timeout: Duration = .seconds(1.5)) async {
        start()
        guard !gotResults else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            self?.resumeWaiters()
        }
        await withCheckedContinuation { firstResults.append($0) }
    }

    private func resumeWaiters() {
        let w = firstResults
        firstResults = []
        w.forEach { $0.resume() }
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        var seen = Set<String>()
        receivers = results.compactMap { r -> Receiver? in
            guard case .service(let service, _, _, _) = r.endpoint, seen.insert(service).inserted else { return nil }
            var txt: [String: String] = [:]
            if case .bonjour(let record) = r.metadata { txt = record.dictionary }
            let et = (txt["et"] ?? "0").split(separator: ",").map(String.init)
            let name = service.split(separator: "@", maxSplits: 1).last.map(String.init) ?? service
            return Receiver(id: service, name: name, endpoint: r.endpoint,
                            supported: et.contains("0") && txt["pw"] != "true")
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if !results.isEmpty, !gotResults {
            gotResults = true
            resumeWaiters()
        }
    }
}
