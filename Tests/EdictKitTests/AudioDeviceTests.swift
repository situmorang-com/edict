import Foundation
import Synchronization
import Testing
@testable import EdictKit

/// Whether the microphone is delivering audio — the three numbers, and what they add up to.
@Suite("Microphone health")
struct MicrophoneHealthTests {

    @Test("No buffer yet is normal for a moment, and a fault after a second")
    func noBuffers() {
        #expect(MicrophoneHealth.assess(tapBuffers: 0, maxPeakDBFS: -140, elapsed: 0.05) == .opening)
        #expect(MicrophoneHealth.assess(tapBuffers: 0, maxPeakDBFS: -140, elapsed: 0.40) == .opening,
                "a tap period can be 400 ms; nothing is wrong yet")
        #expect(MicrophoneHealth.assess(tapBuffers: 0, maxPeakDBFS: -140, elapsed: 1.0) == .noAudio)
    }

    @Test("The first buffer makes it live, however quiet the room")
    func live() {
        #expect(MicrophoneHealth.assess(tapBuffers: 1, maxPeakDBFS: -140, elapsed: 0.2) == .live,
                "one silent buffer before the first word is not a fault")
        // RECON's quietest measured room, well after the silence deadline.
        #expect(MicrophoneHealth.assess(tapBuffers: 40, maxPeakDBFS: -61, elapsed: 4.0) == .live)
        #expect(MicrophoneHealth.assess(tapBuffers: 40, maxPeakDBFS: -15, elapsed: 4.0) == .live)
    }

    @Test("Nothing but zeros for a second and a half is a microphone sending silence")
    func silent() {
        #expect(MicrophoneHealth.assess(tapBuffers: 12, maxPeakDBFS: -140, elapsed: 1.5) == .silent)
        #expect(MicrophoneHealth.assess(tapBuffers: 12, maxPeakDBFS: -91, elapsed: 3.0) == .silent)
        #expect(MicrophoneHealth.assess(tapBuffers: 12, maxPeakDBFS: -89, elapsed: 3.0) == .live)
    }

    @Test("Only the two faults have something to say")
    func warnings() {
        #expect(MicrophoneHealth.opening.warning == nil)
        #expect(MicrophoneHealth.live.warning == nil)
        #expect(MicrophoneHealth.noAudio.warning?.isEmpty == false)
        #expect(MicrophoneHealth.silent.warning?.isEmpty == false)
    }

    @Test("A fresh utterance starts with no peak at all")
    func statsStartSilent() {
        #expect(CaptureStats().maxPeakDBFS == -140)
    }
}

/// Which microphone the priority list asks for.
@Suite("Microphone priority")
struct MicrophonePriorityTests {

    private let builtIn = MicrophoneDevice(uid: "builtin", name: "MacBook Pro Microphone", isBuiltIn: true)
    private let desk = MicrophoneDevice(uid: "desk", name: "Desk Microphone", isBuiltIn: false)
    private let buds = MicrophoneDevice(uid: "buds", name: "Earphones", isBuiltIn: false)

    private func choose(_ priority: [String], _ connected: [MicrophoneDevice],
                        lidClosed: Bool = false, skip: Bool = true) -> String? {
        MicrophoneCatalog.choose(
            priority: priority, connected: connected, lidClosed: lidClosed, skipBuiltInWhenLidClosed: skip
        )?.uid
    }

    @Test("An empty list leaves the system alone")
    func empty() {
        #expect(choose([], [builtIn, desk]) == nil)
    }

    @Test("The first connected entry wins, and an unplugged one is passed over")
    func firstConnected() {
        #expect(choose(["desk", "builtin"], [builtIn, desk, buds]) == "desk")
        #expect(choose(["desk", "builtin"], [builtIn, buds]) == "builtin")
    }

    @Test("A device that is not on the list never takes over")
    func unlisted() {
        // The earphones connect; they are not on the list; the built-in microphone stays.
        #expect(choose(["builtin"], [builtIn, buds]) == "builtin")
        #expect(choose(["desk"], [builtIn, buds]) == nil, "nothing listed is connected: do nothing")
    }

    @Test("With the lid shut the built-in microphone is passed over for anything else listed")
    func lidClosed() {
        #expect(choose(["builtin", "desk"], [builtIn, desk], lidClosed: true) == "desk")
        #expect(choose(["builtin", "desk"], [builtIn, desk], lidClosed: false) == "builtin")
        #expect(choose(["builtin", "desk"], [builtIn, desk], lidClosed: true, skip: false) == "builtin")
    }

    @Test("With the lid shut and nothing else listed, a muffled microphone still beats none")
    func lidClosedNoAlternative() {
        #expect(choose(["builtin", "desk"], [builtIn], lidClosed: true) == "builtin")
    }

    @Test("Reading the real device list is safe")
    func readsWithoutIncident() {
        // Read-only. No assertion on what is plugged into the machine running the tests.
        let devices = MicrophoneCatalog.inputDevices()
        for device in devices { #expect(!device.uid.isEmpty) }
        _ = MicrophoneCatalog.defaultInputUID()
        _ = MicrophoneCatalog.lidIsClosed()
    }
}

/// Lowering other audio for a recording, and putting it back.
///
/// Against a fake output device throughout: the real one is the volume of the machine running the
/// tests.
@MainActor
@Suite("Other audio while recording")
struct OutputQuieterTests {

