//  RAOPSession.swift
//  AirPlay 1 (RAOP) sender: streams Audiomaxxer's processed output to an AirPlay receiver.
//  iOS's own AirPlay can't carry it: Audiomaxxer holds the system's one output slot, and picking
//  a receiver in iOS's list moves the music there directly, around the EQ (tried 2026-12-13).
//
//  Built for the user's Denon AVR-2113 (TXT: et=0,4 cn=0,1 sr=44100 ss=16 ch=2 tp=UDP pw=false).
//  RTSP over TCP: OPTIONS → ANNOUNCE (SDP, Apple Lossless) → SETUP (our control and timing ports
//  out, the receiver's audio and control ports back) → RECORD. Then RTP over UDP, 352 frames a
//  packet: uncompressed ALAC ("escape" frames), unencrypted (et=0), paced by our own clock. Once a
//  second a sync packet maps RTP time to our NTP time; the receiver asks our timing port for the
//  time (NTP-like) and our control port for lost packets, and plays `latencyFrames` after we send.
//
//  No volume is ever sent: the receiver keeps its own volume (safer than guessing a level).

import Darwin
import Foundation
import Network
import Synchronization
import os

final class RAOPSession: @unchecked Sendable {

    enum Failure: LocalizedError {
        case refused(Int, String)
        case closed
        case timeout
        case socket(String)
        case bad(String)

        var errorDescription: String? {
            switch self {
            case .refused(453, _): return "the receiver is busy with another sender"
            case .refused(401, _): return "the receiver wants a password"
            case .refused(403, _): return "the receiver refused (it may need AirPlay 2 pairing)"
            case .refused(let code, let reason): return "the receiver refused (\(code) \(reason))"
            case .closed: return "the receiver closed the connection"
            case .timeout: return "no answer from the receiver"
            case .socket(let what): return "network error (\(what))"
            case .bad(let what): return what
            }
        }
    }

    static let sampleRate = 44100
    static let framesPerPacket = 352
    /// How far behind our sending the receiver plays, as iTunes did (2 s): rides out Wi-Fi hiccups.
    static let latencyFrames: UInt32 = 88200

    /// Fills `frames` samples of left and right, -1…1. Called on the sender thread.
    typealias Render = (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>, Int) -> Void

    let name: String
    /// The receiver's IPv4 address, once connected.
    private(set) var remoteHost: String?
    /// Called once when the receiver ends the session (nil error = closed normally) or the
    /// connection fails. Not called after `stop()`.
    var onEnded: ((Error?) -> Void)?

    private let log = Logger(subsystem: "com.hreinsson.Audiomaxxer2", category: "airplay")
    private let rtsp: RTSPClient
    private var url = ""
    private var baseHeaders: [(String, String)] = []
    private var sessionID = ""

    // UDP
    private var controlFD: Int32 = -1
    private var timingFD: Int32 = -1
    private var audioFD: Int32 = -1
    private var remoteIP = in_addr()
    private var remoteControl = sockaddr_in()

    // Stream state
    private let seq0 = UInt16.random(in: 0...UInt16.max)
    private let ts0 = UInt32.random(in: 0...UInt32.max)
    private let ssrc = UInt32.random(in: 1...UInt32.max)
    private let streaming = Atomic<Bool>(false)
    private let alive = Atomic<Bool>(false)
    private let senderDone = DispatchSemaphore(value: 0)
    private var senderStarted = false
    private let ended = Atomic<Bool>(false)

    /// Sent packets kept for resend requests: (sequence number, bytes).
    private let history = OSAllocatedUnfairLock(initialState: History())
    private struct History {
        static let size = 512
        var seq = [UInt16](repeating: 0, count: size)
        var packets = [[UInt8]](repeating: [], count: size)
    }

    // Clock: mach ticks → NTP (seconds since 1900, 32.32 fixed point).
    private let clock = NTPClock()

    init(endpoint: NWEndpoint, name: String) {
        self.name = name
        rtsp = RTSPClient(endpoint: endpoint)
    }

    deinit {
        for fd in [controlFD, timingFD, audioFD] where fd >= 0 { close(fd) }
    }

    // MARK: - Setup

