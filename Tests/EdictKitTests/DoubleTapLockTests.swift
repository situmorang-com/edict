import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import EdictKit

/// Two taps of the dictation key lock a recording on; one more press stops it.
///
/// Driven through `HotkeyMonitor.HoldHarness`, which calls the production `beginHold`, `endHold`
/// and `timerFired` — the methods the event tap and its run-loop timer call — against a clock the
/// test owns. No tap, no permission and no finger, which is also the limit of what these prove:
/// that the state machine is right, not that a real double tap on a real keyboard lands inside the
/// windows chosen for it.
@Suite("Double-tap lock")
struct DoubleTapLockTests {

    static let rightOptionAlone: UInt64 = 0x0008_0140
    static let rightOptionAndShift: UInt64 = 0x0008_0142 | UInt64(CGEventFlags.maskShift.rawValue)
    static let shiftAlone: UInt64 = UInt64(CGEventFlags.maskShift.rawValue) | 0x0000_0002
    static let nothingHeld: UInt64 = 0x0000_0100

    /// A clock the test advances by hand.
    final class Clock: Sendable {
        private let now = Mutex<CFAbsoluteTime>(1_000)
        func read() -> CFAbsoluteTime { now.withLock { $0 } }
        func advance(_ seconds: TimeInterval) { now.withLock { $0 += seconds } }
    }

    private static func monitor(_ clock: Clock, window: TimeInterval = 0.40) -> HotkeyMonitor {
        HotkeyMonitor(armDelay: 0.12, alternateWindow: window, pollFlags: { 0 }, clock: { clock.read() })
    }

