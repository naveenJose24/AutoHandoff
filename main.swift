// AutoHandoff — frees Bluetooth headphones for your iPhone when the Mac goes quiet,
// and pulls them back when the Mac starts playing again.
//
// Design rule: AutoHandoff never makes the Mac look busier than it already is.
// It only listens to audio for a moment, and only when an output is ALREADY running,
// so other headphones (AirPods automatic switching) are never held on the Mac.
//
//   1. Does nothing unless the target headphones are connected AND the Mac's default output.
//   2. If the headphone output isn't running at all → silent. If it's running (a paused app
//      may keep it open), a 0.5 s process-tap sample checks for real sound.
//   3. After AH_IDLE seconds of silence (and no mic in use), the headphones are disconnected
//      so a multipoint headset is free to switch to the phone. Built-in speakers are muted.
//   4. While released: if the speakers start running with real sound, the headphones are
//      reconnected and made default, and the speakers unmuted. If the user picks another
//      output (e.g. AirPods), AutoHandoff unmutes the speakers and stands down.
//
// Config via environment (set in the LaunchAgent plist):
//   AH_NAME   headphone name substring          (default "WH-1000XM4")
//   AH_IDLE   seconds of silence before release (default 1.5)

import Foundation
import CoreAudio
import AudioToolbox
import IOBluetooth
import AppKit

let headphoneName = ProcessInfo.processInfo.environment["AH_NAME"] ?? "WH-1000XM4"
let idleSeconds = Double(ProcessInfo.processInfo.environment["AH_IDLE"] ?? "") ?? 1.5
let silenceThreshold: Float = 0.0005   // ~ -66 dBFS
let reconnectCooldown: Double = 15

func log(_ s: String) {
    let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
    FileHandle.standardError.write("[\(f.string(from: Date()))] \(s)\n".data(using: .utf8)!)
}

// MARK: - CoreAudio helpers

func addr(_ sel: AudioObjectPropertySelector,
          _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

func getUInt32(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector,
               _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
    var a = addr(sel, scope); var v: UInt32 = 0; var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &v) == noErr ? v : nil
}

func getString(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
    var a = addr(sel); var v: Unmanaged<CFString>?; var size = UInt32(MemoryLayout<CFString?>.size)
    guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &v) == noErr, let s = v else { return nil }
    return s.takeRetainedValue() as String
}

func allDevices() -> [AudioDeviceID] {
    var a = addr(kAudioHardwarePropertyDevices); var size: UInt32 = 0
    let sys = AudioObjectID(kAudioObjectSystemObject)
    guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &size) == noErr else { return [] }
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(sys, &a, 0, nil, &size, &ids) == noErr else { return [] }
    return ids
}

func hasStreams(_ dev: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Bool {
    var a = addr(kAudioDevicePropertyStreams, scope); var size: UInt32 = 0
    return AudioObjectGetPropertyDataSize(dev, &a, 0, nil, &size) == noErr && size > 0
}

func headphoneOutputDevice() -> AudioDeviceID? {
    allDevices().first {
        hasStreams($0, kAudioObjectPropertyScopeOutput) &&
        (getString($0, kAudioObjectPropertyName)?.contains(headphoneName) ?? false)
    }
}

func builtInOutputDevice() -> AudioDeviceID? {
    allDevices().first {
        getUInt32($0, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn &&
        hasStreams($0, kAudioObjectPropertyScopeOutput)
    }
}

func defaultOutput() -> AudioDeviceID? {
    getUInt32(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice)
}

func isRunning(_ dev: AudioDeviceID) -> Bool {
    getUInt32(dev, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1
}

func anyMicInUse() -> Bool {
    allDevices().contains {
        hasStreams($0, kAudioObjectPropertyScopeInput) &&
        getUInt32($0, kAudioDevicePropertyDeviceIsRunningSomewhere, kAudioObjectPropertyScopeInput) == 1
    }
}

func setDefaultOutput(_ dev: AudioDeviceID) {
    var a = addr(kAudioHardwarePropertyDefaultOutputDevice); var d = dev
    AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil,
                               UInt32(MemoryLayout<AudioDeviceID>.size), &d)
}

// Virtual main volume (0...1) of an output device; what the menu-bar slider shows.
func getVolume(_ dev: AudioDeviceID) -> Float32? {
    var a = addr(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput)
    var v: Float32 = 0; var size = UInt32(MemoryLayout<Float32>.size)
    return AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &v) == noErr ? v : nil
}

func setVolume(_ dev: AudioDeviceID, _ v: Float32) {
    var a = addr(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput)
    var x = v
    AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &x)
}

