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

    @Test("Unreadable mute state: not recorded unless the user asked")
    func unsure() {
        #expect(MeetingMicPolicy.status(app: "Teams", call: .unknown, mutedInEdict: false, recordWhenUnsure: false)
                == .unsure(app: "Teams"))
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
        let statuses: [MeetingMicStatus] = [.mutedInCall(app: "Zoom"), .mutedInEdict, .unsure(app: "Teams")]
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
