import Foundation
import Testing
@testable import EdictKit

@Suite("Meeting outline — which cards make a topic")
struct MeetingOutlineTests {

    // MARK: Likeness

    @Test("Two stretches about the same thing are alike, two about different things are not")
    func likeness() {
        let texts = MeetingBriefingFixture.texts
        #expect(MeetingOutline.likeness(texts[0], texts[0]) > 0.99)
        #expect(MeetingOutline.likeness("", texts[0]) == 0)
        #expect(MeetingOutline.likeness("the and but with", "the and but with") == 0, "no telling word, no likeness")
        // Inside a subject, more alike than across the change of subject that follows it.
        for subject in 0..<3 {
            let inside = MeetingOutline.likeness(texts[subject * 2], texts[subject * 2 + 1])
            let across = MeetingOutline.likeness(texts[subject * 2 + 1], texts[subject * 2 + 2])
            #expect(inside > across, "subject \(subject): \(inside) inside, \(across) across")
        }
    }

    // MARK: While the meeting runs

    @Test("A topic is not closed on one card, never runs past its limit, and ends where the talk dips")
    func continuesRules() {
        #expect(MeetingOutline.continues(neighbours: [0.4, 0.0], openCards: 1), "one card is too little to judge by")
        #expect(!MeetingOutline.continues(neighbours: [0.4, 0.4, 0.4], openCards: MeetingOutline.maxOpenCards))
        #expect(MeetingOutline.continues(neighbours: [0.3], openCards: 2), "nothing to compare with yet")
        // Median 0.3: a card at 0.25 is ordinary, one at 0.15 is a change of subject.
        #expect(MeetingOutline.continues(neighbours: [0.3, 0.35, 0.28, 0.25], openCards: 3))
        #expect(!MeetingOutline.continues(neighbours: [0.3, 0.35, 0.28, 0.32, 0.15], openCards: 3))
        #expect(MeetingOutline.neighbours(["a", "b"]).count == 1)
        #expect(MeetingOutline.neighbours([]).isEmpty)
    }

    @Test("The briefing's cards, one at a time, open a topic at each change of subject")
    func liveTopics() {
        let texts = MeetingBriefingFixture.texts
        var topics: [[Int]] = []
        for index in texts.indices {
            let neighbours = MeetingOutline.neighbours(Array(texts[...index]))
            if let open = topics.last, MeetingOutline.continues(neighbours: neighbours, openCards: open.count) {
                topics[topics.count - 1].append(index)
            } else {
                topics.append([index])
            }
        }
        let all = MeetingOutline.neighbours(texts).map { String(format: "%.2f", $0) }
        #expect(topics == [[0, 1], [2, 3], [4, 5], [6, 7]], "neighbours: \(all)")
    }

    @Test("A card joins the open topic by what was said in its stretch")
    func joinsOpenTopic() {
        let cards = MeetingBriefingFixture.stretches.map { stretch in
            MeetingCard(from: stretch[0].start, to: stretch[stretch.count - 1].end, points: ["A point."])
        }
        let lines = MeetingBriefingFixture.lines
        let first = MeetingTopic(from: cards[0].from, to: cards[1].to)
        #expect(!MeetingOutline.joinsOpenTopic([cards[0]], lines: lines, open: nil), "no topic open yet")
        #expect(MeetingOutline.joinsOpenTopic(Array(cards[...1]), lines: lines, open: MeetingTopic(from: cards[0].from, to: cards[0].to)))
        #expect(!MeetingOutline.joinsOpenTopic(Array(cards[...2]), lines: lines, open: first), "the third stretch is the next subject")
    }

