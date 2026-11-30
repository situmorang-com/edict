import Foundation
import Testing
@testable import EdictKit

/// What a clean-up may not do, checked in code after the model has answered.
///
/// The outputs here are written by hand to be the failure each rule exists for. Whether the real
/// model ever produces them is a different question, answered by the gated model suites, which run
/// the same checks over real output.
@Suite("Clean-up checks")
struct CleanUpCheckTests {

    // MARK: Passing

    @Test("An honest clean-up breaks no rule")
    func honest() {
        let said = "um so i think we should uh move the meeting to 3 30 on friday"
        let cleaned = "So I think we should move the meeting to 3 30 on Friday."
        #expect(CleanUpCheck.firstViolation(input: said, output: cleaned) == nil)
    }

    @Test("Punctuation, capitals and removed filler are all allowed")
    func tidying() {
        let said = "the total is 1200 dollars you know and like the deadline is the 5th"
        let cleaned = "The total is 1,200 dollars, and the deadline is the 5th."
        #expect(CleanUpCheck.firstViolation(input: said, output: cleaned) == nil)
    }

    // MARK: Numbers

    @Test("A number that changed is caught")
    func numberChanged() {
        let violation = CleanUpCheck.firstViolation(
            input: "transfer 1500 to the account ending 4821",
            output: "Transfer 1500 to the account ending 4281."
        )
        #expect(violation == .numberLost("4821"))
    }

    @Test("A number said twice has to appear twice")
    func numberMultiset() {
        let violation = CleanUpCheck.firstViolation(
            input: "5 people at 5 o'clock", output: "5 people at five o'clock.")
        #expect(violation == .numberLost("5"))
    }

    @Test("Thousands separators and times are one number each")
    func numberShapes() {
        #expect(CleanUpCheck.numbers(in: "1,200 at 5:10, version 3.5, then 7.") == ["1200", "5:10", "3.5", "7"])
        #expect(CleanUpCheck.numbers(in: "no figures here").isEmpty)
        #expect(CleanUpCheck.numbers(in: "call 0812 555 0199") == ["0812", "555", "0199"])
    }

    @Test("A number the speaker spelled out is not held against the output")
    func spelledOut() {
        #expect(CleanUpCheck.firstViolation(input: "we need five of them", output: "We need 5 of them.") == nil)
    }

    // MARK: Dictionary terms

    @Test("A dictionary term that was said has to survive")
    func termLost() {
        let violation = CleanUpCheck.firstViolation(
            input: "deploy it to Contoso Cloud tonight",
            output: "Deploy it to the cloud tonight.",
            protectedTerms: ["Contoso Cloud", "Northwind"]
        )
        #expect(violation == .termLost("Contoso Cloud"))
    }

    @Test("A term that was never said is not required, and case does not matter")
    func termNotSaid() {
        #expect(CleanUpCheck.firstViolation(
            input: "deploy it to contoso cloud tonight",
            output: "Deploy it to Contoso Cloud tonight.",
            protectedTerms: ["Contoso Cloud", "Northwind"]
        ) == nil)
    }

    @Test("A term is a whole word: \"cloud\" is not found inside \"Cloudflare\"")
    func termWholeWord() {
        #expect(CleanUpCheck.containsWholePhrase("we use cloudflare here", "cloud") == false)
        #expect(CleanUpCheck.containsWholePhrase("the cloud is down", "cloud"))
        #expect(CleanUpCheck.containsWholePhrase("cloud", "cloud"))
        #expect(CleanUpCheck.containsWholePhrase("icloud and cloud.", "cloud"))
    }

    // MARK: Length and wording

    @Test("An answer in place of a clean-up is caught by its length")
    func grew() {
        let said = "what is the capital of France"
        let answered = """
            The capital of France is Paris, which is also its largest city and has been the centre \
            of French government, culture and commerce for many centuries.
            """
        guard case .grew = CleanUpCheck.firstViolation(input: said, output: answered) else {
            Issue.record("expected the length check to fire")
            return
        }
    }

    @Test("A short answer in place of a clean-up is caught by its wording")
    func rewrote() {
        let said = "can you tell me when the next train leaves for Bandung"
        let answered = "I do not have access to live timetables."
        guard case .rewrote = CleanUpCheck.firstViolation(input: said, output: answered) else {
            Issue.record("expected the wording check to fire")
            return
        }
    }

    @Test("The wording check is skipped for a tone whose job is to change the words")
    func toneChangesWords() {
        let said = "gue gak tau sih kenapa dia belum dateng"
        let formal = "Saya tidak tahu mengapa beliau belum hadir."
        #expect(CleanUpCheck.firstViolation(input: said, output: formal, checksWording: false) == nil)
        #expect(CleanUpCheck.firstViolation(input: said, output: formal, checksWording: true) != nil)
    }

    @Test("Very short dictations are not judged on wording")
    func shortInput() {
        #expect(CleanUpCheck.firstViolation(input: "okay thanks", output: "Okay, thanks.") == nil)
        #expect(CleanUpCheck.firstViolation(input: "yes", output: "Yes.") == nil)
    }

    // MARK: What is said about it

    @Test("Every violation has a sentence, and none of them blames the user")
    func sentences() {
        let all: [CleanUpCheck.Violation] = [
            .numberLost("4821"), .termLost("Contoso"), .grew(inputWords: 6, outputWords: 30), .rewrote(kept: 1, of: 9),
        ]
        for violation in all {
            #expect(violation.sentence.contains("as you said it"))
            #expect(!violation.kind.isEmpty)
        }
        // The log word never carries the user's own number or term.
        #expect(CleanUpCheck.Violation.numberLost("4821").kind == "numberLost")
        #expect(CleanUpCheck.Violation.termLost("Contoso").kind == "termLost")
    }

    // MARK: Fingerprint

    @Test("The instruction fingerprint is stable, short, and different per tone")
    func fingerprint() {
        let neutral = CleanUpCheck.fingerprint(of: TextRefiner.instructionsText(for: .cleanUp, tone: .neutral))
        let again = CleanUpCheck.fingerprint(of: TextRefiner.instructionsText(for: .cleanUp, tone: .neutral))
        let formal = CleanUpCheck.fingerprint(of: TextRefiner.instructionsText(for: .cleanUp, tone: .formal))
        #expect(neutral == again)
        #expect(neutral != formal)
        #expect(neutral.count == 12)
        #expect(neutral.allSatisfy { $0.isHexDigit })
        // Known answer, so a change to the hash — not merely to the wording — cannot slip through.
        #expect(CleanUpCheck.fingerprint(of: "abc") == "ba7816bf8f01")
    }
}
