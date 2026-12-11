// control.swift — Sony control channel (RFCOMM) for reading and setting the
// listening mode (Noise Cancelling / Ambient Sound / Off) on a WH-1000XM4.
//
// Read-only discovery proved the protocol; the mode payloads below were captured
// live from this family of headset and round-trip verified (set → read-back → restore).
//
// The channel is opened only around a user action and closed again after a few seconds
// idle, so it never holds the headset to the Mac and never fights AutoHandoff's handoff.
// All channel work runs on one dedicated thread with its own run loop; delegate
// callbacks from IOBluetooth arrive there too. Public calls hop onto that thread and
// deliver their result back on the main queue.

import Foundation
import IOBluetooth

enum Listening: Equatable {
    case nc, ambient, off, other([UInt8])

    /// Payload after the "02" sub-type, as the headset reports / accepts it.
    var bytes: [UInt8] {
        switch self {
        case .nc:        return [0x01, 0x02, 0x02, 0x01, 0x00, 0x00]
        case .ambient:   return [0x01, 0x02, 0x00, 0x01, 0x00, 0x14]
        case .off:       return [0x00, 0x02, 0x00, 0x01, 0x00, 0x14]
        case .other(let b): return b
        }
    }

    static func from(_ b: [UInt8]) -> Listening {
        if b == Listening.nc.bytes { return .nc }
        if b == Listening.ambient.bytes { return .ambient }
        if b == Listening.off.bytes { return .off }
        // Fall back on the meaning of the bytes, so ambient at another level still reads as ambient.
        guard b.count >= 6 else { return .other(b) }
        if b[0] == 0x00 { return .off }       // NC/ASM function disabled
        if b[2] != 0x00 { return .nc }        // NC engaged
        return .ambient                        // NC off, ambient on
    }
}

private final class Box: NSObject { let fn: () -> Void; init(_ f: @escaping () -> Void) { fn = f } }

final class SonyControl: NSObject, IOBluetoothRFCOMMChannelDelegate {
    static let shared = SonyControl()

    private var thread: Thread!
    private var channel: IOBluetoothRFCOMMChannel?
    private var rx = [UInt8]()
    private var seq: UInt8 = 0
    private var gotAck = false
    private var inbox: [(table: UInt8, payload: [UInt8])] = []
    private var closed = true
    private var idleClose: Timer?

    /// Last mode we read, for instant menu display. Touched only on the control thread,
    /// read via `cachedMode` which copies it.
    private var lastMode: Listening?
    private let cacheLock = NSLock()
    var cachedMode: Listening? { cacheLock.lock(); defer { cacheLock.unlock() }; return lastMode }
    private func cache(_ m: Listening?) { cacheLock.lock(); lastMode = m; cacheLock.unlock() }

    override init() {
        super.init()
        thread = Thread { [weak self] in
            let rl = RunLoop.current
            rl.add(NSMachPort(), forMode: .default)   // keep the run loop alive with no timers
            while self != nil && !Thread.current.isCancelled {
                rl.run(mode: .default, before: Date().addingTimeInterval(2))
            }
        }
        thread.name = "sony.control"
        thread.start()
    }

    // MARK: thread hop

