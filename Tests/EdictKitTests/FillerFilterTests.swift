import Foundation
import Testing
@testable import EdictKit

@Suite("Filler filter")
struct FillerFilterTests {

    private func en(_ text: String) -> String { FillerFilter.strip(text, localeIdentifier: "en-US").text }
    private func id(_ text: String) -> String { FillerFilter.strip(text, localeIdentifier: "id-ID").text }

    @Test("A sentence opener goes, with its comma, and the next word takes the capital")
    func opener() {
        #expect(en("Uh, I think we should go.") == "I think we should go.")
        #expect(en("Um so the budget is fine.") == "So the budget is fine.")
        #expect(en("That works. Uh, next item.") == "That works. Next item.")
    }

    @Test("Mid-sentence, the filler leaves and one comma stays")
    func middle() {
        #expect(en("I think, uh, we should go.") == "I think, we should go.")
        #expect(en("We should uh go tomorrow.") == "We should go tomorrow.")
        #expect(en("So, um we agreed.") == "So, we agreed.")
        #expect(en("The the uh the budget") == "The the the budget")
    }

    @Test("At the end, the filler and a dangling comma go and the full stop stays")
    func ending() {
        #expect(en("I think so, um.") == "I think so.")
        #expect(en("I think so um") == "I think so")
        #expect(en("We could, uh") == "We could")
        #expect(en("Is that right, uh?") == "Is that right?")
    }

    @Test("A line that is only hesitation comes back empty")
    func onlyFillers() {
        #expect(en("Uh.") == "")
        #expect(en("Um, uh, hmm.") == "")
        #expect(en("Mm.") == "")
        #expect(en("Uh...") == "")
    }

    @Test("A trailing-off takes its dots with it")
    func ellipsis() {
        #expect(en("So uh... we wait.") == "So we wait.")
        #expect(en("So um… we wait.") == "So we wait.")
    }

    @Test("Words that only contain a filler, and answers, are left alone")
    func notFillers() {
        for text in [
            "Uh-huh, that is right.", "Mhm.", "The umbrella is in the hummer.", "Uh-oh.",
            "Oh, I see.", "It was, like, fine.", "You know what I mean.", "Er-Rahman called.",
        ] {
            let result = FillerFilter.strip(text, localeIdentifier: "en-US")
            #expect(result.text == text)
            #expect(result.removed == 0)
        }
    }

    @Test("Text with nothing to remove is returned exactly, spacing included")
    func untouched() {
        let text = "  Two  spaces,\n\nand a paragraph.  "
        #expect(FillerFilter.strip(text, localeIdentifier: "en-US") == .init(text: text, removed: 0))
        #expect(FillerFilter.strip("", localeIdentifier: "en-US") == .init(text: "", removed: 0))
    }

    @Test("Indonesian keeps eh and anu, and um is not English there")
    func indonesian() {
        #expect(id("Eh, tunggu dulu.") == "Eh, tunggu dulu.")
        #expect(id("Jadi anu, kita berangkat besok.") == "Jadi anu, kita berangkat besok.")
        #expect(id("Emm, jadi kita berangkat besok.") == "Jadi kita berangkat besok.")
        #expect(id("Kita, hmm, berangkat besok.") == "Kita, berangkat besok.")
        // "um" and "er" are English's; in an Indonesian line they are left for a person to judge.
        #expect(id("Um itu benar.") == "Um itu benar.")
    }

    @Test("Another language loses only hmm and mm")
    func otherLanguage() {
        let german = FillerFilter.strip("Hmm, wir gehen um acht.", localeIdentifier: "de-DE")
        #expect(german.text == "Wir gehen um acht.")
        #expect(german.removed == 1)
    }

    @Test("The count is of fillers removed, and line breaks survive")
    func countAndBreaks() {
        let result = FillerFilter.strip("Uh, first point.\nUm, second point, uh, and third.", localeIdentifier: "en-US")
        #expect(result.text == "First point.\nSecond point, and third.")
        #expect(result.removed == 3)
    }
}

/// The filter over real meeting transcripts, counts only.
///
///     EDICT_FILLER_CORPUS=<folder of meeting folders> swift test --filter FillerCorpus
///
/// Reads `meeting.json` files and prints how many lines changed, how many emptied and how many
/// fillers came out. It prints no text: the lines are somebody's meeting.
@Suite("Filler filter — corpus", .enabled(if: ProcessInfo.processInfo.environment["EDICT_FILLER_CORPUS"] != nil))
struct FillerCorpusTests {
    @Test("Counts over a folder of meetings")
    func counts() throws {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["EDICT_FILLER_CORPUS"]!)
        let folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        var lines = 0, changed = 0, emptied = 0, removed = 0, wordsBefore = 0, wordsAfter = 0
        var doubledSpace = 0, spaceBeforeMark = 0, lowercaseOpeners = 0
        for folder in folders {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("meeting.json")),
                  let record = try? MeetingStore.makeDecoder().decode(MeetingRecord.self, from: data) else { continue }
            for line in record.lines {
                let result = FillerFilter.strip(line.text, localeIdentifier: record.localeIdentifier)
                lines += 1
                wordsBefore += Transcript.wordCount(of: line.text)
                wordsAfter += Transcript.wordCount(of: result.text)
                removed += result.removed
                guard result.removed > 0 else { continue }
                changed += 1
                if result.text.isEmpty { emptied += 1; continue }
                // Damage the filter must not leave behind, counted only where the input was clean.
                if result.text.contains("  "), !line.text.contains("  ") { doubledSpace += 1 }
                if result.text.contains(" ,") || result.text.contains(" .") { spaceBeforeMark += 1 }
                if line.text.first?.isUppercase == true, result.text.first?.isLowercase == true { lowercaseOpeners += 1 }
            }
        }
        print("\nFILLER CORPUS lines \(lines) changed \(changed) emptied \(emptied) fillers removed \(removed) "
            + "words \(wordsBefore) -> \(wordsAfter); left behind: double spaces \(doubledSpace), "
            + "space before a mark \(spaceBeforeMark), lowercase openers \(lowercaseOpeners)\n")
        #expect(lines > 0)
    }
}
