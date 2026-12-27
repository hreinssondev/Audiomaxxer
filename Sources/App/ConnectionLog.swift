import CoreTransferable
import Foundation

/// A short on-device record of what keeps the app running or stops it: the audio starting,
/// being interrupted and coming back, Audiomaxxer chosen and dropped as the output, and when the
/// last run ended. So "I had to open the app again" can be read afterwards instead of guessed.
///
/// Library/Caches/connection.log in the app's container, at most ~512 KB (the older half goes).
/// It only leaves the phone if the user shares it (⋯ → Share log, `LogFile`). To read it on the Mac:
///
///     xcrun devicectl device copy from --device <UDID> --domain-type appDataContainer \
///       --domain-identifier com.hreinsson.SoundMaXXer \
///       --source Library/Caches/connection.log --destination connection.log
enum ConnectionLog {
    private static let queue = DispatchQueue(label: "com.hreinsson.SoundMaXXer.connection-log",
                                             qos: .utility)
    private static let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    private static let url = dir.appendingPathComponent("connection.log")
    private static let maxBytes: UInt64 = 512 * 1024

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd HH:mm:ss.SSS"
        return f
    }()

    // Only touched on `queue`.
    private static var handle: FileHandle?

    /// Adds a line: the time and the text.
    static func add(_ text: String) {
        let now = Date()
        queue.async { append("\(stamp.string(from: now)) \(text)\n") }
    }

    /// Waits until everything added so far is written: iOS may suspend or end the app next.
    static func flush() { queue.sync {} }

    /// A copy to share, with the versions and the iPhone's model on top.
    static func export() throws -> URL {
        var info = utsname()
        uname(&info)
        let model = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let head = "Audiomaxxer \(version), iOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion), \(model)\n"
        return try queue.sync {
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(LogFile.name)
            let text = (try? Data(contentsOf: url)) ?? Data()
            try (Data(head.utf8) + text).write(to: copy, options: .atomic)
            return copy
        }
    }

    private static func append(_ line: String) {
        if handle == nil {
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            handle = try? FileHandle(forWritingTo: url)
            _ = try? handle?.seekToEnd()
        }
        guard let h = handle, let data = line.data(using: .utf8) else { return }
        do {
            try h.write(contentsOf: data)
            if try h.offset() > maxBytes { trim() }
        } catch {
            // Locked before the first unlock, disk full…: start over next time.
            try? h.close()
            handle = nil
        }
    }

    /// Keeps the newest half, from a line start.
    private static func trim() {
        try? handle?.close()
        handle = nil
        guard let data = try? Data(contentsOf: url) else { return }
        var tail = data.suffix(Int(maxBytes / 2))
        if let nl = tail.firstIndex(of: 0x0A) { tail = tail[tail.index(after: nl)...] }
        try? Data(tail).write(to: url, options: .atomic)
    }

    // MARK: - Still running

    /// What the app was doing, noted every 15 s. iOS gives no notice when it kills the app, so the
    /// next run reads from this when the last one ended.
    private struct Alive: Codable {
        var at: Date
        var started: Date
        var version: String
        var state: String
        /// iOS said the app was about to end (swiped away, mostly).
        var ended = false
    }

    private static let aliveURL = dir.appendingPathComponent("alive.json")
    private static let started = Date()
    private static let version: String = {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] ?? "?") (\(i?["CFBundleVersion"] ?? "?"))"
    }()
    // Main thread only.
    private static var lastBeat: TimeInterval = 0
    private static var lastSummary: (up: TimeInterval, cpu: TimeInterval)?

    /// First thing in a run: says how the last one ended, before this one's first `beat`.
    static func appStarted() {
        _ = started
        queue.async {
            let last = (try? Data(contentsOf: aliveURL)).flatMap { try? JSONDecoder().decode(Alive.self, from: $0) }
            guard let last else { return }
            // Since the phone started, sleep included.
            let sinceBoot = TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9
            let how = last.ended ? "it was closed (swiped away, or by iOS)"
                : last.at < started.addingTimeInterval(-sinceBoot) ? "the iPhone has restarted since"
                : last.version != version ? "it was updated from \(last.version)"
                : "it ended without notice (iOS, a crash, or a new install)"
            append("\(stamp.string(from: Date())) last run: alive until \(stamp.string(from: last.at)) after "
                   + "\(hours(last.at.timeIntervalSince(last.started))), \(last.state); \(how)\n")
        }
        add("app started, \(version)")
    }

    /// Called ~10×/s; notes `state` every 15 s, and every half hour adds a line with the CPU used.
    static func beat(_ state: @autoclosure () -> String) {
        let up = ProcessInfo.processInfo.systemUptime
        guard up - lastBeat >= 15 else { return }
        lastBeat = up
        let s = state()
        note(s, ended: false)
        let cpu = TimeInterval(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e9
        guard let last = lastSummary else { lastSummary = (up, cpu); return }
        guard up - last.up >= 1800 else { return }
        lastSummary = (up, cpu)
        let load = (cpu - last.cpu) / (up - last.up) * 100
        add("still running after \(hours(Date().timeIntervalSince(started))), "
            + "CPU \(String(format: "%.1f", load)) % since the last such line, \(s)")
    }

    /// iOS says the app is about to end.
    static func appEnding(_ state: String) {
        add("app closing, \(state)")
        note(state, ended: true)
        flush()
    }

    private static func note(_ state: String, ended: Bool) {
        let a = Alive(at: Date(), started: started, version: version, state: state, ended: ended)
        queue.async { try? JSONEncoder().encode(a).write(to: aliveURL) }
    }

    private static func hours(_ t: TimeInterval) -> String {
        t < 3600 ? "\(Int(t / 60)) min" : String(format: "%.1f h", t / 3600)
    }
}

/// The log for the share sheet: written when something asks for it, so it is up to date.
struct LogFile: Transferable {
    static let name = "Audiomaxxer log.txt"

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { _ in
            SentTransferredFile(try ConnectionLog.export())
        }
        .suggestedFileName(name)
    }
}
