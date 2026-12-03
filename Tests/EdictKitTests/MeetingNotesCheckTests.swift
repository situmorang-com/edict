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

    @Test("Clean key points pass unchanged")
    func highlightsPass() throws {
        let basis = "Northwind asked for 15% off.\nWe agreed on 12%."
        let verdict = MeetingNotesCheck.vetHighlights(
            ["Northwind asked for 15% off.", "- The team agreed on 12%."], basis: basis, limit: 5, wordLimit: 30
        )
        #expect(try verdict.result.get() == ["Northwind asked for 15% off.", "The team agreed on 12%."])
        #expect(verdict.firings.isEmpty)
    }

    @Test("A key point with a figure the notes do not hold is dropped, and the others stand")
    func highlightsNumber() throws {
        let verdict = MeetingNotesCheck.vetHighlights(
            ["Northwind asked for 18% off.", "The renewal was discussed."], basis: "Northwind asked for 15% off the renewal.",
            limit: 5, wordLimit: 30
        )
        #expect(try verdict.result.get() == ["The renewal was discussed."])
        #expect(verdict.firings[.summaryNumber] == 1)
        // Nothing left is a failure, so the caller keeps the points it had.
        let none = MeetingNotesCheck.vetHighlights(["Northwind asked for 18% off."], basis: "Northwind asked for 15% off.", limit: 5, wordLimit: 30)
        #expect(throws: MeetingNotesFailure.inventedNumber) { try none.result.get() }
    }

    @Test("Key points that changed language are rejected")
    func highlightsLanguage() {
        let basis = "Kita sepakat untuk memakai vendor Northwind dan anggarannya akan dibahas lagi dengan tim minggu depan."
        let english = ["The team agreed that they would use the Northwind vendor.", "The budget will be discussed with the team next week."]
        let verdict = MeetingNotesCheck.vetHighlights(english, basis: basis, limit: 5, wordLimit: 30)
        #expect(throws: MeetingNotesFailure.languageDrifted) { try verdict.result.get() }
        #expect(verdict.firings[.languageDrift] == 1)
    }

    @Test("Key points: repeats go, the count is capped, a paragraph is read as its sentences")
    func highlightsShape() throws {
        let many = [
            "Northwind asked for a discount on the renewal.", "The pilot starts in March with two sites.",
            "Budi sends the revised contract.", "Training is planned for the finance team.",
            "The invoice format changes next quarter.", "Contoso wants weekly status calls.",
            "Hardware delivery slipped by a month.", "The steering committee meets in January.",
        ]
        let capped = try MeetingNotesCheck.vetHighlights(many, basis: many.joined(separator: " "), limit: 5, wordLimit: 30).result.get()
        #expect(capped.count == 5)

        let twice = MeetingNotesCheck.vetHighlights(
            ["Northwind wants the renewal quote.", "Northwind wants the renewal quote"], basis: "Northwind wants the renewal quote.", limit: 5, wordLimit: 30
        )
        #expect(try twice.result.get().count == 1)
        #expect(twice.firings[.duplicate] == 1)

        let paragraph = try MeetingNotesCheck.vetHighlights(
            ["Northwind wants the renewal quote. Contoso will reply about the discount."],
            basis: "Northwind wants the renewal quote. Contoso will reply about the discount.", limit: 5, wordLimit: 30
        ).result.get()
        #expect(paragraph == ["Northwind wants the renewal quote.", "Contoso will reply about the discount."])

        let empty = MeetingNotesCheck.vetHighlights(["  ", "\n"], basis: "x", limit: 5, wordLimit: 30)
        #expect(throws: MeetingNotesFailure.self) { try empty.result.get() }

        let long = Array(repeating: "word", count: 40).joined(separator: " ")
        let cut = MeetingNotesCheck.vetHighlights([long], basis: long, limit: 5, wordLimit: 30)
        #expect(try cut.result.get().first?.split(separator: " ").count == 30)
        #expect(cut.firings[.summaryTrimmed] == 1)
    }

    @Test("Preambles, bullets, emphasis and wrapping quotes are removed")
    func summaryTidy() {
        let raw = "Here is the updated recap:\n- **Northwind** asked for a discount.\n- The team agreed to respond."
        #expect(MeetingNotesCheck.tidySummary(raw) == "Northwind asked for a discount. The team agreed to respond.")
        #expect(MeetingNotesCheck.tidySummary("\"We met.\"") == "We met.")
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

    @Test("The card prompt lists the stretch as [mm:ss] Speaker lines, and nothing an earlier card holds")
    func cardPrompt() {
        let lines = [
            MeetingLine(speaker: .others, start: 20, end: 30, text: " Northwind wants a discount. "),
            MeetingLine(speaker: .me, start: 75, end: 80, text: "Our floor is ten percent."),
        ]
        let prompt = MeetingNotesWriter.cardPrompt(lines: lines, title: "Contoso sync", language: "English")
        #expect(prompt == """
            Meeting: Contoso sync

            Language: English

            Transcript:
            [00:20] Them: Northwind wants a discount.
            [01:15] You: Our floor is ten percent.
            """)
        let bare = MeetingNotesWriter.cardPrompt(lines: lines, title: "", language: "English")
        #expect(!bare.contains("Meeting:"))
    }

    @Test("The topic prompt carries each card's notes under its time, in the meeting's words for them, owner first")
    func topicPrompt() {
        let cards = [
            MeetingCard(from: 0, to: 60, points: ["Anggaran dibahas"], decisions: ["Pakai Northwind"]),
            MeetingCard(from: 125, to: 240, actions: [MeetingAction(text: "kirim kontrak", owner: "Budi"), MeetingAction(text: "cek jadwal")]),
        ]
        let id = MeetingNotesWriter.topicPrompt(cards: cards, title: "Rapat Contoso", labels: .init(localeIdentifier: "id-ID"))
        #expect(id == """
            Rapat: Rapat Contoso

            Bahasa: Indonesia

            Catatan:
            [00:00]
            - Anggaran dibahas
            - Diputuskan: Pakai Northwind
            [02:05]
            - Akan dikerjakan: Budi: kirim kontrak
            - Akan dikerjakan: cek jadwal
            """)
        let en = MeetingNotesWriter.topicPrompt(cards: [cards[0]], title: " ", labels: .init(localeIdentifier: "en-US"))
        #expect(en == "Language: English\n\nNotes:\n[00:00]\n- Anggaran dibahas\n- Decided: Pakai Northwind")
    }

    @Test("The overview prompt carries every topic with all its points, then the lists, owner first")
    func overviewPrompt() {
        let topics = [
            MeetingTopic(title: "Discount", from: 0, to: 120, points: ["Northwind asked for fifteen percent.", "Twelve was agreed.", "A third point."]),
            MeetingTopic(title: "", from: 120, to: 240, points: ["The pilot starts in March."]),
        ]
        let prompt = MeetingNotesWriter.overviewPrompt(
            title: "Northwind renewal", topics: topics, decisions: ["Offer twelve percent"],
            followUps: [MeetingAction(text: "send the quote", owner: "Budi"), MeetingAction(text: "book the room")],
            localeIdentifier: "en-US"
        )
        #expect(prompt == """
            Language: English

            Meeting: Northwind renewal

            Discussed:
            Discount:
            - Northwind asked for fifteen percent.
            - Twelve was agreed.
            - A third point.
            - The pilot starts in March.

            Decided:
            - Offer twelve percent

            Will do:
            - Budi: send the quote
            - book the room
            """)
        let bare = MeetingNotesWriter.overviewPrompt(title: "", topics: [topics[1]], decisions: [], followUps: [], localeIdentifier: "id-ID")
        #expect(bare == "Bahasa: Indonesia\n\nDibahas:\n- The pilot starts in March.")
    }

    @Test("Instructions stay at three sentences")
    func instructionLength() {
        let all = [
            MeetingNotesWriter.cardInstructions, MeetingNotesWriter.topicInstructions, MeetingNotesWriter.overviewInstructions,
            MeetingNotesWriter.liveOverviewInstructions,
        ]
        for text in all {
            #expect(MeetingNotesCheck.sentences(in: text).count == 3)
        }
    }

    // MARK: - Topic

    @Test("A topic keeps only points its notes support, each once, and at most the limit")
    func vetTopic() {
        let basis = "Northwind asked for fifteen percent\nDecided: offer 12%"
        let vetted = MeetingNotesCheck.vetTopic(
            title: "**Northwind discount.**",
            points: [
                "- Northwind asked for fifteen percent.", "Northwind asked for fifteen percent", "None",
                "The discount is capped at 20%.", "Twelve percent was agreed.", "A third point stands.", "A fourth is over the limit.",
            ],
            basis: basis, limit: 3
        )
        #expect(vetted.title == "Northwind discount")
        #expect(vetted.points == ["Northwind asked for fifteen percent.", "Twelve percent was agreed.", "A third point stands."])
        #expect(vetted.firings[.duplicate] == 1)
        #expect(vetted.firings[.placeholder] == 1)
        #expect(vetted.firings[.unsupportedNumber] == 1)
        #expect(vetted.firings[.titleDropped] == nil)
    }

    @Test("A title that is a sentence, a placeholder or carries a figure nobody said is left off")
    func titles() {
        func title(_ raw: String) -> String { MeetingNotesCheck.vetTopic(title: raw, points: ["A point."], basis: "offer 12%", limit: 5).title }
        #expect(title("Discount for Northwind") == "Discount for Northwind")
        #expect(title("\"Discount:\"") == "Discount")
        #expect(title("Discount of 12%") == "Discount of 12%")
        #expect(title("Discount of 30%") == "")
        #expect(title("None") == "")
        #expect(title("In this part the people in the meeting talked about the discount") == "")
        #expect(title("Discount\nand a second line") == "Discount")
        let dropped = MeetingNotesCheck.vetTopic(title: "None", points: [], basis: "", limit: 5)
        #expect(dropped.firings[.titleDropped] == 1)
        #expect(MeetingNotesCheck.vetTopic(title: " ", points: [], basis: "", limit: 5).firings[.titleDropped] == nil)
    }

    // MARK: - Said, or only noted

    /// The briefing's last subject, where the three real tasks are, and its rules.
    private static let said = MeetingBriefingFixture.stretches[4...].flatMap { $0.map(\.text) }.flatMap(MeetingOutline.sentences(in:))
    private static let source = MeetingBriefingFixture.stretches[4...].flatMap { $0.map(\.text) }.joined(separator: "\n")

    @Test("A task is one someone took on, was asked to do or was named for", arguments: [
        "Send the Indonesia rate card by Friday",
        "Nominate the two customers in the portal this week",
        "Check whether training counts as a funded service",
    ])
    func committed(task: String) {
        #expect(MeetingNotesCheck.isCommitted(task, in: Self.said, source: Self.source))
    }

    @Test("A rule that was only explained is not a task", arguments: [
        "Upload proof of execution after delivery",
        "Screenshots must show the tenant name",
        "Invoice only after the milestone date has passed",
        "Submit the claim within forty-five days of delivery",
        // "Please size the budget with the pre-approved rates": asked of everyone, for always.
        "Size the budget with the pre-approved rates in both nominations",
        "Something nobody mentioned at all",
    ])
    func notCommitted(rule: String) {
        #expect(!MeetingNotesCheck.isCommitted(rule, in: Self.said, source: Self.source))
    }

    @Test("Taking something on is heard in Indonesian too")
    func committedIndonesian() {
        let said = [
            "Jadi anggaran untuk proyek Contoso tahun depan kira-kira lima belas juta per bulan.",
            "Oke, nanti Budi Santoso yang kirim kontraknya ke Northwind minggu depan.",
            "Saya juga akan cek jadwal pelatihan untuk tim.",
            "Server lama harus dimatikan setelah migrasi selesai.",
        ]
        let source = said.joined(separator: "\n")
        #expect(MeetingNotesCheck.isCommitted("Mengirimkan kontrak ke Northwind", in: said, source: source))
        #expect(MeetingNotesCheck.isCommitted("Memeriksa jadwal pelatihan untuk tim", in: said, source: source))
        #expect(!MeetingNotesCheck.isCommitted("Server lama dimatikan setelah migrasi", in: said, source: source))
    }

    @Test("How a task was taken on: by the speaker, by request, by name, by a flag, or by 'we' with a date")
    func commitmentKinds() {
        func kind(_ sentence: String) -> MeetingNotesCheck.Commitment? { MeetingNotesCheck.commitment(in: sentence, source: sentence + " We met Budi there.") }
        #expect(kind("I'll send the revised quote to Northwind.") == .own)
        #expect(kind("Let me check with the team and get back to you.") == .own)
        #expect(kind("Nanti saya kirim kontraknya.") == .own)
        #expect(kind("Could you send me the deck?") == .asked)
        #expect(kind("And then Budi will check the warehouse.") == .named)
        #expect(kind("That is an action item for the next call.") == .flagged)
        #expect(kind("We'll send the quote by Friday.") == .dated)
        #expect(kind("Please confirm the storage this week.") == .dated)
        // Said about how things work, or about the talk itself: nobody is taking anything on.
        #expect(kind("We will review each nomination within three working days.") == nil)
        #expect(kind("Please make sure the screenshots show the tenant name.") == nil)
        #expect(kind("I'll walk you through the nomination process.") == nil)
        #expect(kind("Let me share my screen.") == nil)
        #expect(kind("Let me know if you have questions.") == nil)
        #expect(kind("Can you hear me okay?") == nil)
        #expect(kind("You need to upload proof of execution after delivery.") == nil)
        #expect(kind("As a partner I have to submit the claim myself.") == nil)
        #expect(kind("I need to check that with finance before Friday.") == .dated)
        // Asked to be told something afterwards, and offers to come back: follow-ups with no day named.
        #expect(kind("Please just let me know how much the dedicated service is going to be.") == .asked)
        #expect(kind("Kabari saya kalau kontraknya sudah siap.") == .asked)
        #expect(kind("Maybe I can just contact you again for that.") == .own)
        #expect(kind("We need to clear it internally and then come back to you.") == .flagged)
        #expect(kind("Let us know if there is anything else.") == nil)
        #expect(kind("I can see the slide now.") == nil)
    }

    @Test("A task that does not say what is not a task")
    func vagueTask() {
        #expect(MeetingNotesCheck.isVagueTask("check that") && MeetingNotesCheck.isVagueTask("Send it.") && MeetingNotesCheck.isVagueTask("Kirim itu"))
        #expect(!MeetingNotesCheck.isVagueTask("Send the contract") && !MeetingNotesCheck.isVagueTask("Check that the screenshots show the tenant"))
        let vetted = MeetingNotesCheck.vet(
            points: [], decisions: [], actions: [MeetingAction(text: "check that"), MeetingAction(text: "Send the revised quote")],
            source: "Okay, I will check that. I'll send the revised quote.", earlier: [],
            said: ["Okay, I will check that.", "I'll send the revised quote."]
        )
        #expect(vetted.actions.map(\.text) == ["Send the revised quote"])
        #expect(!vetted.points.contains("check that"))
    }

    @Test("A name given a task counts only when it is a name")
    func assignment() {
        let said = ["Payment will follow about sixty days after the invoice.", "Then I asked Budi about it.", "Budi to draft the announcement."]
        let source = said.joined(separator: " ")
        #expect(!MeetingNotesCheck.isCommitted("Payment follows sixty days after the invoice", in: said, source: source), "Payment is not a person")
        #expect(MeetingNotesCheck.isCommitted("Draft the announcement", in: said, source: source))
    }

    @Test("A decision is one somebody agreed to")
    func agreed() {
        let said = MeetingNotesFixtures.english.map(\.text).flatMap(MeetingOutline.sentences(in:))
        #expect(MeetingNotesCheck.isAgreed("Offer twelve percent and nothing lower", in: said))
        #expect(!MeetingNotesCheck.isAgreed("The Northwind renewal is due at the end of January", in: said))
        #expect(!MeetingNotesCheck.isAgreed("A customer cannot have two funded engagements at the same time", in: Self.said))
        // How a rule talks about agreeing and deciding is not people agreeing.
        let rule = ["The customer has to agree to the terms before the deal is registered.", "A decision is needed within thirty days."]
        #expect(!MeetingNotesCheck.isAgreed("The customer agrees to the terms before the deal is registered", in: rule))
        // The proposal and the "agreed" are neighbours, said by different people.
        let two = ["Could we move Surabaya to the second week of January?", "That works if the hardware can stay in your warehouse."]
        #expect(MeetingNotesCheck.isAgreed("Surabaya moves to the second week of January", in: two))
    }

    @Test("A task nobody took on and a decision nobody agreed to are kept as points")
    func demoted() {
        let lines = MeetingBriefingFixture.stretches[6].map(\.text) + MeetingBriefingFixture.stretches[4].map(\.text)
        let vetted = MeetingNotesCheck.vet(
            points: ["The budget is sized with pre-approved rates."],
            decisions: ["Proof of execution means the signed completion form, the minutes and screenshots"],
            actions: [
                MeetingAction(text: "Send the Indonesia rate card by Friday", owner: "Budi Santoso"),
                MeetingAction(text: "Upload proof of execution after delivery"),
            ],
            source: lines.joined(separator: "\n"), earlier: [], said: lines
        )
        // The day comes from the sentence that took it on; nobody is given as having taken it on,
        // because this call was not told who said which line.
        #expect(vetted.actions == [MeetingAction(text: "Send the Indonesia rate card by Friday", owner: "Budi Santoso", due: "by Friday")])
        #expect(vetted.decisions.isEmpty)
        #expect(vetted.points == [
            "The budget is sized with pre-approved rates.",
            "Proof of execution means the signed completion form, the minutes and screenshots",
            "Upload proof of execution after delivery",
        ])
        #expect(vetted.firings[.notCommitted] == 1)
        #expect(vetted.firings[.notAgreed] == 1)
        // Without the stretch nothing is asked of them: the older callers and their three points.
        let plain = MeetingNotesCheck.vet(points: ["a b c", "d e f", "g h i", "j k l"], decisions: ["Unagreed thing"], actions: [], source: "", earlier: [])
        #expect(plain.decisions == ["Unagreed thing"])
        #expect(plain.points.count == 3)
    }

    @Test("A task keeps an owner only when the name is where the task was said")
    func ownerNearTask() {
        let lines = MeetingBriefingFixture.stretches[6].map(\.text) + MeetingBriefingFixture.stretches[7].map(\.text)
        let vetted = MeetingNotesCheck.vet(
            points: [], decisions: [],
            actions: [
                MeetingAction(text: "Nominate the two customers in the portal this week", owner: "Budi"),
                MeetingAction(text: "Check whether training counts as a funded service", owner: "Budi"),
                MeetingAction(text: "Send the Indonesia rate card by Friday", owner: "Budi Santoso"),
            ],
            source: lines.joined(separator: "\n"), earlier: [], said: lines
        )
        #expect(vetted.actions.map(\.owner) == [nil, "Budi", "Budi Santoso"])

        // A name the model left out is taken from the sentence the task was said in.
        let filled = MeetingNotesCheck.vet(
            points: [], decisions: [],
            actions: [MeetingAction(text: "Check whether training counts as a funded service"), MeetingAction(text: "Send the Indonesia rate card by Friday")],
            source: lines.joined(separator: "\n"), earlier: [], said: lines
        )
        // "I will ask Budi Santoso to send…" is the speaker's to do; it names nobody as the doer.
        #expect(filled.actions.map(\.owner) == ["Budi", nil])

        // The whole briefing as one stretch, as the after-call pass sees it: the nomination is not
        // Budi's because the rate card, two sentences earlier, was asked of him.
        let whole = MeetingBriefingFixture.lines.map(\.text)
        let far = MeetingNotesCheck.vet(
            points: [], decisions: [],
            actions: [MeetingAction(text: "Nominate two customers using the pre-approved rates from the rate card", owner: "Budi Santoso")],
            source: whole.joined(separator: "\n"), earlier: [], said: whole
        )
        #expect(far.actions.map(\.owner) == [nil])
    }

    @Test("A company is not a person to give a task to")
    func assignee() {
        let source = "We met Budi Santoso at Northwind in Jakarta. Northwind will pay within sixty days. And Budi will check the warehouse."
        #expect(MeetingNotesCheck.assignee(in: "And Budi will check the warehouse.", source: source) == "Budi")
        #expect(MeetingNotesCheck.assignee(in: "Northwind will pay within sixty days.", source: source) == nil)
        #expect(MeetingNotesCheck.assignee(in: "Payment will follow.", source: source) == nil)
    }

    @Test("The label the notes put before a decision or a task is taken off a topic's point")
    func unlabelled() {
        let id = MeetingNotesWriter.NoteLabels(localeIdentifier: "id-ID")
        #expect(id.unlabelled("Akan dikerjakan: mengirimkan kontrak ke Northwind.") == "Mengirimkan kontrak ke Northwind.")
        #expect(id.unlabelled("Anggaran dibahas") == "Anggaran dibahas")
        let en = MeetingNotesWriter.NoteLabels(localeIdentifier: "en-US")
        #expect(en.unlabelled("decided: offer twelve percent") == "Offer twelve percent")
        #expect(en.unlabelled("Will do: Budi: send the quote") == "Budi: send the quote")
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

    @Test("What needs no model is answered without it")
    func withoutTheModel() async throws {
        let writer = MeetingNotesWriter()
        #expect(try await writer.topic(from: [MeetingCard(from: 0, to: 1)], title: "", localeIdentifier: "en-US") == nil)
        #expect(try await writer.overview(title: "", topics: [], decisions: [], followUps: [], localeIdentifier: "en-US", finished: true) == "")
        let notes = try await writer.notes(
            cards: [MeetingCard(from: 0, to: 1)], lines: [], title: "", localeIdentifier: "en-US", duration: 60,
            stage: .closed, previousOverview: "We met."
        )
        #expect(notes.overview == "We met.")
        #expect(notes.topics.isEmpty)
        #expect(await writer.lastReport == nil)
    }
}