    /// Connects and sets the stream up (through RECORD). Throws if the receiver refuses.
    func connect() async throws {
        rtsp.onClosed = { [weak self] error in self?.end(error) }
        try await rtsp.open()
        guard let local = rtsp.localIPv4, let remote = rtsp.remoteIPv4 else {
            throw Failure.bad("the receiver has no IPv4 address")
        }
        remoteIP = remote.addr
        remoteHost = remote.text
        let sid = UInt32.random(in: 1...UInt32.max)
        url = "rtsp://\(local.text)/\(sid)"
        let instance = (0..<8).map { _ in String(format: "%02X", UInt8.random(in: 0...255)) }.joined()
        baseHeaders = [("User-Agent", "Audiomaxxer/1.0"), ("Client-Instance", instance)]

        try check(await rtsp.request("OPTIONS", "*", headers: baseHeaders))

        let sdp = [
            "v=0",
            "o=iTunes \(sid) 0 IN IP4 \(local.text)",
            "s=iTunes",
            "c=IN IP4 \(remote.text)",
            "t=0 0",
            "m=audio 0 RTP/AVP 96",
            "a=rtpmap:96 AppleLossless",
            "a=fmtp:96 \(Self.framesPerPacket) 0 16 40 10 14 2 255 0 0 \(Self.sampleRate)",
        ].joined(separator: "\r\n") + "\r\n"
        try check(await rtsp.request("ANNOUNCE", url, headers: baseHeaders + [("Content-Type", "application/sdp")],
                                     body: Data(sdp.utf8)))

        let (cfd, cport) = try Self.udpSocket()
        controlFD = cfd
        let (tfd, tport) = try Self.udpSocket()
        timingFD = tfd
        startReceiver()

        let setup = try check(await rtsp.request("SETUP", url, headers: baseHeaders + [
            ("Transport", "RTP/AVP/UDP;unicast;interleaved=0-1;mode=record;control_port=\(cport);timing_port=\(tport)"),
        ]))
        guard let transport = setup["Transport"], let session = setup["Session"] else {
            throw Failure.bad("the receiver's SETUP answer had no transport")
        }
        sessionID = String(session.split(separator: ";").first ?? "")
        var fields: [String: String] = [:]
        for part in transport.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { fields[kv[0]] = kv[1] }
        }
        guard let audioPort = fields["server_port"].flatMap(UInt16.init),
              let controlPort = fields["control_port"].flatMap(UInt16.init) else {
            throw Failure.bad("the receiver's SETUP answer had no ports (\(transport))")
        }
        log.notice("SETUP \(transport, privacy: .public) session \(self.sessionID, privacy: .public)")

