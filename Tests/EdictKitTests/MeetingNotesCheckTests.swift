import Foundation
import Testing
@testable import EdictKit

/// The checks the notes writer applies to every answer, driven by hand-written answers that are the
/// failure each rule exists for. Whether the real model produces them is `MeetingNotesModelTests`'
/// question.
@Suite("Meeting notes checks")
struct MeetingNotesCheckTests {

    // MARK: Numbers

    @Test("Spelled-out figures are read in English and Indonesian, with and without their scale")
    func spokenFigures() {
        let id = MeetingNotesCheck.supportedNumbers(in: "anggarannya lima belas juta per bulan")
        #expect(id.contains("15"))
        #expect(id.contains("15000000"))

        let big = MeetingNotesCheck.supportedNumbers(in: "total seratus delapan puluh juta setahun")
        #expect(big.contains("180"))
        #expect(big.contains("180000000"))

        #expect(MeetingNotesCheck.supportedNumbers(in: "dua puluh lima orang").contains("25"))
        #expect(MeetingNotesCheck.supportedNumbers(in: "a twelve percent discount").contains("12"))
        #expect(MeetingNotesCheck.supportedNumbers(in: "one hundred and five units").contains("105"))
        #expect(MeetingNotesCheck.supportedNumbers(in: "seratus lima puluh").contains("150"))
        #expect(MeetingNotesCheck.supportedNumbers(in: "fifteen million").contains("15000000"))
    }

    @Test("Digits followed by a scale word are supported scaled, as written and grouped")
    func scaledDigits() {
        let rp = MeetingNotesCheck.supportedNumbers(in: "budget Rp 15 juta")
        #expect(rp.contains("15"))
        #expect(rp.contains("15000000"))
        #expect(MeetingNotesCheck.supportedNumbers(in: "Rp15jt sebulan").contains("15000000"))
        #expect(MeetingNotesCheck.supportedNumbers(in: "about 2.5 million").contains("2500000"))
        #expect(MeetingNotesCheck.supportedNumbers(in: "Rp 15.000.000").contains("15000000"))
    }

    @Test("A figure in an item must be in the source, in some form")
    func unsupported() {
        let source = MeetingNotesCheck.supportedNumbers(in: "anggaran lima belas juta, tiga tahun, mulai 15 Maret")
        #expect(MeetingNotesCheck.unsupportedNumber(in: "Anggaran Rp 15 juta per bulan", supported: source) == nil)
        #expect(MeetingNotesCheck.unsupportedNumber(in: "Anggaran Rp 15.000.000", supported: source) == nil)
        #expect(MeetingNotesCheck.unsupportedNumber(in: "Kontrak 3 tahun", supported: source) == nil)
        #expect(MeetingNotesCheck.unsupportedNumber(in: "Anggaran Rp 20 juta", supported: source) == "20")
        #expect(MeetingNotesCheck.unsupportedNumber(in: "Mulai 16 Maret", supported: source) == "16")
        // Spelled out in the item, and not said.
        #expect(MeetingNotesCheck.unsupportedNumber(in: "Kontrak dua tahun", supported: source) == "2")
        // A lone "satu" / "one" is a word far more often than a figure.
        #expect(MeetingNotesCheck.unsupportedNumber(in: "Salah satu vendor dipilih", supported: source) == nil)
        #expect(MeetingNotesCheck.unsupportedNumber(in: "No one objected", supported: source) == nil)
    }

    @Test("A timestamp copied from the prompt is not a figure anyone said")
    func timestamp() {
        let source = MeetingNotesCheck.supportedNumbers(in: "we discussed the Northwind renewal")
        #expect(MeetingNotesCheck.unsupportedNumber(in: "At 00:20 the renewal came up", supported: source) != nil)
    }

    @Test("Canonical forms drop leading zeros and thousands groups")
    func canonical() {
        #expect(MeetingNotesCheck.canonicalForms(of: "007").contains("7"))
        #expect(MeetingNotesCheck.canonicalForms(of: "15.000").contains("15000"))
        #expect(!MeetingNotesCheck.canonicalForms(of: "1.5").contains("15"))
    }

    // MARK: Duplicates and placeholders

    @Test("Duplicates are caught after normalising, and by heavy word overlap")
    func duplicates() {
        let earlier = ["Budget is Rp 15 juta per month.", "Northwind wants a discount"]
        #expect(MeetingNotesCheck.isDuplicate("budget is Rp 15 juta per month", of: earlier))
        #expect(MeetingNotesCheck.isDuplicate("The budget is Rp 15 juta per month", of: earlier))
        #expect(MeetingNotesCheck.isDuplicate("NORTHWIND wants a discount!", of: earlier))
        #expect(!MeetingNotesCheck.isDuplicate("Northwind wants a longer term", of: earlier))
        #expect(!MeetingNotesCheck.isDuplicate("Budget", of: ["Budget review"]))
    }