    @Test("A short transcript is cut into finer stretches, a long one into stretches of 400 words")
    func stretchSize() {
        #expect(MeetingOutline.stretchWords(forTranscriptOf: 458) == 150)
        #expect(MeetingOutline.stretchWords(forTranscriptOf: 1_500) == 250)
        #expect(MeetingOutline.stretchWords(forTranscriptOf: 15_668) == 400)
        // Nine minutes of one voice in two long turns: several stretches, none over the size.
        let sentence = "We can start the managed service in February and discuss the rest after that. "
        let turn = String(repeating: sentence, count: 16)   // 224 words
        let lines = [
            MeetingLine(speaker: .others, start: 0, end: 250, text: turn),
            MeetingLine(speaker: .others, start: 260, end: 520, text: turn),
        ]
        let stretches = MeetingOutline.noteStretches(lines)
        #expect(stretches.count >= 3)
        #expect(stretches.allSatisfy { $0.reduce(0) { $0 + $1.wordCount } <= 150 })
        #expect(stretches.flatMap { $0 }.reduce(0) { $0 + $1.wordCount } == lines.reduce(0) { $0 + $1.wordCount })

        // A few closing words do not get a stretch, and so a card and a topic, of their own.
        let goodbye = MeetingLine(speaker: .others, start: 530, end: 536, text: "Okay, I will check that. Thank you.")
        let withTail = MeetingOutline.noteStretches(lines + [goodbye])
        #expect(withTail.count == stretches.count)
        #expect(withTail.last?.last?.text == goodbye.text)
    }

    // MARK: At the end

    @Test("One topic for about every twelve minutes, at most eight, never more than there are cards; a short meeting gets up to three")
    func topicCount() {
        #expect(MeetingOutline.topicCount(cards: 0, duration: 600) == 0)
        // Short meetings: one topic for every four minutes, up to three.
        #expect(MeetingOutline.topicCount(cards: 3, duration: 600) == 3)
        #expect(MeetingOutline.topicCount(cards: 5, duration: 9 * 60) == 3)
        #expect(MeetingOutline.topicCount(cards: 5, duration: 5 * 60) == 2)
        #expect(MeetingOutline.topicCount(cards: 5, duration: 3 * 60) == 1)
        #expect(MeetingOutline.topicCount(cards: 2, duration: 9 * 60) == 2)
        #expect(MeetingOutline.topicCount(cards: 12, duration: 30 * 60) == 3)
        #expect(MeetingOutline.topicCount(cards: 20, duration: 40 * 60) == 4)
        #expect(MeetingOutline.topicCount(cards: 60, duration: 120 * 60) == 8)
        #expect(MeetingOutline.topicCount(cards: 60, duration: 180 * 60) == 8)
        #expect(MeetingOutline.topicCount(cards: 2, duration: 120 * 60) == 2)
        #expect(MeetingOutline.topicCount(cards: 5, duration: 0) == 1)
    }

    @Test("The closing cut finds the briefing's four subjects")
    func chapters() {
        let runs = MeetingOutline.chapters(texts: MeetingBriefingFixture.texts, count: 4)
        #expect(runs == [0..<2, 2..<4, 4..<6, 6..<8])
    }