        audioFD = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard audioFD >= 0 else { throw Failure.socket("socket \(errno)") }
        var audioAddr = Self.address(remoteIP, audioPort)
        let rc = withUnsafePointer(to: &audioAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(audioFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else { throw Failure.socket("connect \(errno)") }
        remoteControl = Self.address(remoteIP, controlPort)

        let record = try check(await rtsp.request("RECORD", url, headers: baseHeaders + [
            ("Session", sessionID), ("Range", "npt=0-"), ("RTP-Info", "seq=\(seq0);rtptime=\(ts0)"),
        ]))
        log.notice("RECORD ok, receiver latency \(record["Audio-Latency"] ?? "-", privacy: .public)")
    }

    @discardableResult
    private func check(_ r: RTSPResponse) throws -> RTSPResponse {
        guard r.status == 200 else { throw Failure.refused(r.status, r.reason) }
        return r
    }

    // MARK: - Streaming

    /// Starts sending. `render` is called on the sender thread for each packet, first after `delay`.
    func startStreaming(delay: TimeInterval = 0, render: @escaping Render) {
        streaming.store(true, ordering: .sequentiallyConsistent)
        senderStarted = true
        let t = Thread { [self] in
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            sendLoop(render)
            senderDone.signal()
        }
        t.name = "amx.airplay.send"
        t.qualityOfService = .userInteractive
        t.start()
        keepAlive()
    }

    /// Stops sending at once (returns when the sender thread no longer calls `render`), then
    /// tears the session down in the background.
    func stop() {
        ended.store(true, ordering: .sequentiallyConsistent)
        streaming.store(false, ordering: .sequentiallyConsistent)
        if senderStarted { senderDone.wait(); senderStarted = false }
        Task { [self] in
            if !sessionID.isEmpty {
                _ = try? await rtsp.request("TEARDOWN", url, headers: baseHeaders + [("Session", sessionID)])
            }
            rtsp.cancel()
            // The receive thread holds `self` until it sees this (≤ 0.2 s); deinit closes the sockets.
            alive.store(false, ordering: .sequentiallyConsistent)
            log.notice("session closed")
        }
    }

    /// The receiver closed or the connection failed.
    private func end(_ error: Error?) {
        guard !ended.exchange(true, ordering: .sequentiallyConsistent) else { return }
        log.notice("ended: \(error?.localizedDescription ?? "closed", privacy: .public)")
        onEnded?(error)
    }

    /// Some receivers drop an RTSP session that goes quiet: an OPTIONS every 15 s.
    private func keepAlive() {
        Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(15))
                guard let self, self.streaming.load(ordering: .relaxed) else { return }
                _ = try? await self.rtsp.request("OPTIONS", "*", headers: self.baseHeaders)
            }
        }
    }

    private func sendLoop(_ render: Render) {
        let n = Self.framesPerPacket
        let packetTicks = clock.ticks(seconds: Double(n) / Double(Self.sampleRate))
        let behindLimit = UInt64(clock.ticks(seconds: 0.5))
        var start = mach_absolute_time()
        var count: UInt64 = 0
        var seq = seq0
        var left = [Float](repeating: 0, count: n)
        var right = [Float](repeating: 0, count: n)
        var packet = [UInt8](repeating: 0, count: 12 + 16 + n * 4)

        while streaming.load(ordering: .relaxed) {
            var due = start &+ UInt64(Double(count) * packetTicks)
            let now = mach_absolute_time()
            if now < due {
                mach_wait_until(due)
            } else if now - due > behindLimit {
                // Fell far behind (thread starved): carry on from now instead of bursting.
                start = now &- UInt64(Double(count) * packetTicks)
                due = now
                log.error("sender fell behind, resynced")
            }
            let ts = ts0 &+ UInt32(truncatingIfNeeded: count &* UInt64(n))
            // A sync about once a second, and before the first packet.
            if count % 125 == 0 { sendSync(ts: ts, at: due, first: count == 0) }

            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in render(l.baseAddress!, r.baseAddress!, n) }
            }
            let size = packet.withUnsafeMutableBufferPointer { p -> Int in
                p[0] = 0x80
                p[1] = count == 0 ? 0xE0 : 0x60   // payload type 96, marker on the first packet
                Self.put16(p, 2, seq)
                Self.put32(p, 4, ts)
                Self.put32(p, 8, ssrc)
                return 12 + left.withUnsafeBufferPointer { l in
                    right.withUnsafeBufferPointer { r in
                        ALAC.encodeUncompressed(left: l.baseAddress!, right: r.baseAddress!, frames: n,
                                                into: p.baseAddress! + 12)
                    }
                }
            }
            _ = packet.withUnsafeBytes { send(audioFD, $0.baseAddress, size, 0) }
            let stored = Array(packet[0..<size])
            let s = seq
            history.withLock { h in
                let i = Int(s) % History.size
                h.seq[i] = s
                h.packets[i] = stored
            }
            seq &+= 1
            count &+= 1
        }
    }

    /// 0x80 (0x90 first) 0xD4 0x0007, RTP time now − latency, NTP time now, RTP time now.
    private func sendSync(ts: UInt32, at mach: UInt64, first: Bool) {
        var s = [UInt8](repeating: 0, count: 20)
        s.withUnsafeMutableBufferPointer { p in
            p[0] = first ? 0x90 : 0x80
            p[1] = 0xD4
            Self.put16(p, 2, 7)
            Self.put32(p, 4, ts &- Self.latencyFrames)
            Self.put64(p, 8, clock.ntp(mach))
            Self.put32(p, 16, ts)
        }
        var to = remoteControl
        _ = s.withUnsafeBytes { b in
            withUnsafePointer(to: &to) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(controlFD, b.baseAddress, 20, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    // MARK: - Timing and resend requests

    private func startReceiver() {
        alive.store(true, ordering: .sequentiallyConsistent)
        let t = Thread { [self] in receiveLoop() }
        t.name = "amx.airplay.recv"
        t.qualityOfService = .userInteractive
        t.start()
    }

    private func receiveLoop() {
        var fds = [pollfd(fd: timingFD, events: Int16(POLLIN), revents: 0),
                   pollfd(fd: controlFD, events: Int16(POLLIN), revents: 0)]
        var buf = [UInt8](repeating: 0, count: 2048)
        var timingRequests = 0
        while alive.load(ordering: .relaxed) {
            guard poll(&fds, 2, 200) > 0 else { continue }
            for i in 0..<2 where fds[i].revents & Int16(POLLIN) != 0 {
                var from = sockaddr_storage()
                var fromLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
                let got = buf.withUnsafeMutableBytes { b in
                    withUnsafeMutablePointer(to: &from) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            recvfrom(fds[i].fd, b.baseAddress, b.count, 0, $0, &fromLen)
                        }
                    }
                }
                let received = mach_absolute_time()
                guard got >= 4 else { continue }
                let type = buf[1] & 0x7F
                if i == 0, type == 0x52, got >= 32 {
                    replyTiming(buf, received: received, to: &from, len: fromLen)
                    timingRequests += 1
                    if timingRequests == 1 { log.notice("first timing request answered") }
                } else if i == 1, type == 0x55, got >= 8 {
                    resend(first: UInt16(buf[4]) << 8 | UInt16(buf[5]),
                           count: UInt16(buf[6]) << 8 | UInt16(buf[7]), to: &from, len: fromLen)
                }
            }
        }
    }

    /// 0x80 0xD3 0x0007, 0, origin = their send time, receive time, send time (ours).
    private func replyTiming(_ req: [UInt8], received: UInt64, to: inout sockaddr_storage, len: socklen_t) {
        var r = [UInt8](repeating: 0, count: 32)
        r.withUnsafeMutableBufferPointer { p in
            p[0] = 0x80
            p[1] = 0xD3
            Self.put16(p, 2, 7)
            for k in 0..<8 { p[8 + k] = req[24 + k] }
            Self.put64(p, 16, clock.ntp(received))
            Self.put64(p, 24, clock.ntp(mach_absolute_time()))
        }
        _ = r.withUnsafeBytes { b in
            withUnsafePointer(to: &to) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(timingFD, b.baseAddress, 32, 0, $0, len) }
            }
        }
    }

    /// Each lost packet again, behind 0x80 0xD6 0x0001.
    private func resend(first: UInt16, count: UInt16, to: inout sockaddr_storage, len: socklen_t) {
        for k in 0..<min(count, 64) {
            let s = first &+ k
            let stored: [UInt8]? = history.withLock { h in
                let i = Int(s) % History.size
                return h.seq[i] == s && !h.packets[i].isEmpty ? h.packets[i] : nil
            }
            guard let stored else { continue }
            let out = [0x80, 0xD6, 0x00, 0x01] + stored
            _ = out.withUnsafeBytes { b in
                withUnsafePointer(to: &to) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(controlFD, b.baseAddress, b.count, 0, $0, len)
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private static func udpSocket() throws -> (Int32, UInt16) {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw Failure.socket("socket \(errno)") }
        var a = address(in_addr(s_addr: INADDR_ANY), 0)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, len) == 0 && getsockname(fd, $0, &len) == 0
            }
        }
        guard ok else { close(fd); throw Failure.socket("bind \(errno)") }
        return (fd, UInt16(bigEndian: a.sin_port))
    }

    private static func address(_ ip: in_addr, _ port: UInt16) -> sockaddr_in {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr = ip
        return a
    }

    private static func put16(_ p: UnsafeMutableBufferPointer<UInt8>, _ at: Int, _ v: UInt16) {
        p[at] = UInt8(v >> 8); p[at + 1] = UInt8(v & 0xFF)
    }
    private static func put32(_ p: UnsafeMutableBufferPointer<UInt8>, _ at: Int, _ v: UInt32) {
        for k in 0..<4 { p[at + k] = UInt8((v >> (24 - 8 * UInt32(k))) & 0xFF) }
    }
    private static func put64(_ p: UnsafeMutableBufferPointer<UInt8>, _ at: Int, _ v: UInt64) {
        for k in 0..<8 { p[at + k] = UInt8((v >> (56 - 8 * UInt64(k))) & 0xFF) }
    }
}