    @Test("Diacritics and case do not make a new item")
    func diacritics() {
        #expect(MeetingNotesCheck.normalized("Café — Résumé, OK?") == "cafe resume ok")
    }

    @Test("Placeholders that say a list is empty are dropped; real items that start with No are not")
    func placeholders() {
        for item in ["None", "N/A", "-", "  ", "No decisions were made.", "Tidak ada keputusan.", "tidak ada", "No action items"] {
            #expect(MeetingNotesCheck.isPlaceholder(item), "\(item)")
        }
        #expect(!MeetingNotesCheck.isPlaceholder("No price increase for Contoso until the contract is renewed"))
        #expect(!MeetingNotesCheck.isPlaceholder("Northwind renewal"))
    }

    @Test("Leading bullets and numerals are stripped from an item")
    func tidyItem() {
        #expect(MeetingNotesCheck.tidyItem("- 1. Send the quote") == "Send the quote")
        #expect(MeetingNotesCheck.tidyItem("• Send the quote ") == "Send the quote")
        #expect(MeetingNotesCheck.tidyItem("15 March start") == "15 March start")
    }

    // MARK: Owners

    @Test("An owner is kept only when the name was said")
    func owners() {
        let source = "We agreed that Budi will check the pilot, and Sarah Wijaya sends the deck."
        #expect(MeetingNotesCheck.verifiedOwner("Budi", in: source) == "Budi")
        #expect(MeetingNotesCheck.verifiedOwner("Sarah Wijaya", in: source) == "Sarah Wijaya")
        // The model completed the surname; only what was said survives.
        #expect(MeetingNotesCheck.verifiedOwner("Budi Santoso", in: source) == "Budi")
        #expect(MeetingNotesCheck.verifiedOwner("Andi", in: source) == nil)
        #expect(MeetingNotesCheck.verifiedOwner("You", in: source) == nil)
        #expect(MeetingNotesCheck.verifiedOwner("saya", in: "saya akan kirim") == nil)
        #expect(MeetingNotesCheck.verifiedOwner("  ", in: source) == nil)
        #expect(MeetingNotesCheck.verifiedOwner(nil, in: source) == nil)
        // Part of a word is not the name.
        #expect(MeetingNotesCheck.verifiedOwner("Bud", in: source) == nil)
    }

    @Test("A capitalised word that only opens a sentence is not a name")
    func ownerSentenceStart() {
        // Measured: the model gave "grab a coffee" the owner "Sure".
        #expect(MeetingNotesCheck.verifiedOwner("Sure", in: "Sure, I'll grab a coffee in the meantime.") == nil)
        #expect(MeetingNotesCheck.verifiedOwner("Fine", in: "Fine. Let's agree on twelve percent.") == nil)
        // Lowercase in the source is not a name either.
        #expect(MeetingNotesCheck.verifiedOwner("Mark", in: "we should mark the date") == nil)
        // Mid-sentence and capitalised: a name, in Indonesian as in English.
        #expect(MeetingNotesCheck.verifiedOwner("Budi Santoso", in: "Oke, nanti Budi Santoso yang kirim kontraknya.") == "Budi Santoso")
    }

    // MARK: A whole card

