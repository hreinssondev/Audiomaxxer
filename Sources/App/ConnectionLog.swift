import Foundation

/// A short on-device record of the connection's ups and downs: choosing Audiomaxxer, what the
/// extension reports, the audio session and engine, and what the app did to recover. So a "it
/// didn't connect" can be read afterwards. The extension's own log needs root on a Mac; its
/// states reach this file over the link instead.
///
/// Library/Caches/connection.log in the app's container, at most ~512 KB (the older half goes).
/// It never leaves the phone. To read it on the Mac:
///
///     xcrun devicectl device copy from --device <UDID> --domain-type appDataContainer \
///       --domain-identifier com.hreinsson.SoundMaXXer \
///       --source Library/Caches/connection.log --destination connection.log
enum ConnectionLog {
    private static let queue = DispatchQueue(label: "com.hreinsson.SoundMaXXer.connection-log",
                                             qos: .utility)
    private static let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("connection.log")
    private static let maxBytes: UInt64 = 512 * 1024

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd HH:mm:ss.SSS"
        return f
    }()

    // Only touched on `queue`.
    private static var handle: FileHandle?

    /// Adds a line: wall-clock time, system uptime (the clock the link's events use), the text.
    static func add(_ text: String) {
        let now = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        queue.async {
            let line = "\(stamp.string(from: now)) \(String(format: "%.3f", uptime)) \(text)\n"
            append(line)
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
}