    @objc private func runBox(_ b: Box) { b.fn() }
    private func onThread(_ fn: @escaping () -> Void) {
        perform(#selector(runBox(_:)), on: thread, with: Box(fn), waitUntilDone: false)
    }

    // MARK: public API (call from anywhere; completion on main)

    /// Reads the current listening mode. completion(nil) if unreachable (off, or Sony app holds the channel).
    /// Retries once on a fresh channel, since the first exchange after a cold open can miss its reply.
    func readMode(_ completion: @escaping (Listening?) -> Void) {
        onThread { [self] in
            var m: Listening?
            for attempt in 0..<2 {
                guard ensureOpen() else { break }
                m = readModeNow()
                if m != nil { break }
                if attempt == 0 { closeNow(); pump(0.2) }   // cold-open miss: reopen and retry once
            }
            cache(m)
            scheduleIdleClose()
            main { completion(m) }
        }
    }

    /// Sets a mode, then reads back to confirm. completion(true) only if the read-back matches.
    /// Retries once on a fresh channel to cover a cold-open miss on the first action.
    func setMode(_ mode: Listening, _ completion: @escaping (Bool) -> Void) {
        onThread { [self] in
            var got: Listening?
            for attempt in 0..<2 {
                guard ensureOpen() else { break }
                _ = query(table: 0x0C, payload: [0x68, 0x02] + mode.bytes, wait: 1.5)
                pump(0.4)
                got = readModeNow()
                if got == mode { break }
                if attempt == 0 { closeNow(); pump(0.2) }   // reopen and send again; setting the same mode twice is harmless
            }
            let ok = (got == mode)
            if let got = got { cache(got) }
            log("SonyControl: set \(mode) -> read back \(got.map { "\($0)" } ?? "nil") (\(ok ? "ok" : "mismatch"))")
            scheduleIdleClose()
            main { completion(ok) }
        }
    }

    private func main(_ fn: @escaping () -> Void) { DispatchQueue.main.async(execute: fn) }

    // MARK: open / close (control thread only)

    private func readModeNow() -> Listening? {
        guard let r = query(table: 0x0C, payload: [0x66, 0x02], wait: 1.0), r.count >= 8 else { return nil }
        return .from(Array(r.dropFirst(2)))
    }

    private func scheduleIdleClose() {
        idleClose?.invalidate()
        idleClose = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in self?.closeNow() }
    }

    private func closeNow() {
        idleClose?.invalidate(); idleClose = nil
        _ = channel?.close(); channel = nil; closed = true
    }

    /// Opens the Sony control channel if not already open, and does the init handshake.
    private func ensureOpen() -> Bool {
        if !closed, channel != nil { return true }
        rx.removeAll(); inbox.removeAll(); seq = 0; closed = true
        guard let dev = pairedHeadphones(), dev.isConnected() else { return false }

        let u: [UInt8] = [0x96, 0xCC, 0x20, 0x3E, 0x50, 0x68, 0x46, 0xAD, 0xB3, 0x2D, 0xE3, 0x16, 0xF5, 0xE0, 0x69, 0xBA]
        let uuid = IOBluetoothSDPUUID(bytes: u, length: 16)
        var rec = dev.getServiceRecord(for: uuid)
        if rec == nil {
            // Cached SDP missing the record: scan the device's services, then query once.
            rec = sonyService(dev, u)
            if rec == nil { dev.performSDPQuery(nil); Thread.sleep(forTimeInterval: 1.5); rec = dev.getServiceRecord(for: uuid) ?? sonyService(dev, u) }
        }
        guard let r = rec else { log("SonyControl: control service not found"); return false }
        var cid: BluetoothRFCOMMChannelID = 0
        guard r.getRFCOMMChannelID(&cid) == kIOReturnSuccess else { return false }
        var c: IOBluetoothRFCOMMChannel?
        guard dev.openRFCOMMChannelSync(&c, withChannelID: cid, delegate: self) == kIOReturnSuccess, let cc = c else {
            log("SonyControl: channel busy (Sony app open on phone?)"); return false
        }
        channel = cc; closed = false
        pump(0.3)
        guard !closed else { return false }
        // Init handshake; some firmwares want it before they answer.
        _ = query(table: 0x0C, payload: [0x00, 0x00], wait: 1.0)
        return !closed
    }

    private func sonyService(_ dev: IOBluetoothDevice, _ bytes: [UInt8]) -> IOBluetoothSDPServiceRecord? {
        let want = "uuid:" + hexStr(bytes).replacingOccurrences(of: " ", with: "")
        for r in (dev.services as? [IOBluetoothSDPServiceRecord]) ?? [] {
            if describe(r.getAttributeDataElement(0x0001)).lowercased().contains(want.lowercased()) { return r }
        }
        return nil
    }