    @Test("Runs are consecutive, cover everything, and none is tiny beside a huge one")
    func chapterShape() {
        // Stretches that say nothing telling: there is no likeness to cut by, only the limits.
        let texts = (0..<23).map { _ in "yes okay right" }
        for count in [1, 2, 5, 8, 23, 40] {
            let runs = MeetingOutline.chapters(texts: texts, count: count)
            #expect(runs.count == min(count, texts.count))
            #expect(runs.first?.lowerBound == 0)
            #expect(runs.last?.upperBound == texts.count)
            for (a, b) in zip(runs, runs.dropFirst()) { #expect(a.upperBound == b.lowerBound) }
            let even = Double(texts.count) / Double(runs.count)
            for run in runs {
                #expect(!run.isEmpty)
                #expect(Double(run.count) <= (even * 2).rounded(.up))
            }
        }
        #expect(MeetingOutline.chapters(texts: [], count: 3).isEmpty)
        #expect(MeetingOutline.evenRuns(7, 3) == [0..<2, 2..<4, 4..<7])
    }

    // MARK: Cards and lines

    @Test("A topic's cards are those inside its stretch; a card's text is what was said during it")
    func cardsAndText() {
        let cards = [
            MeetingCard(from: 0, to: 120, points: ["a"]),
            MeetingCard(from: 120, to: 240),
            MeetingCard(from: 240, to: 360, points: ["b"]),
            MeetingCard(from: 360, to: 480, points: ["c"]),
        ]
        let topic = MeetingTopic(from: 0, to: 360)
        #expect(MeetingOutline.cards(of: topic, in: cards).map(\.points) == [["a"], ["b"]], "the empty card and the later one are not its")

        let lines = [
            MeetingLine(speaker: .me, start: 100, end: 118, text: "before"),
            MeetingLine(speaker: .others, start: 119, end: 130, text: "first"),
            MeetingLine(speaker: .me, start: 200, end: 240, text: "second"),
            MeetingLine(speaker: .me, start: 239, end: 250, text: "after"),
        ]
        // A line belongs to the card it *ends* in, as the policy that batches them has it.
        #expect(MeetingOutline.text(of: cards[1], in: lines) == "first second")
    }

    // MARK: Cutting a transcript up

    @Test("A long turn is cut at sentence ends, with its time shared out and no word lost")
    func split() {
        let sentence = "The claim must be submitted within forty-five days of delivery."
        let long = MeetingLine(
            speaker: .others, start: 100, end: 200, text: Array(repeating: sentence, count: 10).joined(separator: " "), voice: "A"
        )
        let short = MeetingLine(speaker: .me, start: 201, end: 205, text: "Clear.")
        let pieces = MeetingOutline.split([short, long], maxWords: 25)

        #expect(pieces.last?.text == "Clear.", "a short turn is left alone")
        let cut = pieces.dropLast()
        #expect(cut.count == 5, "ten sentences of ten words, two to a piece")
        #expect(cut.allSatisfy { $0.wordCount <= 25 && $0.voice == "A" && $0.speaker == .others })
        #expect(cut.map(\.text).joined(separator: " ") == long.text)
        #expect(cut.first?.start == 100)
        #expect(abs((cut.last?.end ?? 0) - 200) < 0.001)
        for (a, b) in zip(cut, cut.dropFirst()) { #expect(abs(a.end - b.start) < 0.001) }
    }

    @Test("Speech with no full stops is still cut")
    func splitWithoutStops() {
        let text = Array(repeating: "and", count: 95).joined(separator: " ")
        let pieces = MeetingOutline.split([MeetingLine(speaker: .others, start: 0, end: 95, text: text)], maxWords: 30)
        #expect(pieces.map(\.wordCount) == [30, 30, 30, 5])
    }

    @Test("Stretches hold whole lines up to the limit and none is empty")
    func stretches() {
        let lines = (0..<10).map { MeetingLine(speaker: .others, start: TimeInterval($0), end: TimeInterval($0) + 0.5, text: "one two three four") }
            + [MeetingLine(speaker: .me, start: 20, end: 21, text: "  ")]
        let stretches = MeetingOutline.stretches(lines, maxWords: 10)
        #expect(stretches.map(\.count) == [2, 2, 2, 2, 2])
        let whole = MeetingOutline.stretches([MeetingLine(speaker: .me, start: 0, end: 1, text: "a b c d e f")], maxWords: 3)
        #expect(whole.count == 1, "a line longer than the limit still goes, alone")
    }

    // MARK: Repeats

    @Test("The same item in other words is one item; a different object makes a different item")
    func same() {
        #expect(MeetingOutline.same("Offer twelve percent.", "offer twelve percent"))
        #expect(MeetingOutline.same(
            "Clarify customer expectations and success metrics in an unofficial form",
            "Clarify customer expectations and success metrics informally"
        ))
        #expect(MeetingOutline.same("Satisfaction survey must be completed", "Complete the satisfaction survey"))
        #expect(MeetingOutline.sameWord("rate", "rates") && MeetingOutline.sameWord("kontraknya", "kontrak") && MeetingOutline.sameWord("kirim", "dikirim"))
        #expect(!MeetingOutline.sameWord("form", "platform") && !MeetingOutline.sameWord("the", "then") && !MeetingOutline.sameWord("quote", "contract"))
        #expect(!MeetingOutline.same("Send the quote to Northwind", "Send the contract to Northwind"))
        #expect(!MeetingOutline.same("Book the room", "Send the quote"))
        // Too few telling words to call two short items the same unless they are identical.
        #expect(!MeetingOutline.same("Call Budi", "Call Budi Santoso"))
    }