    /// Run a timeline and return everything it put on both streams.
    private static func run(
        _ monitor: HotkeyMonitor,
        expecting count: Int,
        timeline: () -> Void
    ) async -> (events: [HotkeyEvent], gestures: [HotkeyGesture]) {
        let events = Mutex<[HotkeyEvent]>([])
        let gestures = Mutex<[HotkeyGesture]>([])
        let eventTask = Task {
            for await event in monitor.events { events.withLock { $0.append(event) } }
        }
        let gestureTask = Task {
            for await gesture in monitor.gestures { gestures.withLock { $0.append(gesture) } }
        }
        timeline()
        let deadline = ContinuousClock.now + .seconds(2)
        while events.withLock({ $0.count < count }), ContinuousClock.now < deadline {
            await Task.yield()
        }
        // A few more turns, so "exactly these" would still see a spurious extra.
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(20))
        eventTask.cancel()
        gestureTask.cancel()
        return (events.withLock { $0 }, gestures.withLock { $0 })
    }

    // MARK: Off is off

    @Test("With locking off, a short hold releases at once, as it always did")
    func offChangesNothing() async {
        let clock = Clock()
        let monitor = Self.monitor(clock)
        let hold = monitor.holdHarness
        let result = await Self.run(monitor, expecting: 3) {
            hold.bind(.rightOption, alternate: .shift, lock: false)
            hold.flagsChanged(to: Self.rightOptionAlone)
            hold.keyDown()
            clock.advance(0.12); hold.deadline()
            clock.advance(0.05); hold.keyUp()          // 170 ms: a tap by any measure
            clock.advance(0.10); hold.keyDown()        // and a second one
            clock.advance(0.05); hold.keyUp()          // too short to arm
        }
        #expect(result.events == [.pressed(alternate: false), .alternateSettled(alternate: false), .released])
        #expect(result.gestures.isEmpty)
        #expect(!hold.isLocked)
    }

    // MARK: Two quick taps

    @Test("Two taps too short to arm start a recording that no key holds, and a third press ends it")
    func twoQuickTaps() async {
        let clock = Clock()
        let monitor = Self.monitor(clock)
        let hold = monitor.holdHarness
        let result = await Self.run(monitor, expecting: 3) {
            hold.bind(.rightOption, alternate: .shift, lock: true)
            hold.flagsChanged(to: Self.rightOptionAlone)
            hold.keyDown()
            clock.advance(0.08); hold.keyUp()          // first tap, never armed
            clock.advance(0.10); hold.keyDown()        // second tap: recording starts here
            #expect(hold.isLocked)
            clock.advance(0.08); hold.keyUp()          // its release is not a release
            #expect(hold.isLocked)
            clock.advance(5.00); hold.keyDown()        // the stop press
            #expect(!hold.isLocked)
            clock.advance(0.08); hold.keyUp()
        }
        #expect(result.events == [.pressed(alternate: false), .alternateSettled(alternate: false), .released])
        #expect(result.gestures == [.recordingLocked])
    }

    @Test("A first tap long enough to open the microphone keeps that recording, locked")
    func firstTapArmed() async {
        let clock = Clock()
        let monitor = Self.monitor(clock)
        let hold = monitor.holdHarness
        let result = await Self.run(monitor, expecting: 3) {
            hold.bind(.rightOption, alternate: .shift, lock: true)
            hold.flagsChanged(to: Self.rightOptionAlone)
            hold.keyDown()
            clock.advance(0.12); hold.deadline()       // armed: .pressed, microphone open
            clock.advance(0.06); hold.keyUp()          // 180 ms — its .released is held back
            #expect(hold.isDeferring)
            clock.advance(0.10); hold.keyDown()        // second tap
            #expect(hold.isLocked)
            #expect(!hold.isDeferring)
            clock.advance(0.07); hold.keyUp()
            clock.advance(8.00); hold.keyDown()        // stop
            clock.advance(0.07); hold.keyUp()
        }
        // One recording, not two: a single .pressed and a single .released around the whole thing.
        #expect(result.events == [.pressed(alternate: false), .alternateSettled(alternate: false), .released])
        #expect(result.gestures == [.recordingLocked])
    }

    @Test("A single short hold with no second tap is released when the wait runs out")
    func noSecondTap() async {
        let clock = Clock()
        let monitor = Self.monitor(clock)
        let hold = monitor.holdHarness
        let result = await Self.run(monitor, expecting: 3) {
            hold.bind(.rightOption, alternate: .shift, lock: true)
            hold.flagsChanged(to: Self.rightOptionAlone)
            hold.keyDown()
            clock.advance(0.12); hold.deadline()
            clock.advance(0.06); hold.keyUp()
            #expect(hold.isDeferring)
            clock.advance(HotkeyMonitor.doubleTapGap); hold.deadline()   // the timer, with nobody tapping
            #expect(!hold.isDeferring)
        }
        #expect(result.events == [.pressed(alternate: false), .alternateSettled(alternate: false), .released])
        #expect(result.gestures.isEmpty)
    }

    // MARK: Not a double tap

    @Test("A second press after the gap is an ordinary hold")
    func tooSlow() async {
        let clock = Clock()
        let monitor = Self.monitor(clock)
        let hold = monitor.holdHarness
        let result = await Self.run(monitor, expecting: 0) {
            hold.bind(.rightOption, alternate: .shift, lock: true)
            hold.keyDown()
            clock.advance(0.08); hold.keyUp()
            clock.advance(HotkeyMonitor.doubleTapGap + 0.05); hold.keyDown()
            #expect(!hold.isLocked)
            clock.advance(0.05); hold.keyUp()          // too short to arm: nothing at all
        }
        #expect(result.events.isEmpty)
        #expect(result.gestures.isEmpty)
    }

    @Test("Another key between the taps means somebody is typing, not double-tapping")
    func keyInBetween() async {
        let clock = Clock()
        let monitor = Self.monitor(clock)
        let hold = monitor.holdHarness
        let result = await Self.run(monitor, expecting: 0) {
            hold.bind(.rightOption, alternate: .shift, lock: true)
            hold.keyDown()
            clock.advance(0.08); hold.keyUp()
            clock.advance(0.05); hold.otherKeyDown()   // AltGr, then a letter
            clock.advance(0.05); hold.keyDown()
            #expect(!hold.isLocked)
            clock.advance(0.05); hold.keyUp()
        }
        #expect(result.events.isEmpty)
    }

    @Test("A hold longer than a tap is released straight away, with locking on")
    func realHoldIsNotDeferred() async {
        let clock = Clock()
        let monitor = Self.monitor(clock)
        let hold = monitor.holdHarness
        let result = await Self.run(monitor, expecting: 3) {
            hold.bind(.rightOption, alternate: .shift, lock: true)
            hold.flagsChanged(to: Self.rightOptionAlone)
            hold.keyDown()
            clock.advance(0.12); hold.deadline()
            clock.advance(0.28); hold.deadline()       // window closes at 400 ms
            clock.advance(1.50); hold.keyUp()
            #expect(!hold.isDeferring)
        }
        #expect(result.events == [.pressed(alternate: false), .alternateSettled(alternate: false), .released])
    }

    // MARK: Language

    @Test("Shift held at the second tap picks the second language")
    func shiftAtTheSecondTap() async {
        let clock = Clock()
        let monitor = Self.monitor(clock)
        let hold = monitor.holdHarness
        let result = await Self.run(monitor, expecting: 3) {
            hold.bind(.rightOption, alternate: .shift, lock: true)
            hold.flagsChanged(to: Self.rightOptionAlone)
            hold.keyDown()
            clock.advance(0.08); hold.keyUp()
            hold.flagsChanged(to: Self.shiftAlone)             // ⇧ goes down between the taps
            clock.advance(0.10)
            hold.flagsChanged(to: Self.rightOptionAndShift)
            hold.keyDown()
            clock.advance(0.08)
            hold.flagsChanged(to: Self.shiftAlone)
            hold.keyUp()                                       // still held as the tap comes up
            hold.flagsChanged(to: Self.nothingHeld)
            clock.advance(4.00); hold.keyDown()
            clock.advance(0.08); hold.keyUp()
        }
        #expect(result.events == [.pressed(alternate: true), .alternateSettled(alternate: true), .released])
    }

    @Test("Shift arriving with the second tap still counts when the first tap had armed")
    func shiftAfterAnArmedFirstTap() async {
        let clock = Clock()
        let monitor = Self.monitor(clock)
        let hold = monitor.holdHarness
        let result = await Self.run(monitor, expecting: 3) {
            hold.bind(.rightOption, alternate: .shift, lock: true)
            hold.flagsChanged(to: Self.rightOptionAlone)
            hold.keyDown()
            clock.advance(0.12); hold.deadline()               // provisional: primary
            clock.advance(0.06); hold.keyUp()                  // not settled here
            clock.advance(0.08)
            hold.flagsChanged(to: Self.rightOptionAndShift)
            hold.keyDown()
            clock.advance(0.28); hold.deadline()               // the lock's own window closes
            hold.keyUp()
            clock.advance(3.00); hold.keyDown()
        }
        #expect(result.events == [.pressed(alternate: false), .alternateSettled(alternate: true), .released])
    }

    @Test("With no language window, a lock settles in the same step as it starts")
    func collapsedWindow() async {
        let clock = Clock()
        let monitor = Self.monitor(clock, window: 0.12)
        let hold = monitor.holdHarness
        let result = await Self.run(monitor, expecting: 2) {
            hold.bind(.rightOption, alternate: .shift, lock: true)
            hold.keyDown()
            clock.advance(0.08); hold.keyUp()
            clock.advance(0.10); hold.keyDown()
        }
        #expect(result.events == [.pressed(alternate: false), .alternateSettled(alternate: false)])
    }

    // MARK: Ending by another route

    @Test("A dead tap ends a locked recording exactly once")
    func tapDiesWhileLocked() async {
        let clock = Clock()
        let monitor = Self.monitor(clock)
        let hold = monitor.holdHarness
        let result = await Self.run(monitor, expecting: 3) {
            hold.bind(.rightOption, alternate: .shift, lock: true)
            hold.keyDown()
            clock.advance(0.08); hold.keyUp()
            clock.advance(0.10); hold.keyDown()
            clock.advance(0.08); hold.keyUp()
            clock.advance(2.00); hold.endDetached()
            hold.endDetached()                                  // idempotent
            #expect(!hold.isLocked)
        }
        #expect(result.events == [.pressed(alternate: false), .alternateSettled(alternate: false), .released])
    }

    @Test("A dead tap also pays the release a short hold was owed")
    func tapDiesWhileDeferring() async {
        let clock = Clock()
        let monitor = Self.monitor(clock)
        let hold = monitor.holdHarness
        let result = await Self.run(monitor, expecting: 3) {
            hold.bind(.rightOption, alternate: .shift, lock: true)
            hold.keyDown()
            clock.advance(0.12); hold.deadline()
            clock.advance(0.05); hold.keyUp()
            hold.endDetached()
            clock.advance(HotkeyMonitor.doubleTapGap); hold.deadline()   // the stale timer does nothing
        }
        #expect(result.events == [.pressed(alternate: false), .alternateSettled(alternate: false), .released])
    }

    @Test("A recording the consumer ended is forgotten without a second release")
    func consumerEndsIt() async {
        let clock = Clock()
        let monitor = Self.monitor(clock)
        let hold = monitor.holdHarness
        let result = await Self.run(monitor, expecting: 2) {
            hold.bind(.rightOption, alternate: .shift, lock: true)
            hold.keyDown()
            clock.advance(0.08); hold.keyUp()
            clock.advance(0.10); hold.keyDown()
            clock.advance(0.08); hold.keyUp()
            monitor.releaseLock()                               // Stop button, Escape, the ceiling
            #expect(!hold.isLocked)
            // The next press is an ordinary hold, not a "stop" spent on nothing.
            clock.advance(1.00); hold.keyDown()
            clock.advance(0.05); hold.keyUp()
        }
        #expect(result.events == [.pressed(alternate: false), .alternateSettled(alternate: false)])
    }

    @Test("Switching locking off ends a locked recording")
    func switchedOffWhileLocked() async {
        let clock = Clock()
        let monitor = Self.monitor(clock)
        let hold = monitor.holdHarness
        let result = await Self.run(monitor, expecting: 3) {
            hold.bind(.rightOption, alternate: .shift, lock: true)
            hold.keyDown()
            clock.advance(0.08); hold.keyUp()
            clock.advance(0.10); hold.keyDown()
            clock.advance(0.08); hold.keyUp()
            monitor.update(key: .rightOption, alternate: .shift, refine: nil, lock: false)
        }
        #expect(result.events == [.pressed(alternate: false), .alternateSettled(alternate: false), .released])
        #expect(!hold.isLocked)
    }

    @Test("The windows are the ones written down")
    func constants() {
        #expect(HotkeyMonitor.tapMax == 0.25)
        #expect(HotkeyMonitor.doubleTapGap == 0.30)
    }
}

