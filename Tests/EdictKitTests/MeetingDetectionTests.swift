import Foundation
import Testing

@testable import EdictKit

// Tests for `MeetingDetectionPolicy`: synthetic snapshot sequences on a made-up clock, two seconds
// apart like the real poll.
//
// What this cannot prove: that a real Zoom, Teams, WhatsApp or browser call opens and closes its
// input stream the way these sequences assume, that the Accessibility reads find a real tab's URL
// or Zoom's window, or that the timings feel right to a person. None of it has been run against a
// call.

// MARK: - Fixtures

private let zoom = "us.zoom.xos"
private let teamsHelper = "com.microsoft.teams2.helper"
private let whatsapp = "net.whatsapp.WhatsApp"
private let chromeHelper = "com.google.Chrome.helper"
private let notes = "com.apple.Notes"

private func mic(_ id: String, pid: Int32 = 100) -> AudioProcessActivity {
    AudioProcessActivity(pid: pid, bundleID: id, inputRunning: true, outputRunning: false)
}
private func speaker(_ id: String, pid: Int32 = 100) -> AudioProcessActivity {
    AudioProcessActivity(pid: pid, bundleID: id, inputRunning: false, outputRunning: true)
}
private func both(_ id: String, pid: Int32 = 100) -> AudioProcessActivity {
    AudioProcessActivity(pid: pid, bundleID: id, inputRunning: true, outputRunning: true)
}

private let origin = Date(timeIntervalSinceReferenceDate: 800_000_000)
private func at(_ seconds: TimeInterval) -> Date { origin.addingTimeInterval(seconds) }

/// Drives a policy through time. Every call steps from where the last one stopped.
private struct Script {
    var policy: MeetingDetectionPolicy
    var now: TimeInterval = 0

    init(disabled: Set<MeetingApp> = []) {
        policy = MeetingDetectionPolicy(disabled: disabled)
    }

    /// One snapshot at the current time, then advance by `step`.
    @discardableResult
    mutating func tick(
        _ processes: [AudioProcessActivity], tab: Bool? = nil, zoomWindow: Bool? = nil, step: TimeInterval = 2
    ) -> [MeetingDetectionEvent] {
        let events = policy.step(DetectionSnapshot(
            at: at(now), processes: processes, browserTabInCall: tab, zoomMeetingWindow: zoomWindow
        ))
        now += step
        return events
    }

    /// Snapshots every two seconds for `duration`, collecting every event with the time it came at.
    @discardableResult
    mutating func hold(
        _ processes: [AudioProcessActivity], for duration: TimeInterval, tab: Bool? = nil, zoomWindow: Bool? = nil
    ) -> [(time: TimeInterval, event: MeetingDetectionEvent)] {
        var out: [(TimeInterval, MeetingDetectionEvent)] = []
        let end = now + duration
        while now < end {
            let time = now
            out += tick(processes, tab: tab, zoomWindow: zoomWindow).map { (time, $0) }
        }
        return out
    }
}

// MARK: - Policy

@Suite("Meeting detection policy")
struct MeetingDetectionPolicyTests {

    @Test("A desktop call app is offered after four seconds of microphone, not before")
    func desktopDebounce() {
        var script = Script()
        #expect(script.tick([mic(zoom)]).isEmpty)        // t=0
        #expect(script.tick([mic(zoom)]).isEmpty)        // t=2
        #expect(script.tick([mic(zoom)]) == [.offer(.zoom)])  // t=4
        #expect(script.hold([mic(zoom)], for: 60).isEmpty)    // asked once
    }

    @Test("A helper process counts for its app")
    func helperProcessCounts() {
        var script = Script()
        let events = script.hold([speaker("com.microsoft.teams2"), mic(teamsHelper, pid: 7)], for: 10)
        #expect(events.map(\.event) == [.offer(.teams)])
        #expect(events.first?.time == 4)
    }

    @Test("A gap in the microphone restarts the debounce")
    func flickerRestartsDebounce() {
        var script = Script()
        script.tick([mic(zoom)])                 // 0
        script.tick([mic(zoom)])                 // 2
        script.tick([])                          // 4: dropped
        #expect(script.tick([mic(zoom)]).isEmpty)  // 6
        #expect(script.tick([mic(zoom)]).isEmpty)  // 8
        #expect(script.tick([mic(zoom)]) == [.offer(.zoom)])  // 10
    }

    @Test("Apps Edict does not watch never produce anything")
    func unwatchedApps() {
        var script = Script()
        #expect(script.hold([both(notes), both("com.apple.VoiceMemos")], for: 120).isEmpty)
    }

