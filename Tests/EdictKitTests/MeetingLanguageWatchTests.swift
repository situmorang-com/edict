import Foundation
import Testing
@testable import EdictKit

@Suite("Meeting language — which of two readings of an opening to believe")
struct MeetingLanguageWatchTests {

    private typealias Evidence = MeetingLanguageWatch.Evidence

    @Test("The reading with far more of its own function words is the meeting's language")
    func verdict() {
        // The figures are the ones measured on real calls (RECON, "The language of a meeting").
        #expect(MeetingLanguageWatch.verdict(current: Evidence(words: 16, markers: 9), other: Evidence(words: 65, markers: 44)) == .change)
        #expect(MeetingLanguageWatch.verdict(current: Evidence(words: 95, markers: 63), other: Evidence(words: 39, markers: 0)) == .keep)
        #expect(MeetingLanguageWatch.verdict(current: Evidence(words: 64, markers: 46), other: Evidence(words: 15, markers: 8)) == .keep)
    }

    @Test("Too little said, or two readings that are both real, decide nothing")
    func undecided() {
        #expect(MeetingLanguageWatch.verdict(current: Evidence(words: 6, markers: 4), other: Evidence(words: 27, markers: 13)) == .undecided)
        // A call in both languages: each reading holds plenty.
        #expect(MeetingLanguageWatch.verdict(current: Evidence(words: 200, markers: 120), other: Evidence(words: 180, markers: 100)) == .undecided)
        #expect(MeetingLanguageWatch.verdict(current: Evidence(), other: Evidence()) == .undecided)
    }

    @Test("A meeting that ends early is decided on less")
    func atTheEnd() {
        let current = Evidence(words: 6, markers: 4), other = Evidence(words: 27, markers: 13)
        #expect(MeetingLanguageWatch.verdict(current: current, other: other) == .undecided)
        #expect(MeetingLanguageWatch.verdict(current: current, other: other, atTheEnd: true) == .change)
        #expect(MeetingLanguageWatch.verdict(current: Evidence(words: 3, markers: 2), other: Evidence(words: 9, markers: 6), atTheEnd: true) == .undecided)
    }

    @Test("Words that answer in any language are not evidence of one")
    func interjections() {
        let yeah = MeetingLanguageWatch.evidence(of: ["Yeah, yeah, okay.", "Oh, so, yeah."], as: "en-US")
        #expect(yeah.markers == 0)
        let iya = MeetingLanguageWatch.evidence(of: ["Iya, oke, ya."], as: "id-ID")
        #expect(iya.markers == 0)
    }

    @Test("A sentence counts for its own language and not for the other")
    func evidence() {
        let indonesian = ["Kami sudah membahas jadwal itu dengan tim keuangan, tetapi belum ada keputusan untuk bulan depan."]
        let english = ["We have already discussed the schedule with their finance team, but there is no decision for next month."]
        // Not none for the other: "di-" opens "discussed" as well as "dibahas".
        #expect(MeetingLanguageWatch.evidence(of: indonesian, as: "id-ID").markers >= 6)
        #expect(MeetingLanguageWatch.evidence(of: indonesian, as: "en-US").markers <= 1)
        #expect(MeetingLanguageWatch.evidence(of: english, as: "en-US").markers >= 6)
        #expect(MeetingLanguageWatch.evidence(of: english, as: "id-ID").markers <= 2)
    }

    @Test("The after-call tool's doubt about the language is read, and a tool that does not give one is still read")
    func toolVerdict() throws {
        func readers(_ json: String) throws -> MeetingTranscript.TwoReaders {
            try JSONDecoder().decode(MeetingTranscript.TwoReaders.self, from: Data(json.utf8))
        }
        let doubted = try readers(#"{"agree": 59, "disagree": 38, "filled": 3, "filled_s": 24.0, "disputed_share": 0.521, "doubted_share": 0.585, "language_in_doubt": true}"#)
        #expect(doubted.languageInDoubt == true)
        #expect(doubted.disputedShare == 0.521)
        let older = try readers(#"{"agree": 4, "disagree": 2, "filled": 1, "filled_s": 0.84}"#)
        #expect(older.languageInDoubt == nil)
        #expect(older.disputedShare == nil)
    }

    @Test("The notice names both languages")
    func notice() {
        #expect(MeetingLanguageWatch.name("id-ID") == "Indonesian")
        #expect(MeetingLanguageWatch.name("en-US") == "English")
        #expect(MeetingLanguageWatch.notice(from: "en-US", to: "id-ID")
            == "Edict started this meeting in English, heard Indonesian and changed to it. The transcript was written again from the start.")
    }
}
