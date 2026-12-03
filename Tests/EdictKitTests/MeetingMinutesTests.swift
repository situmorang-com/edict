import Foundation
import Testing
@testable import EdictKit

@Suite("Meeting minutes — an action item's owner and date, and the layout")
struct MeetingMinutesTests {

    private static let utc = TimeZone(identifier: "UTC")!
    /// Monday 30 November 2026, 14:05 UTC.
    private static let monday = Date(timeIntervalSince1970: 1_796_047_500)

    // MARK: Due

    @Test("A time to have it done by is found in the words, the most exact first", arguments: [
        ("I'll send the revised quote by Thursday.", "by Thursday"),
        ("We'll have it ready before Friday, I think.", "before Friday"),
        ("Let me check and I will confirm tomorrow.", "tomorrow"),
        ("I'll get back to you by the end of the week.", "by the end of the week"),
        ("Can you send me the deck this week?", "this week"),
        ("I'll email it after the call.", "after the call"),
        ("Saya akan kirim kontraknya paling lambat Kamis.", "paling lambat Kamis"),
        ("Nanti saya cek besok ya.", "besok"),
        ("Saya kabari minggu depan.", "minggu depan"),
        ("Kami kirim sebelum hari Jumat.", "sebelum hari Jumat"),
    ])
    func said(sentence: String, expected: String) {
        #expect(MeetingDue.said(in: sentence) == expected)
    }

    @Test("A sentence that names no time gives none")
    func saidNothing() {
        #expect(MeetingDue.said(in: "I'll send you the revised quote.") == nil)
        #expect(MeetingDue.said(in: "The Thursday session went well.") == nil)
        #expect(MeetingDue.said(in: "Minggu lalu kami sudah kirim.") == nil)
        #expect(MeetingDue.said(in: "") == nil)
    }

    @Test("A weekday is the next one after the meeting; a span of time is no date")
    func date() throws {
        func day(_ said: String) -> String? {
            MeetingDue.date(for: said, meetingDate: Self.monday, timeZone: Self.utc).map {
                ISO8601DateFormatter.string(from: $0, timeZone: Self.utc, formatOptions: [.withFullDate])
            }
        }
        #expect(day("by Thursday") == "2026-12-03")
        #expect(day("before Friday") == "2026-12-04")
        // Said on a Monday, "on Monday" is a week away, not today.
        #expect(day("on Monday") == "2026-12-07")
        #expect(day("tomorrow") == "2026-12-01")
        #expect(day("by tomorrow") == "2026-12-01")
        #expect(day("today") == "2026-11-30")
        #expect(day("besok") == "2026-12-01")
        #expect(day("lusa") == "2026-12-02")
        #expect(day("paling lambat Kamis") == "2026-12-03")
        #expect(day("sebelum hari Jumat") == "2026-12-04")
        #expect(day("hari Minggu") == "2026-12-06")
        // People mean both the coming Friday and the one after.
        #expect(day("next Friday") == nil)
        #expect(day("this week") == nil)
        #expect(day("minggu depan") == nil)
        #expect(day("by the end of the week") == nil)
        #expect(day("after the call") == nil)
    }

    @Test("The label is a date where the words name a day, and the words where they do not")
    func label() {
        func label(_ said: String) -> String? { MeetingDue.label(for: said, meetingDate: Self.monday, timeZone: Self.utc) }
        #expect(label("by Thursday") == "due Thu 3 Dec")
        #expect(label("before Friday") == "before Fri 4 Dec")
        #expect(label("tomorrow") == "due Tue 1 Dec")
        #expect(label("this week") == "due this week")
        #expect(label("by the end of the week") == "due end of the week")
        #expect(label("next Friday") == "due next Friday")
        #expect(label("after the call") == "after the call")
        #expect(label("minggu depan") == "due minggu depan")
        #expect(label("  ") == nil)
    }

    // MARK: Whose it is