    @Test("Zoom with no meeting window known is not offered; unknown relies on the mic")
    func zoomWindow() {
        var script = Script()
        #expect(script.hold([mic(zoom)], for: 30, zoomWindow: false).isEmpty)
        #expect(script.tick([mic(zoom)], zoomWindow: nil) == [.offer(.zoom)])

        var withWindow = Script()
        #expect(withWindow.hold([mic(zoom)], for: 6, zoomWindow: true).map(\.event) == [.offer(.zoom)])
    }

    @Test("Recording or playing a WhatsApp voice note never asks")
    func whatsappVoiceNote() {
        var script = Script()
        #expect(script.hold([mic(whatsapp)], for: 120).isEmpty)       // recording a note
        #expect(script.hold([speaker(whatsapp)], for: 120).isEmpty)   // playing one
        // Recorded, then replayed straight away: input and output overlap only briefly.
        script.tick([mic(whatsapp)])
        #expect(script.hold([both(whatsapp)], for: 8).isEmpty)
        #expect(script.hold([speaker(whatsapp)], for: 30).isEmpty)
    }

    @Test("A WhatsApp call — input and output together for ten seconds — is offered")
    func whatsappCall() {
        var script = Script()
        let events = script.hold([both(whatsapp)], for: 20)
        #expect(events.map(\.event) == [.offer(.whatsapp)])
        #expect(events.first?.time == 10)
    }

    @Test("A WhatsApp input stream open for over two hours is treated as stuck until it drops")
    func whatsappStuckStream() {
        var script = Script()
        script.hold([mic(whatsapp)], for: 2 * 60 * 60 + 60)
        #expect(script.hold([both(whatsapp)], for: 120).isEmpty)
        // It drops, and a real call afterwards is offered.
        script.hold([], for: 30)
        #expect(script.hold([both(whatsapp)], for: 12).map(\.event) == [.offer(.whatsapp)])
    }

    @Test("A sleep restarts the debounce but not the stuck-stream clock")
    func pollGap() {
        var script = Script()
        script.tick([mic(zoom)], step: 600)               // 0, then the Mac sleeps
        #expect(script.tick([mic(zoom)]).isEmpty)          // 600: clocks restart here
        #expect(script.tick([mic(zoom)]).isEmpty)          // 602
        #expect(script.tick([mic(zoom)]) == [.offer(.zoom)])  // 604

        var stuck = Script()
        stuck.hold([mic(whatsapp)], for: 60 * 60)
        stuck.tick([mic(whatsapp)], step: 60 * 60 + 60)    // slept with the stream open
        #expect(stuck.hold([both(whatsapp)], for: 60).isEmpty)
    }

    @Test("A browser holding the mic is offered only after its tab was seen on a meeting page")
    func browserNeedsTab() {
        var noTab = Script()
        #expect(noTab.hold([mic(chromeHelper)], for: 60).isEmpty)

        var notMeeting = Script()
        #expect(notMeeting.hold([mic(chromeHelper)], for: 60, tab: false).isEmpty)

        var meeting = Script()
        meeting.tick([mic(chromeHelper)], tab: true)       // 0: seen in front
        meeting.tick([mic(chromeHelper)])                  // 2: user switched away
        #expect(meeting.tick([mic(chromeHelper)]) == [.offer(.browser)])  // 4
    }

    @Test("A tab seen more than thirty seconds ago does not count")
    func browserTabWindow() {
        var script = Script()
        script.tick([], tab: true)                         // 0: on a meeting page, mic not yet open
        script.hold([], for: 30)                           // 2...30
        #expect(script.hold([mic(chromeHelper)], for: 20).isEmpty)  // 32...: too late
        #expect(script.tick([mic(chromeHelper)], tab: true) == [.offer(.browser)])
    }

    @Test("A browser call is offered once, even if recording is stopped halfway")
    func browserOncePerCall() {
        var script = Script()
        #expect(script.hold([mic(chromeHelper)], for: 6, tab: true).map(\.event) == [.offer(.browser)])
        script.policy.recordingStarted(.browser, at: at(script.now))
        script.hold([mic(chromeHelper)], for: 60, tab: true)
        script.policy.recordingStopped(at: at(script.now))
        #expect(script.hold([mic(chromeHelper)], for: 120, tab: true).isEmpty)
        // The call ends; the next one is a new call.
        script.hold([], for: 30)
        #expect(script.hold([mic(chromeHelper)], for: 6, tab: true).map(\.event) == [.offer(.browser)])
    }

