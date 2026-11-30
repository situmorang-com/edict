//
//  AudioDevices.swift
//  Which microphone the Mac records from, and what happens to everything else that is playing.
//
//  Core Audio's public HAL properties only. Nothing here touches `AVAudioEngine`, and that is the
//  design: RECON's device-pinning trap records that an engine cannot be pointed at a non-default
//  input on this OS (`start()` fails with −10868), so the one dependable way to choose a microphone
//  is to choose the system's. `AudioCapture` goes on following the default, exactly as before.
//

import CoreAudio
import Foundation
import IOKit

// MARK: - Devices

/// One input device, as Core Audio describes it.
public struct MicrophoneDevice: Sendable, Hashable, Identifiable {
    /// Core Audio's persistent identifier. Survives a reboot and a re-plug, which the numeric
    /// `AudioDeviceID` does not — so this is what goes in Settings.
    public var uid: String
    public var name: String
    /// True for the microphone built into the Mac.
    public var isBuiltIn: Bool

    public var id: String { uid }

    public init(uid: String, name: String, isBuiltIn: Bool) {
        self.uid = uid
        self.name = name
        self.isBuiltIn = isBuiltIn
    }
}

/// The microphone-priority rule, and the Core Audio calls behind it.
///
/// ## What the priority list does, stated plainly
///
/// It makes the first connected microphone on the list the **Mac's** input device — for every app,
/// not only for Edict. That is a real side effect and the settings pane says so. It is also what
/// the feature is for in practice: the common complaint is a pair of earphones connecting and
/// taking over the input with a worse microphone, and the fix for that is a rule about the system
/// default, which is what Wispr Flow, FluidVoice and Handy each expose in their own way.
///
/// An empty list means Edict never touches the input device, which is how it has always behaved.
public enum MicrophoneCatalog {

    // MARK: The rule (pure)

    /// Which device the list asks for, or `nil` to leave the system alone.
    ///
    /// - The first entry of `priority` that is connected wins.
    /// - With the lid shut, the built-in microphone is under it. When `skipBuiltInWhenLidClosed` is
    ///   on it is passed over — but only if something else on the list is connected, because a
    ///   muffled microphone still beats none.
    public static func choose(
        priority: [String],
        connected: [MicrophoneDevice],
        lidClosed: Bool,
        skipBuiltInWhenLidClosed: Bool
    ) -> MicrophoneDevice? {
        let byUID = Dictionary(connected.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        let candidates = priority.compactMap { byUID[$0] }
        guard !candidates.isEmpty else { return nil }
        if lidClosed, skipBuiltInWhenLidClosed, let external = candidates.first(where: { !$0.isBuiltIn }) {
            return external
        }
        return candidates.first
    }

    // MARK: Reading

    /// Every device that has at least one input channel, in Core Audio's order.
    public static func inputDevices() -> [MicrophoneDevice] {
        deviceIDs().compactMap { id in
            guard inputChannelCount(id) > 0, let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            let name = string(id, kAudioObjectPropertyName) ?? uid
            let transport: UInt32 = value(id, kAudioDevicePropertyTransportType) ?? 0
            return MicrophoneDevice(uid: uid, name: name, isBuiltIn: transport == kAudioDeviceTransportTypeBuiltIn)
        }
    }

    /// The UID of the device the system records from now.
    public static func defaultInputUID() -> String? {
        guard let id = defaultDevice(kAudioHardwarePropertyDefaultInputDevice) else { return nil }
        return string(id, kAudioDevicePropertyDeviceUID)
    }

    /// Make `uid` the system's input device.
    ///
    /// - Returns: false when the device is not connected or Core Audio refused.
    @discardableResult
    public static func setDefaultInput(uid: String) -> Bool {
        guard let id = deviceIDs().first(where: { string($0, kAudioDevicePropertyDeviceUID) == uid }) else {
            return false
        }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = id
        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
            UInt32(MemoryLayout<AudioDeviceID>.size), &device
        )
        return status == noErr
    }

    /// Whether the laptop's lid is shut, or `nil` on a Mac with no lid.
    public static func lidIsClosed() -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let raw = IORegistryEntryCreateCFProperty(
            service, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0
        )?.takeRetainedValue() else { return nil }
        return raw as? Bool
    }

    // MARK: Plumbing

    static func deviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return status == noErr && id != 0 ? id : nil
    }

    private static func inputChannelCount(_ id: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func value<T: FixedWidthInteger>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> T? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var out: T = 0
        var size = UInt32(MemoryLayout<T>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &out)
        return status == noErr ? out : nil
    }
}

