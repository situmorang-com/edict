import Foundation
import Testing
@testable import EdictKit

@Suite("What the model was told")
struct SentInstructionsTests {

    private func record(action: RefinementAction = .cleanUp, tone: AppTone? = nil, fingerprint: String?) -> RefinementRecord {
        RefinementRecord(action: action, text: "Cleaned.", tone: tone, instructionsFingerprint: fingerprint)
    }

    @Test("A stored fingerprint that matches today's wording says the text is the one that was sent")
    func same() {
        for tone in [AppTone.neutral, .formal, .casual] {
            let text = TextRefiner.instructionsText(for: .cleanUp, tone: tone)
            let sent = SentInstructions(for: record(tone: tone, fingerprint: CleanUpCheck.fingerprint(of: text)))
            #expect(sent.match == .same)
            #expect(sent.text == text)
        }
    }

    @Test("The tone is part of what was sent: a formal fingerprint does not match the neutral wording")
    func toneMatters() {
        let formal = CleanUpCheck.fingerprint(of: TextRefiner.instructionsText(for: .cleanUp, tone: .formal))
        #expect(SentInstructions(for: record(tone: nil, fingerprint: formal)).match == .changedSince)
    }

    @Test("A fingerprint from older wording is reported as changed, never passed off as the record")
    func changed() {
        let sent = SentInstructions(for: record(fingerprint: "000000000000"))
        #expect(sent.match == .changedSince)
        #expect(sent.sentence.contains("today's"))
    }

    @Test("No fingerprint is said plainly")
    func notRecorded() {
        let sent = SentInstructions(for: record(fingerprint: nil))
        #expect(sent.match == .notRecorded)
        #expect(sent.sentence.contains("no record"))
    }

    @Test("The prompt frame is the real wrapper with the dictation left out")
    func frame() {
        let sent = SentInstructions(for: record(fingerprint: nil))
        #expect(sent.promptFrame == TextRefiner.promptText(for: "(your dictation)"))
        #expect(TextRefiner.promptText(for: "Budi Santoso").contains("---BEGIN TRANSCRIPT---\nBudi Santoso\n---END TRANSCRIPT---"))
    }
}