func setMute(_ dev: AudioDeviceID, _ on: Bool) {
    var a = addr(kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput); var v: UInt32 = on ? 1 : 0
    AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v)
}

// MARK: - Short system-audio sample (tap exists only for ~0.5 s)

final class PeakBox: @unchecked Sendable {
    private let lock = NSLock(); private var v: Float = 0
    func update(_ x: Float) { lock.lock(); if x > v { v = x }; lock.unlock() }
    var value: Float { lock.lock(); defer { lock.unlock() }; return v }
}

/// Returns peak level of everything the Mac plays over `seconds`, or nil if the tap failed.
func samplePeak(seconds: Double = 0.2) -> Float? {
    let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
    desc.uuid = UUID(); desc.isPrivate = true; desc.muteBehavior = .unmuted
    var tapID = AudioObjectID(kAudioObjectUnknown)
    guard AudioHardwareCreateProcessTap(desc, &tapID) == noErr else { return nil }
    defer { AudioHardwareDestroyProcessTap(tapID) }

    var dict: [String: Any] = [
        kAudioAggregateDeviceNameKey: "AutoHandoff Meter",
        kAudioAggregateDeviceUIDKey: "AutoHandoffMeter-\(UUID().uuidString)",
        kAudioAggregateDeviceIsPrivateKey: true,
        kAudioAggregateDeviceIsStackedKey: false,
        kAudioAggregateDeviceTapAutoStartKey: true,
        kAudioAggregateDeviceTapListKey: [[
            kAudioSubTapUIDKey: desc.uuid.uuidString,
            kAudioSubTapDriftCompensationKey: true,
        ]],
    ]
    if let b = builtInOutputDevice(), let uid = getString(b, kAudioDevicePropertyDeviceUID) {
        dict[kAudioAggregateDeviceMainSubDeviceKey] = uid
        dict[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: uid]]
    }
    var aggID = AudioObjectID(kAudioObjectUnknown)
    guard AudioHardwareCreateAggregateDevice(dict as CFDictionary, &aggID) == noErr else { return nil }
    defer { AudioHardwareDestroyAggregateDevice(aggID) }

    let peak = PeakBox()
    var procID: AudioDeviceIOProcID?
    let queue = DispatchQueue(label: "autohandoff.meter")
    guard AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, queue, { _, input, _, _, _ in
        let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        var p: Float = 0
        for buf in abl {
            guard let d = buf.mData?.assumingMemoryBound(to: Float.self) else { continue }
            for i in 0..<(Int(buf.mDataByteSize) / MemoryLayout<Float>.size) { p = max(p, abs(d[i])) }
        }
        peak.update(p)
    }) == noErr, let procID else { return nil }
    defer { AudioDeviceDestroyIOProcID(aggID, procID) }

    guard AudioDeviceStart(aggID, procID) == noErr else { return nil }
    Thread.sleep(forTimeInterval: seconds)
    AudioDeviceStop(aggID, procID)
    return peak.value
}

/// True only if `dev` is already running AND something audible is playing.
func makingSound(on dev: AudioDeviceID) -> Bool {
    guard isRunning(dev) else { return false }        // nothing open → silent, no tap needed
    guard let p = samplePeak() else { return true }   // tap failed: assume busy, never release wrongly
    return p > silenceThreshold
}

// MARK: - Bluetooth

func pairedHeadphones() -> IOBluetoothDevice? {
    (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice])?.first {
        $0.name?.contains(headphoneName) ?? false
    }
}

