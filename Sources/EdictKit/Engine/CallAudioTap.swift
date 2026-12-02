//
//  CallAudioTap.swift
//  The other half of a meeting: the call app's own sound, recorded with a Core Audio process tap.
//
//  WHY A PROCESS TAP AND NOT SCREENCAPTUREKIT
//
//  ScreenCaptureKit records audio only as a side of a *screen* capture, so it needs the Screen
//  Recording permission — the one that lets an app read every window — to hear a call. A Core
//  Audio process tap (macOS 14.2+) needs only "System Audio Recording Only"
//  (`NSAudioCaptureUsageDescription`), which is the smallest grant that does the job, and it can be
//  scoped to the call app's processes so music in another app never reaches the transcript.
//
//  THE OBJECT GRAPH, AND WHY CLEAN-UP IS THE WHOLE JOB
//
//      CATapDescription --AudioHardwareCreateProcessTap--> tap (AudioObjectID)
//      aggregate device { main sub-device: default output, taps: [tap] } --IOProc--> onBuffer
//
//  Three HAL objects live outside this process's memory: the tap, the private aggregate device that
//  carries it, and the IOProc registered on that device. None of them is released when the
//  process's Swift objects are. A private aggregate device leaked by a crash path stays until
//  `coreaudiod` restarts, so every failure part-way through `start` undoes exactly what had been
//  built, in reverse order, and `stop()` does the same for a running tap.
//
//  NOTHING HERE HAS RUN. No test and no probe starts a tap: it would record the user's real audio
//  and could raise a permission prompt on their screen. What is tested is pure — process matching,
//  the buffer copy, error text. See the report that came with this file.
//

import AVFoundation
import CoreAudio
import Foundation
import Synchronization

/// Records another app's sound — or everything the Mac plays except Edict's own — through a Core
/// Audio process tap.
///
/// `@unchecked Sendable`: the HAL object IDs are guarded by `lock`, the IOProc only reads the
/// immutable-after-start `format` and the caller's `@Sendable` closure, and `start`/`stop` are
/// expected from one owner (`MeetingRecorder`, an actor).
public final class CallAudioTap: @unchecked Sendable {

    /// Whose sound to record.
    public enum Source: Sendable, Hashable {
        /// Only processes whose bundle identifier starts with one of these. Call apps play audio
        /// from helper processes whose ids *extend* the main one (`com.microsoft.teams2.helper`…),
        /// which is why this is a prefix and not an identity match.
        case processes(bundleIDPrefixes: [String])
        /// Everything the Mac plays, except Edict itself.
        case allSystemAudio
    }

    public enum TapError: Error, LocalizedError, Sendable, Hashable {
        /// None of the running processes that have touched Core Audio matches the prefixes.
        case noMatchingProcess
        /// The user has not allowed Edict to record system audio.
        case notPermitted
        /// A Core Audio call failed. The string names the call, for the log and the sentence.
        case coreAudio(String, OSStatus)

        public var errorDescription: String? {
            switch self {
            case .noMatchingProcess:
                "The call app has not opened its sound yet. Edict will start recording the call "
                    + "as soon as it does."
            case .notPermitted:
                "Edict is not allowed to record the call's sound. Turn on Edict under System Settings "
                    + "› Privacy & Security › Screen & System Audio Recording › System Audio Recording Only."
            case .coreAudio(let call, let status):
                "The call's sound could not be recorded (\(call) failed with \(CallAudioTap.describe(status)))."
            }
        }
    }

    public let source: Source

    /// The tap's own format, known once `start` has read `kAudioTapPropertyFormat`. Usually Float32
    /// stereo at the output device's rate (48 kHz), but read rather than assumed — the same lesson
    /// as the microphone's device-dependent format (RECON, microphone §18).
    public var format: AVAudioFormat? { lock.withLock { state.format } }

    /// The aggregate device's nominal sample rate — the clock the IOProc actually runs at. Read once
    /// the aggregate exists. See `deliveredFormat(tap:deviceRate:)`.
    public var deviceSampleRate: Double? { lock.withLock { state.deviceRate } }

    /// The HAL objects this tap owns. `kAudioObjectUnknown` (0) means "not created".
    private struct HALObjects {
        var tap = AudioObjectID(kAudioObjectUnknown)
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        var ioProc: AudioDeviceIOProcID?
        var format: AVAudioFormat?
        var deviceRate: Double?
        var running = false
    }