// MARK: - Keeping the priority

/// Applies the microphone-priority rule when the list changes, when a device comes or goes, and at
/// launch — never in the middle of a recording, where changing the input device rebuilds the audio
/// engine under the user's sentence (RECON, `AVAudioEngineConfigurationChange`).
@MainActor
public final class MicrophonePriorityKeeper {

    private let settings: Settings
    /// Asked before every change. The controller answers true while an utterance is in flight.
    private let isRecording: @MainActor () -> Bool
    private var listener: AudioObjectPropertyListenerBlock?
    private var pending = false

    public init(settings: Settings, isRecording: @escaping @MainActor () -> Bool) {
        self.settings = settings
        self.isRecording = isRecording
    }

    /// Start following device changes. Idempotent.
    public func start() {
        guard listener == nil else { apply(); return }
        var address = Self.devicesAddress
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.apply() }
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block
        )
        if status == noErr { listener = block }
        apply()
    }

    public func stop() {
        guard let listener else { return }
        var address = Self.devicesAddress
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, listener
        )
        self.listener = nil
    }

    /// Re-run the rule now. Called by the controller when a recording ends, to pick up a change
    /// that arrived while it could not be acted on.
    public func applyIfPending() {
        if pending { apply() }
    }

    /// Make the system's input device the one the list asks for, if it is not already.
    public func apply() {
        let priority = settings.microphonePriority
        guard !priority.isEmpty else { pending = false; return }
        guard !isRecording() else { pending = true; return }
        pending = false

        let wanted = MicrophoneCatalog.choose(
            priority: priority,
            connected: MicrophoneCatalog.inputDevices(),
            lidClosed: MicrophoneCatalog.lidIsClosed() ?? false,
            skipBuiltInWhenLidClosed: settings.skipBuiltInMicWhenLidClosed
        )
        guard let wanted, wanted.uid != MicrophoneCatalog.defaultInputUID() else { return }
        let changed = MicrophoneCatalog.setDefaultInput(uid: wanted.uid)
        // The device's name is the user's own hardware and is not private; its UID is not logged.
        Log.audio.notice("""
            microphone priority: input device \(changed ? "set to" : "could not be set to", privacy: .public) \
            \(wanted.name, privacy: .public)
            """)
    }

    private static var devicesAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}

// MARK: - Other audio

/// Lowers or mutes the Mac's output for the length of one recording, and puts it back.
///
/// Through Core Audio's public volume and mute properties on the default output device. Pausing the
/// player instead — what FluidVoice does — needs the private MediaRemote framework, which Edict
/// does not link. An output with no software volume (HDMI, some USB interfaces) is left alone.
///
/// ## Putting it back
///
/// Only what Edict changed, and only if nobody has changed it since: a user who turns the volume up
/// mid-recording keeps their volume. What was saved is also written to defaults before anything is
/// changed, so a crash between the two halves is repaired at the next launch rather than leaving
/// the Mac quiet for no visible reason.
@MainActor
public final class OutputQuieter {

    /// What the output was, and what Edict made it, so the restore can tell its own change from
    /// somebody else's.
    struct Saved: Codable, Equatable {
        var deviceUID: String
        var volume: Float?
        var muted: Bool?
        var setVolume: Float?
        var setMuted: Bool?
    }

    static let storageKey = "edict.outputRestore"

    /// How far "lower" goes: to this fraction of where the volume was. Quiet enough not to bleed
    /// into the microphone from speakers, loud enough that a call is still audible.
    static let loweredFraction: Float = 0.2

    private let defaults: UserDefaults
    private let device: any OutputVolumeControlling
    private var saved: Saved?

    init(defaults: UserDefaults = .standard, device: any OutputVolumeControlling = CoreAudioOutput()) {
        self.defaults = defaults
        self.device = device
    }

    /// Repair a restore a crash interrupted. Call once at launch.
    public func recoverIfNeeded() {
        guard saved == nil,
              let data = defaults.data(forKey: Self.storageKey),
              let stale = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        saved = stale
        Log.audio.notice("restoring the output level a previous run left changed")
        restore()
    }