// MARK: - NTP clock

/// Our clock as NTP time: mach ticks since start, on top of the wall clock at start.
private struct NTPClock {
    private let baseMach = mach_absolute_time()
    private let baseNTP: UInt64
    private let secondsPerTick: Double

    init() {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        secondsPerTick = Double(tb.numer) / Double(tb.denom) / 1e9
        var tv = timeval()
        gettimeofday(&tv, nil)
        let secs = UInt64(tv.tv_sec) + 2_208_988_800   // 1970 → 1900
        baseNTP = secs << 32 | UInt64(Double(tv.tv_usec) / 1e6 * 4_294_967_296)
    }

    func ticks(seconds: Double) -> Double { seconds / secondsPerTick }

    func ntp(_ mach: UInt64) -> UInt64 {
        let elapsed = Double(mach &- baseMach) * secondsPerTick
        return baseNTP &+ UInt64(elapsed * 4_294_967_296)
    }
}

// MARK: - ALAC

enum ALAC {
    /// One uncompressed ("escape") Apple Lossless frame, 16-bit stereo: channel-pair element,
    /// size present, not compressed, the samples (left, right, big-endian), end element.
    /// Returns its length in bytes. `out` needs frames × 4 + 8 bytes.
    static func encodeUncompressed(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frames: Int,
                                   into out: UnsafeMutablePointer<UInt8>) -> Int {
        var w = BitWriter(out)
        w.write(1, 3)          // element: channel pair
        w.write(0, 4)          // element instance tag
        w.write(0, 12)         // unused
        w.write(1, 1)          // the frame states its size
        w.write(0, 2)          // no extra bits
        w.write(1, 1)          // not compressed
        w.write(UInt32(frames), 32)
        for i in 0..<frames {
            w.write(UInt32(UInt16(bitPattern: pcm16(left[i]))), 16)
            w.write(UInt32(UInt16(bitPattern: pcm16(right[i]))), 16)
        }
        w.write(7, 3)          // end element
        return w.finish()
    }