    @Test("Not now: not again this call, and not for thirty minutes")
    func dismissalSnooze() {
        var script = Script()
        script.hold([mic(zoom)], for: 6)
        script.policy.userDismissed(.zoom, at: at(script.now))
        #expect(script.hold([mic(zoom)], for: 40 * 60).isEmpty)   // the same call, past the snooze

        var later = Script()
        later.hold([mic(zoom)], for: 6)                           // offered at 4
        later.policy.userDismissed(.zoom, at: at(later.now))      // dismissed at 6
        later.hold([mic(zoom)], for: 60)
        later.hold([], for: 9 * 60)                               // call over
        #expect(later.hold([mic(zoom)], for: 60).isEmpty)          // ~11 min: snoozed
        later.hold([], for: 30 * 60)
        #expect(later.hold([mic(zoom)], for: 6).map(\.event) == [.offer(.zoom)])
    }

    @Test("Dismissing one app leaves the others alone")
    func dismissalIsPerApp() {
        var script = Script()
        script.hold([mic(zoom)], for: 6)
        script.policy.userDismissed(.zoom, at: at(script.now))
        script.hold([], for: 30)
        #expect(script.hold([mic(teamsHelper)], for: 6).map(\.event) == [.offer(.teams)])
    }

    @Test("Only one question at a time; the next app is asked once the first is answered")
    func oneOfferAtATime() {
        var script = Script()
        #expect(script.hold([mic(zoom)], for: 6).map(\.event) == [.offer(.zoom)])
        #expect(script.hold([mic(zoom), mic(teamsHelper, pid: 2)], for: 30).isEmpty)
        script.policy.userDismissed(.zoom, at: at(script.now))
        #expect(script.tick([mic(zoom), mic(teamsHelper, pid: 2)]) == [.offer(.teams)])
    }

    @Test("A call app is preferred to a browser when both start together")
    func priority() {
        var script = Script()
        let events = script.hold([mic(chromeHelper), mic(zoom, pid: 2)], for: 6, tab: true)
        #expect(events.map(\.event) == [.offer(.zoom)])
    }

    @Test("Nothing is offered while recording")
    func noOfferWhileRecording() {
        var script = Script()
        script.policy.recordingStarted(.other, at: at(0))
        #expect(script.hold([mic(zoom), both(whatsapp, pid: 2)], for: 120).isEmpty)
        script.policy.recordingStopped(at: at(script.now))
        // The same calls are still running and were never asked about.
        #expect(script.tick([mic(zoom), both(whatsapp, pid: 2)]) == [.offer(.zoom)])
    }

    @Test("A recorded call is reported ended after twenty seconds without its mic, once")
    func endedAfterGrace() {
        var script = Script()
        script.hold([mic(zoom)], for: 6)
        script.policy.recordingStarted(.zoom, at: at(script.now))
        script.hold([mic(zoom)], for: 60)
        let stoppedAt = script.now
        let events = script.hold([speaker(zoom)], for: 60)    // Zoom still playing, mic closed
        #expect(events.map(\.event) == [.ended(.zoom)])
        #expect(events.first?.time == stoppedAt + 20)
    }

    @Test("An app that disappears entirely is ended the same way")
    func endedWhenAbsent() {
        var script = Script()
        script.hold([both(whatsapp)], for: 12)
        script.policy.recordingStarted(.whatsapp, at: at(script.now))
        let events = script.hold([], for: 40)
        #expect(events.map(\.event) == [.ended(.whatsapp)])
        #expect(events.first?.time == script.now - 40 + 20)
    }

    @Test("A short drop in the microphone does not end the call")
    func shortDropIsNotAnEnd() {
        var script = Script()
        script.policy.recordingStarted(.teams, at: at(0))
        script.hold([mic(teamsHelper)], for: 30)
        script.hold([], for: 16)
        #expect(script.hold([mic(teamsHelper)], for: 60).isEmpty)
    }

    @Test("A manual recording with no app is never ended by detection")
    func manualRecordingNeverEnds() {
        var script = Script()
        script.policy.recordingStarted(.other, at: at(0))
        #expect(script.hold([], for: 300).isEmpty)
    }