    /// Quiet the output. A second call while already quiet does nothing.
    public func quiet(_ mode: QuietAudioMode) {
        guard mode != .off, saved == nil, let uid = device.defaultOutputUID() else { return }
        var record = Saved(deviceUID: uid, volume: device.volume(), muted: device.isMuted())

        switch mode {
        case .off:
            return
        case .lower:
            guard let volume = record.volume else { return }   // no software volume on this output
            record.setVolume = volume * Self.loweredFraction
        case .mute:
            guard record.muted != nil else { return }
            record.setMuted = true
        }

        // Written before the change, not after: this is the copy that survives a crash.
        if let data = try? JSONEncoder().encode(record) { defaults.set(data, forKey: Self.storageKey) }
        saved = record
        if let target = record.setVolume { device.setVolume(target) }
        if let target = record.setMuted { device.setMuted(target) }
    }

    /// Put back what `quiet` changed.
    public func restore() {
        guard let record = saved else { return }
        saved = nil
        defaults.removeObject(forKey: Self.storageKey)
        // A different output device now: the headphones were unplugged mid-recording. What was
        // saved belongs to a device that is no longer the output, and applying it to this one
        // would set an unrelated speaker to an unrelated level.
        guard device.defaultOutputUID() == record.deviceUID else { return }

        if let was = record.volume, let set = record.setVolume,
           Self.isUnchanged(device.volume(), from: set) {
            device.setVolume(was)
        }
        if let was = record.muted, let set = record.setMuted, device.isMuted() == set {
            device.setMuted(was)
        }
    }

    /// Volume scalars come back from the device quantised to its own steps, so "unchanged" has to
    /// allow for that. A sixteenth is one press of a volume key.
    static func isUnchanged(_ now: Float?, from set: Float) -> Bool {
        guard let now else { return false }
        return abs(now - set) < 1.0 / 32.0
    }
}

/// The handful of output-device calls `OutputQuieter` needs, as a seam: a test that drove the real
/// one would be turning the volume of the machine it runs on up and down.
protocol OutputVolumeControlling: Sendable {
    func defaultOutputUID() -> String?
    func volume() -> Float?
    func setVolume(_ value: Float)
    func isMuted() -> Bool?
    func setMuted(_ muted: Bool)
}

struct CoreAudioOutput: OutputVolumeControlling {

    func defaultOutputUID() -> String? {
        guard let id = MicrophoneCatalog.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) else { return nil }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    /// The elements to try, in order: the main element, then the left and right channels. Most
    /// built-in and Bluetooth outputs answer on the main element; some USB devices only per channel.
    private static let elements: [AudioObjectPropertyElement] = [kAudioObjectPropertyElementMain, 1, 2]

    private func address(_ selector: AudioObjectPropertySelector, _ element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
    }

    func volume() -> Float? {
        guard let id = MicrophoneCatalog.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) else { return nil }
        for element in Self.elements {
            var address = address(kAudioDevicePropertyVolumeScalar, element)
            guard AudioObjectHasProperty(id, &address) else { continue }
            var value = Float32(0)
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr { return value }
        }
        return nil
    }

    func setVolume(_ value: Float) {
        guard let id = MicrophoneCatalog.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) else { return }
        var wrote = false
        for element in Self.elements {
            var address = address(kAudioDevicePropertyVolumeScalar, element)
            var settable: DarwinBoolean = false
            guard AudioObjectHasProperty(id, &address),
                  AudioObjectIsPropertySettable(id, &address, &settable) == noErr, settable.boolValue else { continue }
            var scalar = Float32(min(max(value, 0), 1))
            if AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &scalar) == noErr {
                wrote = true
                // The main element sets every channel. Without one, both channels need writing.
                if element == kAudioObjectPropertyElementMain { return }
            }
        }
        if !wrote { Log.audio.debug("the output device has no settable volume") }
    }

    func isMuted() -> Bool? {
        guard let id = MicrophoneCatalog.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) else { return nil }
        var address = address(kAudioDevicePropertyMute, kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(id, &address) else { return nil }
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    func setMuted(_ muted: Bool) {
        guard let id = MicrophoneCatalog.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) else { return }
        var address = address(kAudioDevicePropertyMute, kAudioObjectPropertyElementMain)
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(id, &address),
              AudioObjectIsPropertySettable(id, &address, &settable) == noErr, settable.boolValue else { return }
        var value: UInt32 = muted ? 1 : 0
        _ = AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }
}