    @Test("vet drops invented figures, repeats, placeholders and unsaid owners, and counts each")
    func vetCard() {
        let source = "Northwind wants fifteen percent. We agreed on twelve percent, and Budi will send the quote by Friday."
        let vetted = MeetingNotesCheck.vet(
            points: [
                "Northwind asked for 15% off",
                "Northwind asked for 20% off",          // invented figure
                "We agreed on 12%",                      // restates the decision below
                "The renewal was discussed",             // already on the board
            ],
            decisions: ["We agreed on 12%", "None"],
            actions: [
                MeetingAction(text: "Send the quote by Friday", owner: "Budi Santoso"),
                MeetingAction(text: "Check the pilot", owner: "Andi"),
            ],
            source: source,
            earlier: ["The renewal was discussed."]
        )
        #expect(vetted.points == ["Northwind asked for 15% off"])
        #expect(vetted.decisions == ["We agreed on 12%"])
        #expect(vetted.actions == [
            MeetingAction(text: "Send the quote by Friday", owner: "Budi"),
            MeetingAction(text: "Check the pilot", owner: nil),
        ])
        #expect(vetted.firings[.unsupportedNumber] == 1)
        #expect(vetted.firings[.duplicate] == 2)
        #expect(vetted.firings[.placeholder] == 1)
        #expect(vetted.firings[.ownerDropped] == 1)
    }

    @Test("vet keeps at most three points")
    func pointCap() {
        let vetted = MeetingNotesCheck.vet(
            points: ["Alpha topic came up", "Bravo topic came up", "Charlie topic came up", "Delta topic came up"],
            decisions: [], actions: [], source: "", earlier: []
        )
        #expect(vetted.points.count == 3)
    }

    // MARK: Summary

    @Test("A clean recap passes unchanged")
    func summaryPasses() throws {
        let basis = "Northwind asked for 15% off.\nWe agreed on 12%."
        let verdict = MeetingNotesCheck.vetSummary("Northwind asked for 15% off. The team agreed on 12%.", basis: basis, wordLimit: 120)
        #expect(try verdict.result.get() == "Northwind asked for 15% off. The team agreed on 12%.")
        #expect(verdict.firings.isEmpty)
    }

    @Test("A recap with a figure in neither the old recap nor the card is rejected")
    func summaryNumber() {
        let verdict = MeetingNotesCheck.vetSummary("Northwind asked for 18% off.", basis: "Northwind asked for 15% off.", wordLimit: 120)
        #expect(throws: MeetingNotesFailure.inventedNumber) { try verdict.result.get() }
        #expect(verdict.firings[.summaryNumber] == 1)
    }

    @Test("A recap that changed language is rejected")
    func summaryLanguage() {
        let basis = "Kita sepakat untuk memakai vendor Northwind dan anggarannya akan dibahas lagi dengan tim minggu depan."
        let english = "The team agreed that they would use the Northwind vendor and that the budget will be discussed with the team next week."
        let verdict = MeetingNotesCheck.vetSummary(english, basis: basis, wordLimit: 120)
        #expect(throws: MeetingNotesFailure.languageDrifted) { try verdict.result.get() }
        #expect(verdict.firings[.languageDrift] == 1)
    }

    @Test("Preambles, bullets, emphasis and wrapping quotes are removed")
    func summaryTidy() {
        let raw = "Here is the updated recap:\n- **Northwind** asked for a discount.\n- The team agreed to respond."
        #expect(MeetingNotesCheck.tidySummary(raw) == "Northwind asked for a discount. The team agreed to respond.")
        #expect(MeetingNotesCheck.tidySummary("\"We met.\"") == "We met.")
    }

    @Test("An empty recap is a failure, not an empty summary")
    func summaryEmpty() {
        let verdict = MeetingNotesCheck.vetSummary("  \n ", basis: "x", wordLimit: 120)
        #expect(throws: MeetingNotesFailure.self) { try verdict.result.get() }
    }

    @Test("A long recap fails a first attempt, so the model is asked again, and is cut on the last")
    func summaryTrim() throws {
        let sentence = "The team discussed the Northwind renewal in some detail today."  // 10 words
        let raw = Array(repeating: sentence, count: 15).joined(separator: " ")
        let first = MeetingNotesCheck.vetSummary(raw, basis: sentence, wordLimit: 120, finalAttempt: false)
        #expect(throws: MeetingNotesFailure.self) { try first.result.get() }
        #expect(first.firings[.summaryTrimmed] == 1)

        let last = MeetingNotesCheck.vetSummary(raw, basis: sentence, wordLimit: 120, finalAttempt: true)
        let summary = try last.result.get()
        #expect(summary.split(separator: " ").count == 120)
        #expect(summary.hasSuffix("today."))
        #expect(last.firings[.summaryTrimmed] == 1)
    }

    @Test("Trimming keeps the opening sentence and the newest, and drops the oldest middle")
    func trimKeepsNewest() {
        let text = "We met about Contoso. Alpha was old news. Bravo was older news. Charlie is the newest point."
        // 4 + 4 + 4 + 5 words; a limit of 10 fits the opening and the newest only.
        #expect(MeetingNotesCheck.trimmed(text, toWords: 10) == "We met about Contoso. Charlie is the newest point.")
        #expect(MeetingNotesCheck.trimmed(text, toWords: 13) == "We met about Contoso. Bravo was older news. Charlie is the newest point.")
        #expect(MeetingNotesCheck.trimmed(text, toWords: 40) == text)
    }

    @Test("A single sentence past the limit is cut at the limit and marked")
    func trimOneSentence() {
        let raw = Array(repeating: "word", count: 30).joined(separator: " ") + "."
        let cut = MeetingNotesCheck.trimmed(raw, toWords: 10)
        #expect(cut.hasSuffix("…"))
        #expect(cut.split(separator: " ").count == 10)
    }

    @Test("A decimal point does not end a sentence")
    func decimalSentences() {
        #expect(MeetingNotesCheck.sentences(in: "It costs 2.5 million. Approved!") == ["It costs 2.5 million.", "Approved!"])
    }

    // MARK: Prompts and sentences

    @Test("The card prompt lists the stretch as [mm:ss] Speaker lines after what is already noted")
    func cardPrompt() {
        let lines = [
            MeetingLine(speaker: .others, start: 20, end: 30, text: " Northwind wants a discount. "),
            MeetingLine(speaker: .me, start: 75, end: 80, text: "Our floor is ten percent."),
        ]
        let prompt = MeetingNotesWriter.cardPrompt(lines: lines, alreadyNoted: ["Renewal is due"], title: "Contoso sync", language: "English")
        #expect(prompt.contains("Meeting: Contoso sync"))
        #expect(prompt.contains("Language: English"))
        #expect(prompt.contains("- Renewal is due"))
        #expect(prompt.contains("[00:20] Them: Northwind wants a discount.\n[01:15] You: Our floor is ten percent."))
        let bare = MeetingNotesWriter.cardPrompt(lines: lines, alreadyNoted: [], title: "", language: "English")
        #expect(!bare.contains("Already noted"))
        #expect(!bare.contains("Meeting:"))
    }

    @Test("The summary prompt carries the card under headings in the meeting's language, owner first")
    func summaryPrompt() {
        let card = MeetingCard(
            from: 0, to: 60, points: ["Anggaran dibahas"], decisions: ["Pakai Northwind"],
            actions: [MeetingAction(text: "kirim kontrak", owner: "Budi"), MeetingAction(text: "cek jadwal")]
        )
        let id = MeetingNotesWriter.summaryPrompt(previous: "", card: card, localeIdentifier: "id-ID")
        #expect(id == """
            Bahasa: Indonesia

            Catatan baru:
            Dibahas:
            - Anggaran dibahas
            Diputuskan:
            - Pakai Northwind
            Akan dikerjakan:
            - Budi: kirim kontrak
            - cek jadwal
            """)

        let en = MeetingNotesWriter.summaryPrompt(previous: "We met.", card: MeetingCard(from: 0, to: 1, points: ["Budget"]), localeIdentifier: "en-US")
        #expect(en == "Language: English\n\nRecap so far:\nWe met.\n\nNew notes:\nDiscussed:\n- Budget")
    }

    @Test("Instructions stay at three sentences")
    func instructionLength() {
        for text in [MeetingNotesWriter.cardInstructions, MeetingNotesWriter.summaryInstructions] {
            #expect(MeetingNotesCheck.sentences(in: text).count == 3)
        }
    }

    @Test("Language names are English names of the locale's language")
    func languageNames() {
        #expect(MeetingNotesWriter.languageName(for: "id-ID") == "Indonesian")
        #expect(MeetingNotesWriter.languageName(for: "en-US") == "English")
    }

    @Test("Every failure has a sentence and none quotes a framework type")
    func failureSentences() {
        let all: [MeetingNotesFailure] = [
            .nothingToWrite, .modelUnavailable("x"), .tooLong, .declined, .languageDrifted, .inventedNumber, .failed("y"),
        ]
        for failure in all {
            let sentence = failure.errorDescription ?? ""
            #expect(!sentence.isEmpty)
            #expect(!sentence.contains("Error"))
        }
        #expect(MeetingNotesWriter.failure(for: CocoaError(.fileNoSuchFile)).errorDescription?.contains("Cocoa") == false)
        for reason in SystemLanguageModelUnavailableReasonProbe.allCases {
            #expect(!MeetingNotesWriter.unavailableSentence(for: reason.reason).isEmpty)
        }
    }

    @Test("An empty stretch never reaches the model")
    func nothingToWrite() async {
        let writer = MeetingNotesWriter()
        await #expect(throws: MeetingNotesFailure.nothingToWrite) {
            _ = try await writer.card(for: [MeetingLine(speaker: .me, start: 0, end: 1, text: " ")], earlier: [], title: "", localeIdentifier: "en-US")
        }
    }

    @Test("An empty card leaves the summary as it was without calling the model")
    func emptyCardSummary() async throws {
        let writer = MeetingNotesWriter()
        let summary = try await writer.updatedSummary(previous: " We met. ", adding: MeetingCard(from: 0, to: 1), localeIdentifier: "en-US")
        #expect(summary == "We met.")
        #expect(await writer.lastReport == nil)
    }
}