    @Test("An unanswered offer is withdrawn when the call ends")
    func withdraw() {
        var script = Script()
        script.hold([mic(teamsHelper)], for: 6)
        let events = script.hold([], for: 40)
        #expect(events.map(\.event) == [.withdrawOffer(.teams)])
        #expect(events.first?.time == 26)
        // And the next call is a new call.
        #expect(script.hold([mic(teamsHelper)], for: 6).map(\.event) == [.offer(.teams)])
    }

    @Test("Disabled apps never produce an event")
    func disabledApps() {
        var script = Script(disabled: [.zoom, .whatsapp])
        #expect(script.hold([mic(zoom), both(whatsapp, pid: 2)], for: 120).isEmpty)
        script.policy.recordingStarted(.zoom, at: at(script.now))
        #expect(script.hold([], for: 60).isEmpty)                     // no .ended either

        var offered = Script()
        offered.hold([mic(zoom)], for: 6)
        offered.policy.disabled = [.zoom]
        #expect(offered.hold([mic(zoom)], for: 30).isEmpty)           // taken down silently
        #expect(offered.hold([], for: 40).isEmpty)                    // no withdraw
        #expect(offered.policy.pendingOffer == nil)
    }

    @Test("The Accessibility reads are only wanted when an offer could follow")
    func readsAreSkipped() {
        var script = Script()
        #expect(script.policy.wantsBrowserTab(at: at(0)))
        #expect(script.policy.wantsZoomWindow(at: at(0)))
        script.policy.recordingStarted(.zoom, at: at(0))
        #expect(!script.policy.wantsBrowserTab(at: at(0)))
        #expect(!script.policy.wantsZoomWindow(at: at(0)))
        script.policy.recordingStopped(at: at(1))
        script.policy.userDismissed(.browser, at: at(1))
        #expect(!script.policy.wantsBrowserTab(at: at(2)))
        script.policy.disabled = [.zoom]
        #expect(!script.policy.wantsZoomWindow(at: at(2)))
    }
}

// MARK: - Meeting pages

@Suite("Meeting page URLs")
struct MeetingPageURLTests {

    static let inCall = [
        "https://meet.google.com/abc-defg-hij",
        "https://meet.google.com/abc-defg-hij?authuser=1",
        "https://meet.google.com/xyz-abcd-efg/",
        "https://teams.microsoft.com/l/meetup-join/19%3ameeting_Q29udG9zbw%40thread.v2/0?context=%7b%7d",
        "https://teams.microsoft.com/_#/l/meetup-join/19:meeting_Q29udG9zbw@thread.v2/0",
        "https://teams.microsoft.com/v2/#/pre-join-calling/19:meeting_Q29udG9zbw@thread.v2",
        "https://teams.microsoft.com/v2/?meetingjoin=true#/l/meetup-join/19:meeting_Tm9ydGh3aW5k@thread.v2/0",
        "https://teams.microsoft.com/light-meetings/launch?agent=web&version=24000000000",
        "https://teams.microsoft.com/meet/2345678901234?p=Q29udG9zbw",
        "https://teams.live.com/meet/9876543210987?p=Tm9ydGh3aW5k",
        "https://teams.live.com/_#/prejoin/9876543210987",
        "https://teams.cloud.microsoft/l/meetup-join/19:meeting_Q29udG9zbw@thread.v2/0",
        "https://zoom.us/j/81234567890?pwd=Q29udG9zbw",
        "https://us02web.zoom.us/j/81234567890",
        "https://contoso.zoom.us/j/81234567890?pwd=abc",
        "https://zoom.us/wc/81234567890/join",
        "https://us06web.zoom.us/wc/join/81234567890",
        "https://app.zoom.us/wc",
        "https://app.zoom.us/wc/home",
        "https://northwind.zoom.com/j/81234567890",
        "https://whereby.com/contoso-standup",
        "https://whereby.com/budi_santoso",
        "https://northwind.whereby.com/weekly-sync-1a2b3c",
        "https://meet.jit.si/ContosoWeeklySync",
        "https://meet.jit.si/northwind-design-review",
        "http://meet.google.com/abc-defg-hij",
    ]