    @Test("Lists from the cards come out oldest first with repeats merged, and a task keeps an owner named later")
    func mergedLists() {
        let cards = [
            MeetingCard(from: 120, to: 240, decisions: ["The Surabaya wave moves to 12 January"],
                        actions: [MeetingAction(text: "Run a trial migration on a copy of the data", owner: "Budi Santoso")]),
            MeetingCard(from: 0, to: 120, decisions: ["Offer twelve percent"],
                        actions: [MeetingAction(text: "Run a trial migration on a copy of the data"), MeetingAction(text: "Book the room")]),
            MeetingCard(from: 240, to: 360, decisions: ["offer twelve percent."],
                        actions: [MeetingAction(text: "Run a trial migration on a copy of the data", owner: "Someone else")]),
        ]
        #expect(MeetingOutline.decisions(cards) == ["Offer twelve percent", "The Surabaya wave moves to 12 January"])
        let tasks = MeetingOutline.followUps(cards)
        #expect(tasks.map(\.text) == ["Run a trial migration on a copy of the data", "Book the room"])
        #expect(tasks[0].owner == "Budi Santoso", "the first owner named is kept")
        #expect(tasks[1].owner == nil)
    }

    @Test("A topic made without the model has no title and the cards' own items")
    func plainTopic() {
        let cards = [
            MeetingCard(from: 0, to: 120, points: ["First point", "Second point"], decisions: ["A decision was taken here"]),
            MeetingCard(from: 120, to: 250, points: ["first point.", "Third point"]),
        ]
        let topic = MeetingOutline.plainTopic(from: cards, limit: 3)
        #expect(topic?.title == "")
        #expect(topic?.from == 0)
        #expect(topic?.to == 250)
        #expect(topic?.points == ["First point", "Second point", "Third point"])
        #expect(MeetingOutline.plainTopic(from: [MeetingCard(from: 0, to: 1)]) == nil)
    }

    // MARK: The record

    @Test("A meeting saved before notes were kept still opens, and shows what it has")
    func olderRecord() throws {
        var record = MeetingRecord(
            title: "Contoso weekly", app: .zoom, localeIdentifier: "en-US",
            cards: [MeetingCard(from: 0, to: 120, decisions: ["Offer twelve percent"], actions: [MeetingAction(text: "Send the quote", owner: "Budi")])],
            summary: " Northwind asked for a discount. "
        )
        record.endedAt = record.startedAt.addingTimeInterval(600)

        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        #expect(json["notes"] == nil, "nothing is written where there are no notes")
        json.removeValue(forKey: "notes")
        let old = try JSONDecoder().decode(MeetingRecord.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.notes == nil)

        let shown = old.shownNotes
        #expect(shown.overview == "Northwind asked for a discount.")
        #expect(shown.topics.isEmpty)
        #expect(shown.decisions == ["Offer twelve percent"])
        #expect(shown.followUps == [MeetingAction(text: "Send the quote", owner: "Budi")])
        #expect(shown.stage == .closed)

        record.notes = MeetingNotes(overview: "Kept.", topics: [MeetingTopic(title: "Discount", from: 0, to: 120, points: ["Twelve percent"])], stage: .accurate)
        let again = try JSONDecoder().decode(MeetingRecord.self, from: JSONEncoder().encode(record))
        #expect(again.notes == record.notes)
        #expect(again.shownNotes == record.notes)
    }
}

/// The outline's rules against a real meeting, in numbers only.
///
///     EDICT_NOTES_MEETING=<meeting.json> swift test --filter MeetingOutlineCorpus
///
/// Prints how alike neighbouring stretches are, how many topics the rules make of the meeting
/// while it runs and at its end, and how many decisions and tasks are left after merging. Never
/// prints a word of the meeting.
@Suite("Meeting outline — a real meeting", .enabled(if: ProcessInfo.processInfo.environment["EDICT_NOTES_MEETING"] != nil))
struct MeetingOutlineCorpusTests {

