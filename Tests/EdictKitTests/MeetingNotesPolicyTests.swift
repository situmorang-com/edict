import Foundation
import Testing
@testable import EdictKit

/// When a card is written and what goes into it. `now` is a parameter, so two minutes of meeting is
/// a number here rather than a wait.
@Suite("Meeting notes policy")
struct MeetingNotesPolicyTests {

    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// `count` lines of `words` words each, one every ten seconds from `from`.
    private func lines(_ count: Int, words: Int, from: TimeInterval = 0, speaker: MeetingSpeaker = .others) -> [MeetingLine] {
        (0..<count).map { i in
            let t = from + Double(i) * 10
            return MeetingLine(speaker: speaker, start: t, end: t + 8, text: Array(repeating: "word", count: words).joined(separator: " "))
        }
    }

    private func batch(
        _ lines: [MeetingLine],
        covered: TimeInterval = 0,
        lastCard: TimeInterval? = nil,
        at seconds: TimeInterval,
        force: Bool = false,
        policy: MeetingNotesPolicy = MeetingNotesPolicy()
    ) -> [MeetingLine]? {
        policy.batch(
            lines: lines, coveredThrough: covered,
            lastCardAt: lastCard.map { start.addingTimeInterval($0) },
            meetingStartedAt: start, now: start.addingTimeInterval(seconds), force: force
        )
    }

    @Test("Before the interval nothing is sent, however much was said")
    func waitsForInterval() {
        #expect(batch(lines(10, words: 20), at: 119) == nil)
        #expect(batch(lines(10, words: 20), at: 120)?.count == 10)
    }

    @Test("At the interval, fewer than minWords waits; minWords goes")
    func wordFloor() {
        #expect(batch(lines(3, words: 13), at: 130) == nil) // 39 words
        #expect(batch(lines(4, words: 10), at: 130)?.count == 4) // 40 words
    }

    @Test("After lowWordsAfter, a quiet stretch of lowMinWords goes; fewer still waits")
    func quietMeeting() {
        #expect(batch(lines(1, words: 12), at: 239) == nil)
        #expect(batch(lines(1, words: 12), at: 240)?.count == 1)
        #expect(batch(lines(1, words: 11), at: 600) == nil)
    }

    @Test("The clock runs from the last card, not from the start")
    func clockFromLastCard() {
        let all = lines(10, words: 10, from: 200)
        #expect(batch(all, covered: 190, lastCard: 200, at: 310) == nil)
        #expect(batch(all, covered: 190, lastCard: 200, at: 320)?.count == 10)
    }

    @Test("Only lines ending after coveredThrough are new, oldest first across both tracks")
    func onlyNewLines() throws {
        let old = lines(3, words: 20)
        let mine = MeetingLine(speaker: .me, start: 35, end: 40, text: "mine " + String(repeating: "x ", count: 30))
        let theirs = MeetingLine(speaker: .others, start: 31, end: 45, text: String(repeating: "y ", count: 30))
        let result = try #require(batch(old + [mine, theirs], covered: old.last!.end, lastCard: 30, at: 200))
        #expect(result.map(\.id) == [theirs.id, mine.id])
    }

    @Test("Empty lines do not count and are not sent")
    func emptyLines() {
        let blank = MeetingLine(speaker: .me, start: 0, end: 1, text: "   ")
        #expect(batch([blank], at: 1000, force: true) == nil)
        #expect(batch([blank] + lines(1, words: 1, from: 5), at: 0, force: true)?.count == 1)
    }

    @Test("Force sends any word at once; nothing new is still nil")
    func force() {
        #expect(batch(lines(1, words: 1), at: 1, force: true)?.count == 1)
        #expect(batch(lines(2, words: 5), covered: 100, at: 1, force: true) == nil)
    }

    @Test("A batch is capped at maxBatchWords, oldest lines first, and the rest follows")
    func cap() throws {
        var policy = MeetingNotesPolicy()
        policy.maxBatchWords = 100
        let all = lines(10, words: 30)
        let first = try #require(batch(all, at: 500, policy: policy))
        #expect(first.count == 3)
        #expect(first.reduce(0) { $0 + $1.wordCount } <= 100)
        let second = try #require(batch(all, covered: first.last!.end, at: 500, force: true, policy: policy))
        #expect(second.first?.id == all[3].id)
    }

    @Test("A forced batch is capped too")
    func forcedCap() throws {
        var policy = MeetingNotesPolicy()
        policy.maxBatchWords = 50
        #expect(try #require(batch(lines(5, words: 20), at: 1, force: true, policy: policy)).count == 2)
    }

    @Test("A single line longer than the cap still goes, alone")
    func oversizedLine() throws {
        var policy = MeetingNotesPolicy()
        policy.maxBatchWords = 10
        let result = try #require(batch(lines(3, words: 25), at: 500, policy: policy))
        #expect(result.count == 1)
    }

    @Test("A full batch does not wait for the clock")
    func fullBatchGoesEarly() {
        var policy = MeetingNotesPolicy()
        policy.maxBatchWords = 100
        #expect(batch(lines(5, words: 20), at: 30, policy: policy)?.count == 5)
        #expect(batch(lines(4, words: 20), at: 30, policy: policy) == nil)
    }

    @Test("nextDue is the interval after the last card, or after the start")
    func nextDue() {
        let policy = MeetingNotesPolicy()
        #expect(policy.nextDue(lastCardAt: nil, meetingStartedAt: start) == start.addingTimeInterval(120))
        let last = start.addingTimeInterval(500)
        #expect(policy.nextDue(lastCardAt: last, meetingStartedAt: start) == last.addingTimeInterval(120))
    }

    @Test("The clock prints mm:ss and does not wrap minutes into hours")
    func clock() {
        #expect(MeetingClock.string(0) == "00:00")
        #expect(MeetingClock.string(65.9) == "01:05")
        #expect(MeetingClock.string(4503) == "75:03")
        #expect(MeetingClock.string(-3) == "00:00")
    }
}
