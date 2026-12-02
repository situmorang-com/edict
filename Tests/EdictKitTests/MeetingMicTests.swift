import Foundation
import Testing
@testable import EdictKit

@Suite("Call mute labels")
struct CallMuteLabelTests {

    @Test("A control that offers to unmute means the user is muted", arguments: [
        "Unmute", "Unmute audio", "Unmute my audio", "Unmute mic", "Unmute (⌘+Shift+M)",
        "Turn on microphone (⌘ + d)", "Turn on microphone", "Aktifkan mikrofon (⌘ + d)",
        "Bunyikan", "Bunyikan audio",
    ])
    func muted(_ label: String) {
        #expect(CallMuteLabel.state(forLabel: label) == .muted)
    }

    @Test("A control that offers to mute means the user is live", arguments: [
        "Mute", "Mute audio", "Mute my audio", "Mute mic", "Mute (⌘+Shift+M)",
        "Turn off microphone (⌘ + d)", "Nonaktifkan mikrofon (⌘ + d)", "Bisukan",
    ])
    func live(_ label: String) {
        #expect(CallMuteLabel.state(forLabel: label) == .live)
    }

    @Test("Controls that mute something other than the user's microphone are ignored", arguments: [
        "Mute all", "Unmute all", "Mute notifications", "Mute chat", "Mute conversation",
        "Mute participant", "Unmute speaker", "Mute video", "Turn on camera", "Bisukan semua",
        "Mute group", "Microphone", "Settings", "", "Muted",
    ])
    func unrelated(_ label: String) {
        // "Muted" is a status word, not an action: read as a button it would invert the answer.
        #expect(CallMuteLabel.state(forLabel: label) == nil)
    }
}

@Suite("Recording the user in a meeting")
struct MeetingMicPolicyTests {

    @Test("Muted in the call app: not recorded")
    func mutedInCall() {
        let status = MeetingMicPolicy.status(app: "Zoom", call: .muted, mutedInEdict: false, recordWhenUnsure: true)
        #expect(status == .mutedInCall(app: "Zoom"))
        #expect(!status.isRecording)
    }

    @Test("Live in the call app: recorded")
    func live() {
        #expect(MeetingMicPolicy.status(app: "Zoom", call: .live, mutedInEdict: false, recordWhenUnsure: false) == .recording)
    }

    @Test("Unreadable mute state: recorded, and the board says so")
    func unsure() {
        let status = MeetingMicPolicy.status(app: "Teams", call: .unknown, mutedInEdict: false, recordWhenUnsure: false)
        #expect(status == .unsure(app: "Teams"))
        #expect(status.isRecording)
        #expect(status.sentence?.contains("recording you") == true)
        #expect(!MeetingMicStatus.mutedInCall(app: "Teams").isRecording && !MeetingMicStatus.mutedInEdict.isRecording)
        #expect(MeetingMicPolicy.status(app: "Teams", call: .unknown, mutedInEdict: false, recordWhenUnsure: true)
                == .recording)
    }

    @Test("MUTE ME wins over everything, including a live call")
    func edictMute() {
        #expect(MeetingMicPolicy.status(app: "Zoom", call: .live, mutedInEdict: true, recordWhenUnsure: true) == .mutedInEdict)
        #expect(MeetingMicPolicy.status(app: nil, call: .live, mutedInEdict: true, recordWhenUnsure: true) == .mutedInEdict)
    }

    @Test("A meeting with no call app has no mute to follow")
    func noApp() {
        #expect(MeetingMicPolicy.status(app: nil, call: .unknown, mutedInEdict: false, recordWhenUnsure: false) == .recording)
    }

    @Test("Every not-recording status says so in a sentence")
    func sentences() {
        let statuses: [MeetingMicStatus] = [.mutedInCall(app: "Zoom"), .mutedInEdict]
        for status in statuses {
            #expect(status.sentence?.contains("not recording you") == true)
        }
        #expect(MeetingMicStatus.recording.sentence == nil)
    }
}

@Suite("Microphone holding buffer")
struct MicHoldingBufferTests {