    @Test("Likeness, topics and merged lists")
    func corpus() throws {
        let path = try #require(ProcessInfo.processInfo.environment["EDICT_NOTES_MEETING"])
        let record = try MeetingStore.makeDecoder().decode(MeetingRecord.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let cards = record.cards.filter { !$0.isEmpty }.sorted { $0.from < $1.from }
        let texts = cards.map { MeetingOutline.text(of: $0, in: record.lines) }
        func quartiles(_ values: [Double]) -> String {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return "none" }
            return [0, 0.25, 0.5, 0.75, 1].map { String(format: "%.2f", sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * $0))]) }
                .joined(separator: " / ")
        }
        let neighbours = zip(texts, texts.dropFirst()).map { MeetingOutline.likeness($0, $1) }
        print("OUTLINE cards \(record.cards.count), with notes \(cards.count), words per card \(quartiles(texts.map { Double($0.split(separator: " ").count) }))")
        print("OUTLINE likeness of neighbours, min / q1 / median / q3 / max: \(quartiles(neighbours))")

        var topics: [[Int]] = []
        for index in texts.indices {
            let soFar = MeetingOutline.neighbours(Array(texts[...index]))
            if let open = topics.last, MeetingOutline.continues(neighbours: soFar, openCards: open.count) {
                topics[topics.count - 1].append(index)
            } else {
                topics.append([index])
            }
        }
        print("OUTLINE while running: \(topics.count) topics, cards in each \(topics.map(\.count))")

        let duration = record.duration ?? (record.lines.map(\.end).max() ?? 0)
        let runs = MeetingOutline.chapters(texts: texts, count: MeetingOutline.topicCount(cards: cards.count, duration: duration))
        print("OUTLINE at the end: \(runs.count) topics over \(Int(duration / 60)) min, cards in each \(runs.map(\.count))")

        let decisions = cards.flatMap(\.decisions)
        let tasks = cards.flatMap(\.actions)
        print("OUTLINE decisions \(decisions.count) → \(MeetingOutline.merged(decisions).count) merged; tasks \(tasks.count) → \(MeetingOutline.merged(tasks).count) merged")

        // How many of the tasks and decisions the model noted were taken on, or agreed, where they
        // were said. The rest would now be kept as points.
        var taken = 0, agreed = 0
        for card in cards {
            let lines = record.lines.filter { $0.end > card.from && $0.end <= card.to + 0.001 }.sorted { $0.start < $1.start }.map(\.text)
            let sentences = lines.flatMap(MeetingOutline.sentences(in:))
            let source = lines.joined(separator: "\n")
            taken += card.actions.filter { MeetingNotesCheck.isCommitted($0.text, in: sentences, source: source) }.count
            agreed += card.decisions.filter { MeetingNotesCheck.isAgreed($0, in: sentences) }.count
        }
        print("OUTLINE tasks taken on where said \(taken) of \(tasks.count); decisions agreed where said \(agreed) of \(decisions.count)")

        // The same for cards written over the after-call transcript and dumped by
        // `MeetingNotesCorpusTests` (EDICT_NOTES_CARDS=<cards.json>), by how each task was taken on.
        if let dump = ProcessInfo.processInfo.environment["EDICT_NOTES_CARDS"], let accurate = record.accurateLines {
            let dumped = try JSONDecoder().decode([MeetingCard].self, from: Data(contentsOf: URL(fileURLWithPath: dump)))
            let split = MeetingOutline.split(accurate)
            var kinds: [String: Int] = [:]
            var agreedThere = 0
            for card in dumped {
                let lines = split.filter { $0.start >= card.from - 0.001 && $0.end <= card.to + 0.001 }.map(\.text)
                let sentences = lines.flatMap(MeetingOutline.sentences(in:))
                let source = lines.joined(separator: "\n")
                for action in card.actions {
                    kinds[MeetingNotesCheck.taken(action.text, in: sentences, source: source)?.kind.rawValue ?? "none", default: 0] += 1
                }
                agreedThere += card.decisions.filter { MeetingNotesCheck.isAgreed($0, in: sentences) }.count
            }
            print("OUTLINE dumped cards \(dumped.count): tasks by how they were taken on \(kinds.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")); decisions agreed \(agreedThere) of \(dumped.flatMap(\.decisions).count)")
        }

        if let accurate = record.accurateLines {
            let split = MeetingOutline.split(accurate)
            let stretches = MeetingOutline.stretches(split)
            print("OUTLINE after-call transcript: \(accurate.count) turns → \(split.count) lines → \(stretches.count) stretches, longest turn \(accurate.map(\.wordCount).max() ?? 0) words")
        }
    }
}