    private let lock = NSLock()
    private var state = HALObjects()
    /// The IOProc's queue. A queue rather than `nil`: with `nil` the block runs on the HAL's
    /// real-time I/O thread, where even the one allocation the copy needs is a priority inversion
    /// waiting to happen. The HAL still dispatches *synchronously* onto this queue, so the block
    /// must stay short — copy, hand on, return.
    private let ioQueue = DispatchQueue(label: "com.edict.call-audio-tap", qos: .userInteractive)

    public init(source: Source) {
        self.source = source
    }

    deinit {
        // A tap dropped without `stop()` must not leave its aggregate device behind in coreaudiod.
        teardown(reason: "deinit")
    }

    // MARK: - Start and stop

    /// Starts the tap; buffers arrive on a Core Audio thread, in the tap's own format (usually
    /// Float32 stereo 48 kHz).
    ///
    /// Each buffer is a fresh copy this process owns — the IOProc's `AudioBufferList` is only valid
    /// for the duration of the callback.
    public func start(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        try start(onTimedBuffer: { buffer, _ in onBuffer(buffer) })
    }

    /// `start(onBuffer:)`, with the host time (`mach_absolute_time` ticks) of the buffer's first
    /// sample. `MeetingRecorder` uses it to place lines on the meeting's wall clock without the
    /// dispatch delay between the HAL and its own queue.
    public func start(onTimedBuffer: @escaping @Sendable (AVAudioPCMBuffer, UInt64) -> Void) throws {
        let alreadyRunning = lock.withLock { state.running }
        guard !alreadyRunning else { return }

        // Everything below is undone by `teardown` if any step throws: each step records what it
        // created in `state` before the next one can fail.
        do {
            let description = try makeDescription()
            try createTap(description)
            let streamFormat = try readTapFormat()
            try createAggregate(tapUID: description.uuid.uuidString)
            let deviceRate = readAggregateRate()
            // The IOProc runs on the aggregate's clock, not the tap's. Measured on the author's Mac
            // (RECON, "Call audio at half speed"): the tap reported 48 kHz while the aggregate ran
            // at the speakers' 96 kHz, so every second of call audio was labelled as two.
            let delivered = Self.deliveredFormat(tap: streamFormat, deviceRate: deviceRate)
            lock.withLock { state.deviceRate = deviceRate }
            try installIOProc(format: delivered, onTimedBuffer: onTimedBuffer)
            let aggregate = lock.withLock { state.aggregate }
            let proc = lock.withLock { state.ioProc }
            let started = AudioDeviceStart(aggregate, proc)
            guard started == noErr else { throw Self.mapped("AudioDeviceStart", started) }
            lock.withLock {
                state.running = true
                state.format = delivered
            }
            // Notice, not info: the rate is the one fact that decides whether the call track plays
            // at the right speed, and info lines are not kept.
            Log.audio.notice("""
                call tap started: \(delivered.channelCount, privacy: .public) ch \
                \(Int(delivered.sampleRate), privacy: .public) Hz \
                (tap says \(Int(streamFormat.sampleRate), privacy: .public)) \
                source=\(self.sourceKind, privacy: .public)
                """)
        } catch {
            teardown(reason: "start failed")
            throw error
        }
    }

    /// Stops the tap and destroys every Core Audio object it created. Safe to call more than once.
    public func stop() {
        teardown(reason: "stop")
    }

    // MARK: - The steps

    private var sourceKind: String {
        switch source {
        case .processes(let prefixes): "processes(\(prefixes.count) prefixes)"
        case .allSystemAudio: "all system audio"
        }
    }