    @inline(__always) static func pcm16(_ x: Float) -> Int16 {
        let c = x.isFinite ? min(max(x, -1), 1) : 0
        return Int16((c * 32767).rounded())
    }

    /// Writes bits most significant first.
    struct BitWriter {
        private let out: UnsafeMutablePointer<UInt8>
        private var byte = 0
        private var acc: UInt64 = 0
        private var bits = 0

        init(_ out: UnsafeMutablePointer<UInt8>) { self.out = out }

        mutating func write(_ value: UInt32, _ count: Int) {
            acc = acc << UInt64(count) | (UInt64(value) & ((1 << UInt64(count)) - 1))
            bits += count
            while bits >= 8 {
                bits -= 8
                out[byte] = UInt8((acc >> UInt64(bits)) & 0xFF)
                byte += 1
            }
            acc &= (1 << UInt64(bits)) - 1
        }

        /// Pads the last byte with zeros; returns the length.
        mutating func finish() -> Int {
            if bits > 0 { out[byte] = UInt8((acc << UInt64(8 - bits)) & 0xFF); byte += 1; bits = 0 }
            return byte
        }
    }
}

// MARK: - RTSP

struct RTSPResponse {
    let status: Int
    let reason: String
    let headers: [String: String]
    let body: Data

    subscript(_ key: String) -> String? { headers[key.lowercased()] }

    /// Takes one complete response off the front of `buffer`, or nil if it isn't all there yet.
    static func parse(_ buffer: inout Data) -> RTSPResponse? {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let statusLine = lines.removeFirst().split(separator: " ", maxSplits: 2).map(String.init)
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "") ?? 0
        guard buffer.distance(from: end.upperBound, to: buffer.endIndex) >= length else { return nil }
        let bodyEnd = buffer.index(end.upperBound, offsetBy: length)
        let body = Data(buffer[end.upperBound..<bodyEnd])
        buffer = Data(buffer[bodyEnd...])
        return RTSPResponse(status: statusLine.count > 1 ? Int(statusLine[1]) ?? 0 : 0,
                            reason: statusLine.count > 2 ? statusLine[2] : "", headers: headers, body: body)
    }
}