/// The chords Edict registers system-wide.
@MainActor
@Suite("Global shortcuts")
struct GlobalShortcutTests {

    @Test("Every chord carries Control and Option, so none types a character")
    func modifiers() {
        for chord in GlobalChord.allCases {
            #expect(chord.carbonModifiers & GlobalChord.Modifier.control != 0)
            #expect(chord.carbonModifiers & GlobalChord.Modifier.option != 0)
            #expect(chord.carbonModifiers & GlobalChord.Modifier.shift == 0)
            #expect(!chord.glyphs.isEmpty)
        }
    }

    @Test("No two actions can be given the same chord by default, and every default is offered")
    func defaultsAreDistinctAndOffered() {
        let defaults = [
            Settings.Default.pasteLastChord,
            Settings.Default.redoChord,
            GlobalChord.meetingChoices[0],
        ]
        #expect(Set(defaults).count == defaults.count)
        #expect(GlobalChord.pasteChoices.contains(Settings.Default.pasteLastChord))
        #expect(GlobalChord.redoChoices.contains(Settings.Default.redoChord))
        let all = GlobalChord.pasteChoices + GlobalChord.redoChoices + GlobalChord.meetingChoices
        #expect(Set(all).count == all.count, "a chord offered for two actions can be registered twice")
        #expect(Set(all) == Set(GlobalChord.allCases))
    }