    @Test("An action item names its owner, else who took it on, else who asked, else says nobody was named")
    func detail() {
        func detail(_ action: MeetingAction, names: [String: String]? = nil) -> String {
            action.detail(names: names, meetingDate: Self.monday, timeZone: Self.utc)
        }
        #expect(detail(MeetingAction(text: "Send the quote", owner: "Budi Santoso", due: "by Thursday")) == "Budi Santoso · due Thu 3 Dec")
        #expect(detail(MeetingAction(text: "Send the quote", by: .init(side: .me))) == "You")
        #expect(detail(MeetingAction(text: "Send the quote", by: .init(side: .others), due: "this week")) == "Them · due this week")
        #expect(detail(MeetingAction(text: "Share the price list", askedBy: .init(side: .others))) == "Asked by Them")
        #expect(detail(MeetingAction(text: "Book the room")) == "Owner not named")
        #expect(detail(MeetingAction(text: "Book the room", due: "tomorrow")) == "Owner not named · due Tue 1 Dec")
        // A name that was said outranks whoever said the sentence.
        #expect(detail(MeetingAction(text: "Send the rate card", owner: "Budi", by: .init(side: .me))) == "Budi")
        // Once the user has named the voice, the action item carries the name.
        let names = ["B": "Budi Santoso"]
        #expect(detail(MeetingAction(text: "Send the quote", by: .init(side: .others, voice: "B")), names: names) == "Budi Santoso")
        #expect(detail(MeetingAction(text: "Send the quote", by: .init(side: .others, voice: "C")), names: names) == "Them")
        #expect(detail(MeetingAction(text: "Send it", askedBy: .init(side: .others, voice: "B")), names: names) == "Asked by Budi Santoso")
    }