// MARK: - Main loop (v3)
//
// Soft release: instead of disconnecting Bluetooth, move the Mac's output to the muted
// speakers. The Mac's audio stream to the headphones stops, so the headset hands over to the
// phone, but the Bluetooth link stays up. Coming back is just switching the output back:
// no 3–5 s reconnect. Hard release (disconnect) is only a fallback when an app keeps the
// headphone output open anyway, or after AH_HARD_AFTER seconds if set.

let hardAfter = Double(ProcessInfo.processInfo.environment["AH_HARD_AFTER"] ?? "") ?? 0  // 0 = never

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--render"), i + 1 < args.count {
    MainActor.assumeIsolated { StatusBar.renderIcon(to: args[i + 1] + "/menubar-icon.png") }
    exit(0)
}
do {
guard pairedHeadphones() != nil else { log("No paired device named '\(headphoneName)'"); exit(1) }
log("AutoHandoff v4 running for '\(headphoneName)', soft release after \(idleSeconds)s of silence" +
    (hardAfter > 0 ? ", disconnect after \(hardAfter)s more" : ""))
}

enum Mode { case normal, soft, hard }
var mode = Mode.normal
var lastSound = Date()
var softSince = Date()
var savedVolume: Float32?   // headphone volume before handoff, restored on return
var lastReconnectAttempt = Date.distantPast

func unmuteSpeakers() { if let b = builtInOutputDevice() { setMute(b, false) } }

func backToHeadphones(_ hp: AudioDeviceID, _ why: String) {
    setDefaultOutput(hp); unmuteSpeakers(); mode = .normal; lastSound = Date(); manualHold = false
    if let v = savedVolume {
        // The headset re-syncs its own level (often the phone's) right after the switch,
        // so restore a few times while that settles.
        for d in [0.2, 0.8, 1.6, 3.0] {
            worker.asyncAfter(deadline: .now() + d) {
                guard mode == .normal, let cur = headphoneOutputDevice(), defaultOutput() == cur else { return }
                if let now = getVolume(cur), abs(now - v) > 0.01 { setVolume(cur, v) }
            }
        }
        log("Restoring headphone volume to \(Int(v * 100))%")
    }
    log(why)
}

func standDown() { unmuteSpeakers(); mode = .normal; manualHold = false; log("Other output selected, standing down") }

var paused = false
var manualHold = false   // "Send to iPhone now": stay released until the user brings it back

func softRelease(_ bt: IOBluetoothDevice, _ hp: AudioDeviceID, _ why: String) {
    guard let b = builtInOutputDevice() else { return }
    savedVolume = getVolume(hp)
    setMute(b, true)
    setDefaultOutput(b)
    mode = .soft; softSince = Date()
    log(why)
}

func reportState() {
    guard let bt = pairedHeadphones() else { StatusBar.shared.update(.absent, name: headphoneName); return }
    let name = bt.name ?? headphoneName
    // Not connected to this Mac (off, out of range, Bluetooth off) → no icon at all.
    guard bt.isConnected() else { StatusBar.shared.update(.absent, name: name); return }
    let s: HeadphoneState = paused ? .paused : mode != .normal ? .onPhone : .onMac
    StatusBar.shared.update(s, name: name)
}

func tick() {
    if !paused { tickCore() }
    reportState()
}