    @Test("A pressed chord reaches the action it was registered for")
    func dispatch() {
        let shortcuts = GlobalShortcuts()
        var fired: [GlobalShortcuts.Action] = []
        shortcuts.onAction = { fired.append($0) }
        shortcuts.fire(rawAction: GlobalShortcuts.Action.pasteLast.rawValue)
        shortcuts.fire(rawAction: 99)                     // not one of ours
        shortcuts.fire(rawAction: GlobalShortcuts.Action.redoOtherLanguage.rawValue)
        #expect(fired == [.pasteLast, .redoOtherLanguage])
    }

    @Test("The new switches round-trip through defaults")
    func settingsRoundTrip() {
        let defaults = EphemeralDefaults()
        let settings = Settings(defaults: defaults)
        #expect(settings.doubleTapLock == Settings.Default.doubleTapLock)
        #expect(settings.effectiveDoubleTapLock)
        settings.pushToTalk = false
        #expect(!settings.effectiveDoubleTapLock, "press-to-toggle already stays on; a lock there means nothing")
        settings.pasteLastChord = .controlOptionP
        settings.escapeCancels = false
        settings.appAutoSend = ["com.example.chat"]
        settings.appLanguageChoices = ["com.example.chat": .secondary]
        settings.microphonePriority = ["uid-a", "uid-b"]
        settings.watchFolderPath = "/tmp/recordings"

        let reloaded = Settings(defaults: defaults)
        #expect(reloaded.pasteLastChord == .controlOptionP)
        #expect(reloaded.escapeCancels == false)
        #expect(reloaded.appAutoSend == ["com.example.chat"])
        #expect(reloaded.language(for: "com.example.chat") == .secondary)
        #expect(reloaded.language(for: "com.example.other") == .primary)
        #expect(reloaded.language(for: nil) == .primary)
        #expect(reloaded.microphonePriority == ["uid-a", "uid-b"])
        #expect(reloaded.watchFolderPath == "/tmp/recordings")

        reloaded.watchFolderPath = nil
        reloaded.resetToDefaults()
        let again = Settings(defaults: defaults)
        #expect(again.watchFolderPath == nil)
        #expect(again.pasteLastChord == Settings.Default.pasteLastChord)
        #expect(again.appAutoSend.isEmpty)
        #expect(again.appLanguageChoices.isEmpty)
    }
}