    static let notInCall = [
        // Bare hosts and home pages.
        "https://meet.google.com/",
        "https://meet.google.com",
        "https://teams.microsoft.com/",
        "https://teams.microsoft.com/v2/",
        "https://zoom.us/",
        "https://whereby.com/",
        "https://meet.jit.si/",
        // Service pages that are not a call.
        "https://meet.google.com/landing",
        "https://meet.google.com/new",
        "https://meet.google.com/lookup/contoso",
        "https://meet.google.com/abc-defg-hi",
        "https://meet.google.com/ABC-DEFG-HIJ",
        "https://meet.google.com/abc-defg-hij/extra",
        "https://meet.google.com/abc1-defg-hij",
        "https://teams.microsoft.com/v2/#/calendarv2",
        "https://teams.microsoft.com/_#/conversations/General?threadId=19:abc",
        "https://teams.microsoft.com/dl/launcher/launcher.html?url=%2F_%23%2Fl%2Fmeetup-join%2F19%3Ameeting",
        "https://teams.live.com/meet",
        "https://zoom.us/signin",
        "https://zoom.us/signup",
        "https://zoom.us/pricing",
        "https://zoom.us/download",
        "https://support.zoom.us/hc/en-us",
        "https://zoom.us/j/",
        "https://zoom.us/j/contoso",
        "https://zoom.us/wc",
        "https://zoom.us/wc/leave",
        "https://us02web.zoom.us/wc/leave?code=1",
        "https://zoom.us/profile",
        "https://www.zoom.com/en/products/",
        "https://whereby.com/login",
        "https://whereby.com/signup",
        "https://whereby.com/pricing",
        "https://whereby.com/information/embedded",
        "https://whereby.com/user/rooms",
        "https://meet.jit.si/static/close.html",
        "https://meet.jit.si/config.js",
        "https://meet.jit.si/help",
        "https://meet.jit.si/download",
        // Look-alike hosts.
        "https://notzoom.us/j/81234567890",
        "https://zoom.us.example.com/j/81234567890",
        "https://meet.google.com.example.com/abc-defg-hij",
        "https://example.com/meet.google.com/abc-defg-hij",
        "https://teams.microsoft.com.example.com/l/meetup-join/19:meeting",
        // Not web pages at all.
        "zoommtg://zoom.us/join?confno=81234567890",
        "file:///Users/budi/meet.google.com/abc-defg-hij",
        "https://www.google.com/search?q=meet.google.com/abc-defg-hij",
    ]

    @Test("Meeting pages are recognised", arguments: inCall)
    func positives(_ string: String) throws {
        let url = try #require(URL(string: string))
        #expect(MeetingDetectionPolicy.isInCallURL(url), "\(string)")
    }

    @Test("Everything else is not", arguments: notInCall)
    func negatives(_ string: String) throws {
        let url = try #require(URL(string: string))
        #expect(!MeetingDetectionPolicy.isInCallURL(url), "\(string)")
    }
}

// MARK: - Live

@Suite("Meeting detection, live")
struct MeetingDetectionLiveTests {

    /// Reads the real process list and prints counts only — never a bundle id, which would say what
    /// the user has open. Gated, because what it reads depends on the machine.
    @Test(
        "The Core Audio process list can be read",
        .enabled(if: ProcessInfo.processInfo.environment["EDICT_DETECT_TESTS"] == "1")
    )
    func readsProcessList() {
        let started = Date()
        let processes = MeetingDetector.audioProcesses()
        let elapsed = Date().timeIntervalSince(started) * 1000
        // The first read in a process pays for Core Audio's own start-up; the detector's steady
        // cost is the warm read, every two seconds.
        let warmStarted = Date()
        for _ in 0..<20 { _ = MeetingDetector.audioProcesses() }
        let warm = Date().timeIntervalSince(warmStarted) * 1000 / 20
        let watched = processes.filter { MeetingApp.app(forBundleID: $0.bundleID) != nil }
        print("""
            audio processes active: \(processes.count), with input: \(processes.filter(\.inputRunning).count), \
            with output: \(processes.filter(\.outputRunning).count), belonging to watched apps: \(watched.count), \
            first read \(String(format: "%.1f", elapsed)) ms, warm read \(String(format: "%.2f", warm)) ms
            """)
        #expect(!processes.contains { $0.pid == getpid() })
        #expect(!processes.contains { $0.bundleID.isEmpty })
    }
}

@Suite("Meet window title")
struct MeetCallTitleTests {
    @Test("A Meet call's tab title is recognised; other Meet pages are not",
          arguments: [
            ("Meet – abc-defg-hij", true),
            ("Meet - abc-defg-hij - Google Chrome", true),
            ("Meet – abc-defg-hij 🔴", true),
            ("Google Meet", false),
            ("Meet – Northwind weekly", false),
            ("Meeting notes - Contoso", false),
            ("Meet – ABC-DEFG-HIJ", false),
          ])
    func title(_ title: String, _ expected: Bool) {
        #expect(MeetingDetector.isMeetCallTitle(title) == expected)
    }
}