func tickCore() {
    guard let bt = pairedHeadphones() else { return }

    switch mode {
    case .normal:
        // Only act when our headphones are connected and are the Mac's output.
        guard bt.isConnected(), let hp = headphoneOutputDevice(), defaultOutput() == hp else {
            lastSound = Date(); return
        }
        if makingSound(on: hp) || anyMicInUse() { lastSound = Date(); return }
        let silentFor = Date().timeIntervalSince(lastSound)
        guard silentFor >= idleSeconds else { return }
        softRelease(bt, hp, "Mac silent \(String(format: "%.1f", silentFor))s → soft release (output moved off headphones)")

    case .soft:
        // Headphones switched off / out of range while released: give the Mac its speakers back.
        if !bt.isConnected() {
            unmuteSpeakers(); mode = .normal; manualHold = false
            log("Headphones disconnected → speakers unmuted")
            return
        }
        guard let b = builtInOutputDevice() else { return }
        let def = defaultOutput()
        if let hp = headphoneOutputDevice(), def == hp { backToHeadphones(hp, "User picked headphones again"); return }
        guard def == b else { standDown(); return }

        if !manualHold && makingSound(on: b) {
            if bt.isConnected(), let hp = headphoneOutputDevice() {
                backToHeadphones(hp, "Mac playing → output back to headphones (instant)")
            } else {
                mode = .hard   // link dropped meanwhile → use reconnect path
            }
            return
        }
        // Fallbacks to a real disconnect.
        let pinned = headphoneOutputDevice().map(isRunning) ?? false
        let inSoft = Date().timeIntervalSince(softSince)
        if (pinned && inSoft > 3) || (hardAfter > 0 && inSoft > hardAfter) {
            bt.closeConnection(); mode = .hard
            log(pinned ? "An app still holds the headphones → disconnecting" : "Soft timeout → disconnecting")
        }

    case .hard:
        if bt.isConnected(), let hp = headphoneOutputDevice() {
            backToHeadphones(hp, "Headphones reconnected → back on Mac"); return
        }
        guard let b = builtInOutputDevice(), defaultOutput() == b else { standDown(); return }
        if Date().timeIntervalSince(lastReconnectAttempt) > reconnectCooldown && makingSound(on: b) {
            lastReconnectAttempt = Date()
            log("Mac playing → reconnecting headphones")
            if bt.openConnection() != kIOReturnSuccess {
                log("Reconnect failed (headphones off or busy). Unmuting speakers.")
                unmuteSpeakers(); mode = .normal
            }
        }
    }
}

// Check every 0.5 s while headphones own the Mac, every 0.25 s while released (fast return).
let worker = DispatchQueue(label: "autohandoff.loop")
func schedule() {
    worker.asyncAfter(deadline: .now() + (mode == .normal ? 0.5 : 0.25)) { tick(); schedule() }
}
    StatusBar.shared.onSend = {
        worker.async {
            guard mode == .normal, let bt = pairedHeadphones(), bt.isConnected(),
                  let hp = headphoneOutputDevice() else { return }
            manualHold = true
            softRelease(bt, hp, "Menu → sent to iPhone")
            reportState()
        }
    }
    StatusBar.shared.onBack = {
        worker.async {
            guard let bt = pairedHeadphones() else { return }
            if mode == .soft, let hp = headphoneOutputDevice() { backToHeadphones(hp, "Menu → back to Mac") }
            else if mode == .hard { lastReconnectAttempt = Date(); _ = bt.openConnection() }
            reportState()
        }
    }
    StatusBar.shared.onPause = { p in
        worker.async {
            paused = p
            if p, mode == .soft, let hp = headphoneOutputDevice() { backToHeadphones(hp, "Paused → back to Mac") }
            log(p ? "Paused from menu" : "Resumed from menu")
            reportState()
        }
    }
    // Listening mode (NC / Ambient / Off) over the Sony control channel.
    StatusBar.shared.onRefreshMode = {
        SonyControl.shared.readMode { m in StatusBar.shared.showMode(m) }
    }
    StatusBar.shared.onSetMode = { m in
        log("Menu → set listening mode \(m)")
        SonyControl.shared.setMode(m) { ok in
            // Re-read so the checkmark reflects the real state even if the set was refused.
            SonyControl.shared.readMode { StatusBar.shared.showMode($0) }
            log("Listening mode set \(ok ? "ok" : "failed")")
        }
    }
    DispatchQueue.main.async { StatusBar.shared.install() }
    schedule()

signal(SIGTERM) { _ in
    if let b = builtInOutputDevice() { setMute(b, false) }
    exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)   // no Dock icon, no menu bar
app.run()