    private func describe(_ e: IOBluetoothSDPDataElement?) -> String {
        guard let e = e else { return "" }
        switch e.getTypeDescriptor() {
        case 3: return e.getUUIDValue().map { "uuid:" + hexStr([UInt8]($0 as Data)).replacingOccurrences(of: " ", with: "") } ?? ""
        case 6, 7: return ((e.getArrayValue() as? [IOBluetoothSDPDataElement]) ?? []).map { describe($0) }.joined(separator: ",")
        default: return ""
        }
    }

    // MARK: delegate (control thread)

    func rfcommChannelData(_ ch: IOBluetoothRFCOMMChannel!, data p: UnsafeMutableRawPointer!, length n: Int) {
        rx.append(contentsOf: UnsafeBufferPointer(start: p.assumingMemoryBound(to: UInt8.self), count: n))
        parse()
    }
    func rfcommChannelClosed(_ ch: IOBluetoothRFCOMMChannel!) { closed = true; channel = nil }

    // MARK: framing (identical scheme to the verified probe)

    private func parse() {
        while true {
            guard let s = rx.firstIndex(of: 0x3E) else { rx.removeAll(); return }
            if s > 0 { rx.removeFirst(s) }
            guard let e = rx.firstIndex(of: 0x3C) else { return }
            let raw = Array(rx[1..<e]); rx.removeFirst(e + 1)
            var b = [UInt8](); var i = 0
            while i < raw.count { if raw[i] == 0x3D, i + 1 < raw.count { b.append(raw[i + 1] | 0x10); i += 2 } else { b.append(raw[i]); i += 1 } }
            guard b.count >= 7 else { continue }
            let type = b[0], sq = b[1]
            let len = Int(b[2]) << 24 | Int(b[3]) << 16 | Int(b[4]) << 8 | Int(b[5])
            guard b.count == 6 + len + 1 else { continue }
            let payload = Array(b[6..<(6 + len)])
            if type == 0x01 { seq = sq; gotAck = true }
            else { send(type: 0x01, seq: 1 - (sq & 1), payload: []); inbox.append((type, payload)) }
        }
    }

    private func send(type: UInt8, seq: UInt8, payload: [UInt8]) {
        let n = payload.count
        var body: [UInt8] = [type, seq, UInt8((n >> 24) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)] + payload
        body.append(UInt8(body.reduce(0) { ($0 + Int($1)) & 0xFF }))
        var out: [UInt8] = [0x3E]
        for x in body { if x == 0x3C || x == 0x3D || x == 0x3E { out.append(0x3D); out.append(x & 0xEF) } else { out.append(x) } }
        out.append(0x3C)
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: out.count)
        buf.initialize(from: out, count: out.count)
        _ = channel?.writeAsync(buf, length: UInt16(out.count), refcon: nil)
        // small leak per frame; this process is long-lived but sends only a few frames per interaction
    }

    /// Sends one request and returns the matching reply payload (command byte + 1), if any.
    @discardableResult
    private func query(table: UInt8, payload: [UInt8], wait: Double) -> [UInt8]? {
        guard !closed, let cmd = payload.first else { return nil }
        var acked = false
        for _ in 0..<3 {
            gotAck = false
            send(type: table, seq: seq, payload: payload)
            let end = Date().addingTimeInterval(0.4)
            while !gotAck && !closed && Date() < end { pump(0.004) }
            if gotAck { acked = true; break }
        }
        guard acked else { return nil }
        let end = Date().addingTimeInterval(wait)
        while !closed {
            if let i = inbox.firstIndex(where: { $0.table == table && $0.payload.first == cmd &+ 1 }) {
                return inbox.remove(at: i).payload
            }
            if Date() >= end { break }
            pump(0.004)
        }
        return nil
    }

    /// Spin this thread's run loop so RFCOMM input is processed while we wait.
    private func pump(_ s: Double) { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(s)) }
}

func hexStr(_ b: [UInt8]) -> String { b.map { String(format: "%02X", $0) }.joined(separator: " ") }