    final class FakeOutput: OutputVolumeControlling {
        struct State { var uid: String? = "speakers"; var volume: Float? = 0.8; var muted: Bool? = false }
        let state = Mutex(State())
        func defaultOutputUID() -> String? { state.withLock { $0.uid } }
        func volume() -> Float? { state.withLock { $0.volume } }
        func setVolume(_ value: Float) { state.withLock { $0.volume = value } }
        func isMuted() -> Bool? { state.withLock { $0.muted } }
        func setMuted(_ muted: Bool) { state.withLock { $0.muted = muted } }
    }

    @Test("Off does nothing and stores nothing")
    func off() {
        let defaults = EphemeralDefaults()
        let output = FakeOutput()
        let quieter = OutputQuieter(defaults: defaults, device: output)
        quieter.quiet(.off)
        #expect(output.volume() == 0.8)
        #expect(defaults.object(forKey: OutputQuieter.storageKey) == nil)
    }

    @Test("Lower takes the volume down for the recording and puts it back after")
    func lower() {
        let defaults = EphemeralDefaults()
        let output = FakeOutput()
        let quieter = OutputQuieter(defaults: defaults, device: output)
        quieter.quiet(.lower)
        #expect(abs((output.volume() ?? 0) - 0.8 * OutputQuieter.loweredFraction) < 0.0001)
        #expect(defaults.object(forKey: OutputQuieter.storageKey) != nil, "what was saved must survive a crash")
        quieter.restore()
        #expect(output.volume() == 0.8)
        #expect(defaults.object(forKey: OutputQuieter.storageKey) == nil)
    }

    @Test("Mute mutes and unmutes, and leaves the volume alone")
    func mute() {
        let output = FakeOutput()
        let quieter = OutputQuieter(defaults: EphemeralDefaults(), device: output)
        quieter.quiet(.mute)
        #expect(output.isMuted() == true)
        #expect(output.volume() == 0.8)
        quieter.restore()
        #expect(output.isMuted() == false)
    }

    @Test("An output that was already muted is not unmuted afterwards")
    func alreadyMuted() {
        let output = FakeOutput()
        output.setMuted(true)
        let quieter = OutputQuieter(defaults: EphemeralDefaults(), device: output)
        quieter.quiet(.mute)
        quieter.restore()
        #expect(output.isMuted() == true)
    }

    @Test("A volume the user changed during the recording is theirs to keep")
    func userChangedIt() {
        let output = FakeOutput()
        let quieter = OutputQuieter(defaults: EphemeralDefaults(), device: output)
        quieter.quiet(.lower)
        output.setVolume(0.5)                 // the user turns it up mid-recording
        quieter.restore()
        #expect(output.volume() == 0.5)
    }

    @Test("A different output device at the end is left alone")
    func deviceChanged() {
        let output = FakeOutput()
        let quieter = OutputQuieter(defaults: EphemeralDefaults(), device: output)
        quieter.quiet(.lower)
        output.state.withLock { $0.uid = "headphones"; $0.volume = 0.3 }
        quieter.restore()
        #expect(output.volume() == 0.3, "the saved level belongs to a device that is no longer the output")
    }

    @Test("An output with no software volume is not touched")
    func noVolume() {
        let defaults = EphemeralDefaults()
        let output = FakeOutput()
        output.state.withLock { $0.volume = nil }
        let quieter = OutputQuieter(defaults: defaults, device: output)
        quieter.quiet(.lower)
        #expect(defaults.object(forKey: OutputQuieter.storageKey) == nil)
    }

    @Test("Two quiets in a row save the original level, not the lowered one")
    func idempotent() {
        let output = FakeOutput()
        let quieter = OutputQuieter(defaults: EphemeralDefaults(), device: output)
        quieter.quiet(.lower)
        quieter.quiet(.lower)
        quieter.restore()
        #expect(output.volume() == 0.8)
    }

    @Test("A level left lowered by a crash is put back at the next launch")
    func recoversAfterACrash() {
        let defaults = EphemeralDefaults()
        let output = FakeOutput()
        OutputQuieter(defaults: defaults, device: output).quiet(.lower)   // and then the process dies
        #expect((output.volume() ?? 1) < 0.2)

        let next = OutputQuieter(defaults: defaults, device: output)
        next.recoverIfNeeded()
        #expect(output.volume() == 0.8)
        #expect(defaults.object(forKey: OutputQuieter.storageKey) == nil)
        next.recoverIfNeeded()                 // nothing left to do
        #expect(output.volume() == 0.8)
    }

    @Test("Unchanged allows for the device's own volume steps")
    func tolerance() {
        #expect(OutputQuieter.isUnchanged(0.16, from: 0.16))
        #expect(OutputQuieter.isUnchanged(0.17, from: 0.16))
        #expect(!OutputQuieter.isUnchanged(0.5, from: 0.16))
        #expect(!OutputQuieter.isUnchanged(nil, from: 0.16))
    }
}