    private func makeDescription() throws -> CATapDescription {
        let description: CATapDescription
        switch source {
        case .processes(let prefixes):
            let processes = try Self.audioProcesses()
            let ids = Self.matching(processes, prefixes: prefixes)
            guard !ids.isEmpty else { throw TapError.noMatchingProcess }
            Log.audio.info("call tap: \(ids.count, privacy: .public) of \(processes.count, privacy: .public) audio processes match")
            description = CATapDescription(stereoMixdownOfProcesses: ids)
            // A call app that restarts a helper mid-call (Teams does on a device change) would
            // otherwise drop out of the tap for the rest of the meeting. macOS 26: re-add tapped
            // processes by bundle id when they start again. Not observed — no tap has run here.
            description.isProcessRestoreEnabled = true
        case .allSystemAudio:
            // Edict's own process object exists only once Edict has touched the HAL — it has, by
            // the time a meeting starts its microphone, but an empty exclusion list is still a
            // correct answer when it has not.
            let own = Self.processObject(pid: ProcessInfo.processInfo.processIdentifier)
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: own.map { [$0] } ?? [])
        }
        description.name = "Edict call audio"
        description.uuid = UUID()
        // Private: visible only to this process, so no other app can open the stream Edict made.
        description.isPrivate = true
        // The user is on the call and has to keep hearing it.
        description.muteBehavior = .unmuted
        return description
    }

    private func createTap(_ description: CATapDescription) throws {
        var tap = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr, tap != kAudioObjectUnknown else {
            throw Self.mapped("AudioHardwareCreateProcessTap", status)
        }
        lock.withLock { state.tap = tap }
    }

    private func readTapFormat() throws -> AVAudioFormat {
        let tap = lock.withLock { state.tap }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var description = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &description)
        guard status == noErr else { throw Self.mapped("kAudioTapPropertyFormat", status) }
        guard let format = AVAudioFormat(streamDescription: &description),
              format.channelCount > 0, format.sampleRate > 0 else {
            // A zero-channel format would abort the process at the first AVAudioPCMBuffer (RECON,
            // "AVAudioPCMBuffer aborts the process on a zero-channel format").
            throw TapError.coreAudio("kAudioTapPropertyFormat (unusable format)", kAudioHardwareUnspecifiedError)
        }
        return format
    }

    /// The aggregate's nominal sample rate, or nil when it cannot be read.
    private func readAggregateRate() -> Double? {
        let aggregate = lock.withLock { state.aggregate }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(aggregate, &address, 0, nil, &size, &rate) == noErr, rate > 0 else { return nil }
        return rate
    }

    private func createAggregate(tapUID: String) throws {
        var description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Edict call audio",
            kAudioAggregateDeviceUIDKey: "com.edict.call-audio.\(UUID().uuidString)",
            // Private: not listed in Audio MIDI Setup or any other app's device menu, and gone
            // with this process even if `stop()` never runs.
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: true],
            ],
        ]
        // The default output device as the clock, which is how Apple's own sample wires a tap. A
        // Mac with no output device is not one a call is running on, but the tap alone is still a
        // valid aggregate, so its absence is not fatal.
        if let outputUID = Self.defaultOutputDeviceUID() {
            description[kAudioAggregateDeviceMainSubDeviceKey] = outputUID
            description[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: outputUID]]
        }
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregate)
        guard status == noErr, aggregate != kAudioObjectUnknown else {
            throw Self.mapped("AudioHardwareCreateAggregateDevice", status)
        }
        lock.withLock { state.aggregate = aggregate }
    }

    private func installIOProc(
        format: AVAudioFormat,
        onTimedBuffer: @escaping @Sendable (AVAudioPCMBuffer, UInt64) -> Void
    ) throws {
        let aggregate = lock.withLock { state.aggregate }
        var proc: AudioDeviceIOProcID?
        // The backstop for the rate: if frames arrive at a rate the format does not claim — the
        // output device changed rate mid-call, or the property read above was wrong — the buffers
        // from then on carry the measured rate instead. See `RateWatch`.
        let watch = Mutex(RateWatch(claimed: format.sampleRate))
        let current = Mutex(format)
        let status = AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, ioQueue) { _, input, inputTime, _, _ in
            let host = inputTime.pointee.mFlags.contains(.hostTimeValid)
                ? inputTime.pointee.mHostTime
                : mach_absolute_time()
            let using = current.withLock { $0 }
            // Copy and hand on — nothing else. The list is only valid until this block returns.
            guard let copy = CallAudioTap.copy(input, format: using) else { return }
            if let corrected = watch.withLock({ $0.observe(frames: Int(copy.frameLength), hostSeconds: CallAudioTap.seconds(host)) }),
               let next = AVAudioFormat(commonFormat: using.commonFormat, sampleRate: corrected,
                                        channels: using.channelCount, interleaved: using.isInterleaved) {
                current.withLock { $0 = next }
                Log.audio.error("""
                    call tap: frames arrive at \(Int(corrected), privacy: .public) Hz, not \
                    \(Int(using.sampleRate), privacy: .public); using the measured rate
                    """)
            }
            onTimedBuffer(copy, host)
        }
        guard status == noErr, let proc else { throw Self.mapped("AudioDeviceCreateIOProcIDWithBlock", status) }
        lock.withLock { state.ioProc = proc }
    }

    /// Undo whatever exists, newest first: IOProc, aggregate device, tap. Each is cleared from
    /// `state` before its destroy call so a second `teardown` (stop then deinit) is a no-op.
    private func teardown(reason: String) {
        let objects: HALObjects = lock.withLock {
            let taken = state
            state = HALObjects()
            return taken
        }
        var destroyed = 0
        if let proc = objects.ioProc, objects.aggregate != kAudioObjectUnknown {
            if objects.running { AudioDeviceStop(objects.aggregate, proc) }
            let status = AudioDeviceDestroyIOProcID(objects.aggregate, proc)
            if status != noErr { Log.audio.error("call tap: IOProc destroy failed \(Self.describe(status), privacy: .public)") }
            destroyed += 1
        }
        if objects.aggregate != kAudioObjectUnknown {
            let status = AudioHardwareDestroyAggregateDevice(objects.aggregate)
            if status != noErr { Log.audio.error("call tap: aggregate destroy failed \(Self.describe(status), privacy: .public)") }
            destroyed += 1
        }
        if objects.tap != kAudioObjectUnknown {
            let status = AudioHardwareDestroyProcessTap(objects.tap)
            if status != noErr { Log.audio.error("call tap: tap destroy failed \(Self.describe(status), privacy: .public)") }
            destroyed += 1
        }
        if destroyed > 0 {
            Log.audio.info("call tap torn down (\(reason, privacy: .public)): \(destroyed, privacy: .public) Core Audio objects destroyed")
        }
    }

    // MARK: - Pure pieces (tested)

    /// The format buffers actually arrive in: the tap's layout at the aggregate device's rate.
    static func deliveredFormat(tap: AVAudioFormat, deviceRate: Double?) -> AVAudioFormat {
        guard let deviceRate, deviceRate > 0, deviceRate != tap.sampleRate,
              let format = AVAudioFormat(commonFormat: tap.commonFormat, sampleRate: deviceRate,
                                         channels: tap.channelCount, interleaved: tap.isInterleaved)
        else { return tap }
        return format
    }

    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    static func seconds(_ host: UInt64) -> Double {
        Double(host) * Double(timebase.numer) / Double(timebase.denom) / 1e9
    }

    /// Frames per second of host time, against the rate the format claims.
    ///
    /// Measured over windows of `window` seconds. A rate more than 10 % away from the claim in two
    /// windows running is snapped to the nearest standard rate and returned once; the next window
    /// measures against that. Ten percent because drift compensation moves the rate by fractions of a percent, and a
    /// wrong label is off by a factor of two or more.
    struct RateWatch: Sendable {
        static let window: Double = 2.0
        static let standardRates: [Double] = [
            8_000, 11_025, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000, 88_200, 96_000, 176_400, 192_000,
        ]

        private(set) var claimed: Double
        private var start: Double?
        private var frames = 0
        /// A rate one window measured and the next has yet to confirm.
        private var candidate: Double?

        init(claimed: Double) { self.claimed = claimed }

        /// - Parameter hostSeconds: the host time of this buffer's first frame.
        /// - Returns: the corrected rate, when the claim was wrong.
        mutating func observe(frames count: Int, hostSeconds: Double) -> Double? {
            guard let begun = start else {
                start = hostSeconds
                frames = count
                return nil
            }
            let elapsed = hostSeconds - begun
            guard elapsed >= Self.window else {
                frames += count
                return nil
            }
            // `frames` are the frames before this buffer, which is what `elapsed` spans.
            let measured = Double(frames) / elapsed
            start = hostSeconds
            frames = count
            guard abs(measured / claimed - 1) > 0.10 else {
                candidate = nil
                return nil
            }
            let snapped = Self.standardRates.min { abs($0 - measured) < abs($1 - measured) } ?? measured
            guard snapped != claimed else {
                candidate = nil
                return nil
            }
            // Two windows running, not one. When a call ends the frames stop part-way through a
            // window, which measures as a lower rate: on 2026-12-02 one meeting was relabelled
            // 88 200 Hz for its last nine seconds and another 48 000 and back within two.
            guard candidate == snapped else {
                candidate = snapped
                return nil
            }
            candidate = nil
            claimed = snapped
            return snapped
        }
    }

    /// One Core Audio process object, as far as matching needs to know.
    struct AudioProcess: Sendable, Hashable {
        var objectID: AudioObjectID
        var pid: pid_t
        var bundleID: String?
    }

    /// The process objects whose bundle id starts with one of `prefixes`. A process with no bundle
    /// id (a command-line tool) never matches; an empty prefix is ignored rather than matching
    /// everything, because "every process" is `.allSystemAudio` and has to be asked for by name.
    static func matching(_ processes: [AudioProcess], prefixes: [String]) -> [AudioObjectID] {
        let usable = prefixes.filter { !$0.isEmpty }
        return processes.compactMap { process in
            guard let id = process.bundleID, usable.contains(where: { id.hasPrefix($0) }) else { return nil }
            return process.objectID
        }
    }

    /// Copy an IOProc's `AudioBufferList` into a fresh buffer this process owns.
    ///
    /// The frame count is derived from the first plane's byte size, and every plane is copied up
    /// to the smaller of the source's and the destination's sizes — a list whose shape disagrees
    /// with `format` is truncated, never overrun. Returns nil for an empty or mismatched list.
    static func copy(_ list: UnsafePointer<AudioBufferList>, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        let bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
        guard bytesPerFrame > 0, let first = source.first else { return nil }
        let frames = Int(first.mDataByteSize) / bytesPerFrame
        guard frames > 0,
              let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
            return nil
        }
        copy.frameLength = AVAudioFrameCount(frames)
        let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        guard destination.count == source.count else { return nil }
        for index in 0..<source.count {
            guard let from = source[index].mData, let to = destination[index].mData else { return nil }
            let bytes = min(Int(source[index].mDataByteSize), Int(destination[index].mDataByteSize))
            memcpy(to, from, bytes)
            destination[index].mDataByteSize = UInt32(bytes)
        }
        return copy
    }

    /// An OSStatus the way Core Audio writes them: a four-character code where it is one
    /// (`'nope'`), the number otherwise.
    static func describe(_ status: OSStatus) -> String {
        let value = UInt32(bitPattern: status)
        let bytes = [24, 16, 8, 0].map { UInt8((value >> UInt32($0)) & 0xFF) }
        if bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) {
            return "'\(String(decoding: bytes, as: UTF8.self))'"
        }
        return String(status)
    }

    /// Which failures mean "not allowed". **Not measured** — no tap has run here. The HAL has no
    /// public permission query for system-audio recording; these are the two status codes the HAL
    /// uses for "you may not": `'nope'` (illegal operation) and `'!hog'` (permissions error). If a
    /// denied tap turns out to create successfully and deliver silence instead, this mapping never
    /// fires and the board's live indicator is the only sign — see `MeetingRecorder`.
    static func isPermissionFailure(_ status: OSStatus) -> Bool {
        status == kAudioHardwareIllegalOperationError || status == kAudioDevicePermissionsError
    }

    static func mapped(_ call: String, _ status: OSStatus) -> TapError {
        isPermissionFailure(status) ? .notPermitted : .coreAudio(call, status)
    }

    // MARK: - HAL queries (read-only; no audio is touched)

    /// Every process the HAL knows about, with its pid and bundle id.
    static func audioProcesses() throws -> [AudioProcess] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size)
        guard status == noErr else { throw mapped("kAudioHardwarePropertyProcessObjectList size", status) }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        guard count > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: count)
        status = ids.withUnsafeMutableBytes { raw in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, raw.baseAddress!)
        }
        guard status == noErr else { throw mapped("kAudioHardwarePropertyProcessObjectList", status) }
        return ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size).map { id in
            AudioProcess(objectID: id, pid: processPID(id) ?? -1, bundleID: processBundleID(id))
        }
    }

    private static func processBundleID(_ object: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let value else { return nil }
        let string = value.takeRetainedValue() as String
        return string.isEmpty ? nil : string
    }

    private static func processPID(_ object: AudioObjectID) -> pid_t? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid: pid_t = -1
        var size = UInt32(MemoryLayout<pid_t>.size)
        let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &pid)
        return status == noErr ? pid : nil
    }

    /// The HAL's process object for a pid, or nil when that process has never touched Core Audio.
    static func processObject(pid: pid_t) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var qualifier = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address,
            UInt32(MemoryLayout<pid_t>.size), &qualifier, &size, &object
        )
        guard status == noErr, object != kAudioObjectUnknown else { return nil }
        return object
    }

    private static func defaultOutputDeviceUID() -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        address.mSelector = kAudioDevicePropertyDeviceUID
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &uid) { pointer in
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let uid else { return nil }
        return uid.takeRetainedValue() as String
    }
}