    @Test("Buffers are released only once they are a second old")
    func delay() {
        var hold = MicHoldingBuffer<Int>(delay: 1.0)
        #expect(hold.push(1, at: 0.0).isEmpty)
        #expect(hold.push(2, at: 0.4).isEmpty)
        #expect(hold.push(3, at: 1.0) == [1])
        #expect(hold.push(4, at: 1.5) == [2])
        #expect(hold.heldCount == 2)
    }

    @Test("A mute noticed half a second late discards what was said after it")
    func lateMute() {
        var hold = MicHoldingBuffer<Int>(delay: 1.0)
        var recorded: [Int] = []
        // Buffers every 0.1 s; the user mutes at 2.0 s, Edict notices at 2.5 s.
        for i in 0..<25 { recorded += hold.push(i, at: Double(i) / 10) }
        let dropped = hold.close()
        #expect(dropped == 10)
        // Nothing captured at or after 2.0 s (buffer 20) was recorded.
        #expect(recorded.allSatisfy { $0 < 20 })
        // While closed, nothing is kept and nothing comes out.
        #expect(hold.push(99, at: 3.0).isEmpty)
        #expect(hold.drain().isEmpty)
    }

    @Test("Reopening records again, after the delay")
    func reopen() {
        var hold = MicHoldingBuffer<Int>(delay: 1.0)
        hold.close()
        hold.open()
        #expect(hold.push(1, at: 10.0).isEmpty)
        #expect(hold.push(2, at: 11.0) == [1])
    }

    @Test("Drain at a pause hands over what is held only while open")
    func drain() {
        var hold = MicHoldingBuffer<Int>(delay: 1.0)
        _ = hold.push(1, at: 0)
        _ = hold.push(2, at: 0.2)
        #expect(hold.drain() == [1, 2])
        #expect(hold.heldCount == 0)
    }
}

@Suite("A microphone that delivers only silence")
struct MicSilenceWatchTests {

    @Test("Ten seconds of digital silence asks for the microphone to be reopened")
    func silenceRestarts() {
        var watch = MicSilenceWatch(openedAt: 0)
        for second in stride(from: 0.0, through: 9.5, by: 0.1) {
            _ = watch.heard(peak: 0, at: second)
            let r1 = watch.shouldRestart(now: second)
            #expect(!r1)
        }
        let r2 = watch.shouldRestart(now: 10)
        #expect(r2)
        #expect(watch.restarts == 1)
        #expect(watch.flagged)
    }

    @Test("A quiet room is not silence: low real noise keeps the microphone open")
    func quietRoomIsNotSilence() {
        var watch = MicSilenceWatch(openedAt: 0)
        for second in stride(from: 0.0, through: 60, by: 0.1) {
            _ = watch.heard(peak: 0.0003, at: second)  // about −70 dBFS
            let r3 = watch.shouldRestart(now: second)
            #expect(!r3)
        }
    }

    @Test("A microphone that stays silent is retried every 30 s, not in a loop")
    func retriesCalmly() {
        var watch = MicSilenceWatch(openedAt: 0)
        let r4 = watch.shouldRestart(now: 10)
        #expect(r4)
        let r5 = watch.shouldRestart(now: 20)
        #expect(!r5)
        let r6 = watch.shouldRestart(now: 39)
        #expect(!r6)
        let r7 = watch.shouldRestart(now: 40)
        #expect(r7)
        #expect(watch.restarts == 2)
    }

    @Test("Sound after a reopening clears the warning, once")
    func soundClearsTheFlag() {
        var watch = MicSilenceWatch(openedAt: 0)
        let r8 = watch.shouldRestart(now: 10)
        #expect(r8)
        let r9 = watch.heard(peak: 0, at: 11)
        #expect(!r9)
        let r10 = watch.heard(peak: 0.2, at: 12)
        #expect(r10)
        let r11 = watch.heard(peak: 0.2, at: 13)
        #expect(!r11)
        #expect(!watch.flagged)
    }

    @Test("The peak is the loudest sample, either sign")
    func peak() {
        let samples: [Float] = [0.1, -0.5, 0.25]
        samples.withUnsafeBufferPointer { buffer in
            #expect(MicSilenceWatch.peak(of: buffer.baseAddress, count: buffer.count) == 0.5)
        }
        #expect(MicSilenceWatch.peak(of: nil, count: 4) == 0)
    }
}