    @Test("Whoever said they would do it took it on; whoever asked for it is who asked")
    func attribution() {
        let said = [
            "The quote needs the twenty extra licences on it.",
            "I'll send the revised quote by Thursday.",
            "Can you send me the training deck this week?",
            "Payment terms stay at thirty days.",
        ]
        let parties: [MeetingAction.Party] = [
            .init(side: .others, voice: "B"), .init(side: .me), .init(side: .others, voice: "B"), .init(side: .me),
        ]
        let vetted = MeetingNotesCheck.vet(
            points: [], decisions: [],
            actions: [MeetingAction(text: "Send the revised quote"), MeetingAction(text: "Send the training deck")],
            source: said.joined(separator: "\n"), earlier: [], said: said, parties: parties
        )
        #expect(vetted.actions == [
            MeetingAction(text: "Send the revised quote", by: .init(side: .me), due: "by Thursday"),
            MeetingAction(text: "Send the training deck", askedBy: .init(side: .others, voice: "B"), due: "this week"),
        ])
    }

    @Test("A short answer that takes the task on belongs to whoever answered")
    func attributionOfAReply() {
        let said = ["The deck still needs the pricing slide.", "I'll add it tonight."]
        let vetted = MeetingNotesCheck.vet(
            points: [], decisions: [], actions: [MeetingAction(text: "Add the pricing slide to the deck")],
            source: said.joined(separator: "\n"), earlier: [], said: said,
            parties: [.init(side: .others), .init(side: .me)]
        )
        #expect(vetted.actions == [MeetingAction(text: "Add the pricing slide to the deck", by: .init(side: .me), due: "tonight")])
    }

    @Test("Without knowing who said which line, nobody is given as having taken a task on")
    func attributionUnknown() {
        let said = ["I'll send the revised quote by Thursday."]
        let vetted = MeetingNotesCheck.vet(
            points: [], decisions: [], actions: [MeetingAction(text: "Send the revised quote")],
            source: said[0], earlier: [], said: said
        )
        #expect(vetted.actions == [MeetingAction(text: "Send the revised quote", due: "by Thursday")])
    }

    @Test("A meeting heard through the microphone alone does not know its sides")
    func sidesKnown() {
        var record = MeetingRecord(title: "In the room", app: .other, localeIdentifier: "en-US")
        record.lines = [MeetingLine(speaker: .me, start: 0, end: 4, text: "I'll send the quote.")]
        #expect(!record.sidesKnown)
        record.lines.append(MeetingLine(speaker: .others, start: 5, end: 9, text: "Thank you."))
        #expect(record.sidesKnown)
        // Only the others were heard: every line is theirs, and that much is known.
        record.lines = [MeetingLine(speaker: .others, start: 5, end: 9, text: "Thank you.")]
        #expect(record.sidesKnown)
    }

    @Test("A microphone that heard the call through the speakers does not know its sides either")
    func sidesUnknownWithEcho() {
        let said = [
            "The pilot is live at both Jakarta branches now.", "Support tickets fell by about a third last month.",
            "The Surabaya wave moves to the twelfth of January.", "Finance asked about the twenty extra licences.",
        ]
        var record = MeetingRecord(title: "On the speakers", app: .teams, localeIdentifier: "en-US")
        for (index, text) in said.enumerated() {
            let start = Double(index) * 10
            record.lines.append(MeetingLine(speaker: .others, start: start, end: start + 6, text: text))
            // The same words a moment later, as the microphone heard them out of the speakers.
            record.lines.append(MeetingLine(speaker: .me, start: start + 0.1, end: start + 6.1, text: text))
        }
        #expect(!record.sidesKnown)
        #expect(!record.accurateSidesKnown)
    }

    @Test("After-call voices are believed only when the user's share of the talk is about what it was live")
    func accurateSides() {
        func line(_ speaker: MeetingSpeaker, _ index: Int, voice: String? = nil) -> MeetingLine {
            MeetingLine(speaker: speaker, start: Double(index) * 10, end: Double(index) * 10 + 6,
                        text: "Line number \(index) of this meeting, said in full.", voice: voice)
        }
        var record = MeetingRecord(title: "Contoso weekly", app: .zoom, localeIdentifier: "en-US")
        record.lines = (0..<10).map { line($0 < 3 ? .me : .others, $0) }
        #expect(!record.accurateSidesKnown, "no after-call transcript yet")
        record.accurateLines = (0..<10).map { line($0 < 3 ? .me : .others, $0, voice: $0 < 3 ? "A" : "B") }
        #expect(record.accurateSidesKnown)
        // The speaker model gave the user every voice.
        record.accurateLines = (0..<10).map { line(.me, $0, voice: "A") }
        #expect(!record.accurateSidesKnown)
    }

    @Test("A repeat of a task brings what the first mention lacked")
    func merged() {
        let merged = MeetingOutline.merged([
            MeetingAction(text: "Run a trial migration on a copy of the data"),
            MeetingAction(text: "Run a trial migration on a copy of the data", by: .init(side: .others), due: "this week"),
            MeetingAction(text: "Run a trial migration on a copy of the data", by: .init(side: .me), due: "tomorrow"),
        ])
        #expect(merged == [MeetingAction(text: "Run a trial migration on a copy of the data", by: .init(side: .others), due: "this week")])
    }

    // MARK: A statement, or a command

    @Test("A bullet written as a command is told from one that states something", arguments: [
        ("Start implementation on the first of February.", true),
        ("Confirm the monthly cost with Northwind.", true),
        ("Clear internal systems before migration.", true),
        ("Send the revised quote by Thursday.", true),
        ("Kirim penawaran revisi paling lambat Kamis.", true),
        ("Pastikan gudang bisa menyimpan perangkat.", true),
        ("Start date is the first of February.", false),
        ("Set up costs are three million.", false),
        ("Review meetings move to Friday.", false),
        ("Test results were shared with Northwind.", false),
        ("Support tickets fell by about a third.", false),
        ("The Jakarta pilot is live at both branches.", false),
        ("Budi will send the contract.", false),
        ("Anggaran disetujui lima belas juta.", false),
    ])
    func instruction(item: String, expected: Bool) {
        #expect(MeetingNotesCheck.isInstruction(item) == expected)
    }

    @Test("A command in the summary is marked as a task on the list or as only discussed; a statement is left alone")
    func labelled() {
        let actions = [MeetingAction(text: "Clear the internal systems before migration"), MeetingAction(text: "Check the cost of the dedicated service")]
        func label(_ item: String) -> String {
            MeetingNotesCheck.labelled(item, discussed: "Discussed", toDo: "To do", actions: actions)
        }
        #expect(label("Start implementation on the first of February.") == "Discussed: start implementation on the first of February.")
        #expect(label("Discuss the implementation timeline in February.") == "Discussed: the implementation timeline in February.")
        #expect(label("Check the cost of the dedicated service.") == "To do: check the cost of the dedicated service.")
        // Two tasks in one bullet, opening with a word the tagger takes for an adjective.
        #expect(label("Clear the internal systems before migration and check the cost of the dedicated service.")
            == "To do: clear the internal systems before migration and check the cost of the dedicated service.")
        // A verb no list holds, but the very one its action item opens with.
        #expect(MeetingNotesCheck.labelled(
            "Benchmark the two storage vendors on price before the pilot.", discussed: "Discussed", toDo: "To do",
            actions: [MeetingAction(text: "Benchmark the two storage vendors on price")]
        ) == "To do: benchmark the two storage vendors on price before the pilot.")
        #expect(label("Northwind asked for a reservation of one year.") == "Northwind asked for a reservation of one year.")
        #expect(label("Budi will check the cost of the dedicated service.") == "Budi will check the cost of the dedicated service.")
        #expect(MeetingNotesCheck.labelled("Kirim penawaran revisi.", discussed: "Dibahas", toDo: "Tindak lanjut", actions: [])
            == "Dibahas: kirim penawaran revisi.")
    }

    @Test("A task nobody took on, written as a command, is kept on the card as only discussed")
    func demotedCommand() {
        let said = ["We could start the implementation on the first of February.", "The yearly reservation is cheaper."]
        let vetted = MeetingNotesCheck.vet(
            points: ["A yearly reservation is cheaper."], decisions: ["Start the implementation on the first of February"], actions: [],
            source: said.joined(separator: "\n"), earlier: [], said: said, discussedLabel: "Discussed"
        )
        #expect(vetted.decisions.isEmpty)
        #expect(vetted.points == ["A yearly reservation is cheaper.", "Discussed: start the implementation on the first of February"])
    }

    // MARK: Layout

    @Test("An empty section says so, and a call heard from one side says that too")
    func markdownOfHalfACall() {
        var record = MeetingRecord(
            title: "Northwind pricing", app: .whatsapp, startedAt: Self.monday, endedAt: Self.monday.addingTimeInterval(540),
            localeIdentifier: "en-US"
        )
        record.lines = (0..<6).map {
            MeetingLine(speaker: .others, start: Double($0) * 5, end: Double($0) * 5 + 4, text: "Line number \($0).")
        }
        record.notes = MeetingNotes(
            overview: "Northwind asked what the yearly reservation costs.",
            topics: [MeetingTopic(title: "Pricing", from: 0, to: 540, points: ["Northwind asked what the yearly reservation costs."])],
            stage: .closed
        )
        let md = MeetingStore.markdown(record, timeZone: Self.utc)
        #expect(md.hasPrefix("""
            # Northwind pricing

            - **Date:** Monday 30 November 2026
            - **Time:** 14:05–14:14 (9 min)
            - **Held on:** WhatsApp

            Notes written on this Mac from the live transcript. Only the other side of the call was recorded.

            ## Summary

            - Northwind asked what the yearly reservation costs.

            ## Decisions

            None recorded.

            ## Action items

            None recorded.

            ## Discussed

            ### Pricing (00:00–09:00)

            """))
    }

    @Test("Present lists the voices that have been given a name, the user first")
    func present() {
        var record = MeetingRecord(title: "Contoso weekly", app: .zoom, localeIdentifier: "en-US")
        record.lines = [MeetingLine(speaker: .me, start: 0, end: 4, text: "Morning.")]
        record.accurateLines = [
            MeetingLine(speaker: .others, start: 5, end: 9, text: "Good morning.", voice: "B"),
            MeetingLine(speaker: .me, start: 0, end: 4, text: "Morning.", voice: "A"),
            MeetingLine(speaker: .others, start: 10, end: 14, text: "Shall we start?", voice: "C"),
        ]
        #expect(MeetingMinutes.present(record).isEmpty)
        record.speakerNames = ["B": "Budi Santoso"]
        #expect(MeetingMinutes.present(record) == ["You", "Budi Santoso"])
        record.speakerNames = ["A": "Sari Dewi", "B": "Budi Santoso"]
        #expect(MeetingMinutes.present(record) == ["Sari Dewi", "Budi Santoso"])
        let md = MeetingStore.markdown(record, timeZone: Self.utc)
        #expect(md.contains("- **Present:** Sari Dewi, Budi Santoso\n"))
    }

    @Test("While the meeting runs an empty section says so far, afterwards recorded")
    func none() {
        #expect(MeetingMinutes.none(finished: false) == "None so far.")
        #expect(MeetingMinutes.none(finished: true) == "None recorded.")
    }

    // MARK: Open questions

    @Test("A question is open when the answer to it is that nobody knows, and is written as the question")
    func openQuestionAsked() {
        let said = ["Is the cashier training included in the revised quote?", "I'm not sure yet.", "Then the freeze starts on the fourteenth."]
        #expect(MeetingNotesCheck.openQuestions(in: said, source: said.joined(separator: "\n"))
            == ["Is the cashier training included in the revised quote?"])
    }

    @Test("A sentence that says a thing is unsettled, and says what, is kept as it was said", arguments: [
        "We haven't decided whether the cashier training is included in the price.",
        "I don't know how long the archive has to be kept for.",
        "The start date for the Surabaya wave is still to be decided.",
        "Kami belum tahu apakah pelatihan kasir termasuk dalam penawaran revisi.",
        "Harga lisensi tambahan untuk Surabaya belum diputuskan sampai sekarang.",
    ])
    func openQuestionStated(sentence: String) {
        #expect(MeetingNotesCheck.openQuestions(in: [sentence], source: sentence) == [sentence])
    }

    @Test("Advice, report, a sound check and a way of starting a sentence leave nothing open", arguments: [
        "If you are not sure about the basics, you can always ask him.",
        "They don't know whether the work is really complete or not.",
        "I'm not sure if you can hear me clearly at the moment.",
        "I don't know, maybe we could look at the sizing again together.",
        "I don't know if you guys have seen the new partner portal already.",
        "It is better to apply for a lower size when we are not sure.",
        "Not sure yet.",
        "The store is open until nine on weekdays and Saturdays.",
    ])
    func nothingOpen(sentence: String) {
        #expect(MeetingNotesCheck.openQuestions(in: [sentence], source: sentence).isEmpty)
    }

    @Test("A question somebody takes on finding the answer to is an action item, not an open question")
    func openQuestionTakenOn() {
        let said = ["Is the cashier training included in the revised quote?", "I'm not sure, I will check with finance and let you know."]
        #expect(MeetingNotesCheck.openQuestions(in: said, source: said.joined(separator: "\n")).isEmpty)
        let reply = ["We haven't decided whether the cashier training is included in the price.", "I'll confirm that by Thursday."]
        #expect(MeetingNotesCheck.openQuestions(in: reply, source: reply.joined(separator: "\n")).isEmpty)
    }

    @Test("The notes list an open question once, and not at all when it is already an action item")
    func openQuestionsOfAMeeting() {
        let question = "Does the steering committee meet again before the January wave?"
        let task = MeetingAction(text: "Find out how long the archive has to be kept")
        let cards = [
            MeetingCard(from: 0, to: 60, points: ["Licences were discussed."], questions: [question]),
            MeetingCard(from: 60, to: 120, actions: [task], questions: [question, "Find out how long the archive has to be kept?"]),
        ]
        #expect(MeetingOutline.openQuestions(cards) == [question])
        // Cards written before open questions were looked for: not "none", but not looked for.
        #expect(MeetingOutline.openQuestions([MeetingCard(from: 0, to: 60, points: ["Licences were discussed."])]) == nil)
        #expect(MeetingOutline.openQuestions([MeetingCard(from: 0, to: 60, points: ["Licences were discussed."], questions: [])]) == [])
    }

    @Test("The minutes hold open questions after the action items, say so when there are none, and leave the section out when nobody looked")
    func markdownOpenQuestions() {
        var record = MeetingRecord(
            title: "Northwind rollout", app: .whatsapp, startedAt: Self.monday, endedAt: Self.monday.addingTimeInterval(540),
            localeIdentifier: "en-US"
        )
        func markdown(_ questions: [String]?) -> String {
            record.notes = MeetingNotes(
                overview: "The Surabaya wave moves to January.",
                topics: [MeetingTopic(title: "Surabaya", from: 0, to: 540, points: ["The Surabaya wave moves to January."])],
                openQuestions: questions, stage: .closed
            )
            return MeetingStore.markdown(record, timeZone: Self.utc)
        }
        #expect(markdown(["Does the steering committee meet again before the January wave?"]).contains("""
            ## Action items

            None recorded.

            ## Open questions

            - Does the steering committee meet again before the January wave?

            ## Discussed
            """))
        #expect(markdown([]).contains("## Open questions\n\nNone recorded.\n\n## Discussed"))
        #expect(!markdown(nil).contains("Open questions"))
    }

    @Test("With the sides unknown, a task is still whose voice took it on: the name once the voice has one")
    func ownerByVoice() {
        let action = MeetingAction(text: "Send the revised quote", by: .init(side: nil, voice: "B"))
        #expect(action.ownerLabel(names: nil) == "Speaker B")
        #expect(action.ownerLabel(names: ["B": "Budi Santoso"]) == "Budi Santoso")
        #expect(MeetingAction(text: "Send the revised quote", by: .init(side: nil, voice: nil)).ownerLabel(names: nil) == "Unknown")
    }
}
