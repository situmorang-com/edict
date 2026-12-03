import Foundation
import Testing
@testable import EdictKit

@Suite("Meeting language — what a reading amounts to in its own language")
struct MeetingLanguageWatchTests {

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

    @Test("A language is named in English, as the rest of the board is")
    func names() {
        #expect(MeetingLanguageWatch.name("id-ID") == "Indonesian")
        #expect(MeetingLanguageWatch.name("en-US") == "English")
    }
}