/// RTSP over one TCP connection, one request at a time.
final class RTSPClient: @unchecked Sendable {
    struct IPv4 { let addr: in_addr; let text: String }

    var onClosed: ((Error?) -> Void)?

    private let conn: NWConnection
    private let queue = DispatchQueue(label: "amx.airplay.rtsp")
    private let log = Logger(subsystem: "com.hreinsson.Audiomaxxer2", category: "airplay")
    private var buffer = Data()
    private var waiter: CheckedContinuation<RTSPResponse, Error>?
    private var closedError: Error?
    private var cseq = 0

    init(endpoint: NWEndpoint) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        let params = NWParameters(tls: nil, tcp: tcp)
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        conn = NWConnection(to: endpoint, using: params)
    }

    var localIPv4: IPv4? { Self.ipv4(conn.currentPath?.localEndpoint) }
    var remoteIPv4: IPv4? { Self.ipv4(conn.currentPath?.remoteEndpoint) }

    private static func ipv4(_ e: NWEndpoint?) -> IPv4? {
        guard case .hostPort(let host, _)? = e, case .ipv4(let a) = host else { return nil }
        let b = [UInt8](a.rawValue)
        guard b.count == 4 else { return nil }
        var addr = in_addr()
        withUnsafeMutableBytes(of: &addr) { for k in 0..<4 { $0[k] = b[k] } }
        return IPv4(addr: addr, text: b.map(String.init).joined(separator: "."))
    }

    func open() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            // Only touched on `queue` (serial).
            final class Once: @unchecked Sendable { var done = false }
            let once = Once()
            let finish: @Sendable (Error?) -> Void = { e in
                guard !once.done else { return }
                once.done = true
                if let e { c.resume(throwing: e) } else { c.resume() }
            }
            conn.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    finish(nil)
                    self.receive()
                case .waiting(let e):
                    // Unreachable, refused, or Local Network access not allowed.
                    finish(e)
                    self.conn.cancel()
                case .failed(let e):
                    if once.done { self.closed(e) } else { finish(e) }
                case .cancelled:
                    if once.done { self.closed(nil) } else { finish(RAOPSession.Failure.closed) }
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 6) { [weak self] in
                guard !once.done else { return }
                finish(RAOPSession.Failure.timeout)
                self?.conn.cancel()
            }
        }
    }

    func cancel() { conn.cancel() }

    func request(_ method: String, _ uri: String, headers: [(String, String)],
                 body: Data? = nil) async throws -> RTSPResponse {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<RTSPResponse, Error>) in
            queue.async { [self] in
                if let e = closedError { c.resume(throwing: e); return }
                cseq += 1
                let mine = cseq
                var head = "\(method) \(uri) RTSP/1.0\r\nCSeq: \(mine)\r\n"
                for (k, v) in headers { head += "\(k): \(v)\r\n" }
                if let body { head += "Content-Length: \(body.count)\r\n" }
                head += "\r\n"
                var data = Data(head.utf8)
                if let body { data.append(body) }
                waiter = c
                conn.send(content: data, completion: .contentProcessed { [weak self] e in
                    if let e { self?.closed(e) }
                })
                queue.asyncAfter(deadline: .now() + 5) { [weak self] in
                    guard let self, self.cseq == mine, let w = self.waiter else { return }
                    self.waiter = nil
                    self.log.error("\(method, privacy: .public) timed out")
                    w.resume(throwing: RAOPSession.Failure.timeout)
                }
                deliver()
            }
        }
    }

    private func receive() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                self.deliver()
            }
            if let error { self.closed(error); return }
            if isComplete { self.closed(nil); return }
            self.receive()
        }
    }

    private func deliver() {
        while let r = RTSPResponse.parse(&buffer) {
            if let w = waiter {
                waiter = nil
                if r.status != 200 { log.notice("RTSP \(r.status) \(r.reason, privacy: .public)") }
                w.resume(returning: r)
            } else {
                log.notice("unexpected RTSP message \(r.status), dropped")
            }
        }
    }

    private func closed(_ error: Error?) {
        guard closedError == nil else { return }
        closedError = error ?? RAOPSession.Failure.closed
        if let w = waiter { waiter = nil; w.resume(throwing: closedError!) }
        onClosed?(error)
    }
}
