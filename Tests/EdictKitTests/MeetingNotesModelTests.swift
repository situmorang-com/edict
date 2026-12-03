import Foundation
import Testing
@testable import EdictKit

/// Synthetic meetings for the model suite. Placeholder names only; the figures are chosen so the
/// number check has something to do: spoken ("lima belas juta"), written ("Rp 15 juta") and a
/// percentage, plus a decision, an action with a named owner and one without.
enum MeetingNotesFixtures {

    private static func lines(_ spec: [(TimeInterval, MeetingSpeaker, String)]) -> [MeetingLine] {
        spec.map { MeetingLine(speaker: $0.1, start: $0.0, end: $0.0 + 9, text: $0.2) }
    }

    static let english = lines([
        (5, .others, "Morning everyone, can you hear me okay?"),
        (9, .me, "Yes, loud and clear. How was the weekend?"),
        (14, .others, "Good, a bit rainy. Okay, let's start."),
        (20, .others, "So the Northwind renewal is due at the end of January, and they are asking for a fifteen percent discount on a three year term."),
        (35, .me, "Our floor is ten percent. Anything below that needs approval from Budi Santoso."),
        (48, .others, "Fine. Let's agree that we offer twelve percent and nothing lower."),
        (58, .me, "Agreed. I'll send the revised quote to Northwind by Friday."),
        (68, .others, "And Budi will check whether the Contoso pilot can start on 15 March."),
    ])

    static let englishLater = lines([
        (130, .others, "On the Contoso pilot, the hardware arrives next week, so the start date holds."),
        (142, .me, "Good. Then the only open item is training. Who runs it?"),
        (150, .others, "Budi offered to run two training sessions for the Contoso team."),
        (161, .me, "Great, let's confirm that the pilot starts as planned."),
    ])

    static let indonesian = lines([
        (4, .others, "Selamat pagi semua, sudah bisa dengar suara saya?"),
        (8, .me, "Bisa, jelas. Apa kabar?"),
        (12, .others, "Baik. Oke, kita mulai saja."),
        (18, .others, "Jadi anggaran untuk proyek Contoso tahun depan kira-kira lima belas juta per bulan."),
        (30, .me, "Kalau Rp 15 juta per bulan, berarti total setahun sekitar seratus delapan puluh juta."),
        (44, .others, "Kita sepakat pakai vendor Northwind untuk server, bukan vendor yang lama."),
        (55, .me, "Oke, nanti Budi Santoso yang kirim kontraknya ke Northwind minggu depan."),
        (65, .others, "Saya juga akan cek jadwal pelatihan untuk tim."),
    ])

    static let smallTalk = lines([
        (3, .others, "Hi, can you hear me? Sorry, my camera is acting up again."),
        (9, .me, "No worries, we can hear you fine. How was the holiday?"),
        (15, .others, "Lovely, thanks, we went to the beach. The kids loved it."),
        (22, .me, "Nice. Let's give it a minute for the others to join."),
        (29, .others, "Sure, I'll grab a coffee in the meantime."),
    ])

    static let smallTalkIndonesian = lines([
        (3, .others, "Halo, kedengaran nggak? Maaf, kameraku lagi error."),
        (9, .me, "Kedengaran kok. Gimana liburannya kemarin?"),
        (15, .others, "Seru, kami ke pantai. Anak-anak senang sekali."),
        (22, .me, "Wah asyik. Kita tunggu sebentar ya, yang lain belum masuk."),
    ])
}

/// Real generations against Apple's on-device model.
///
/// Gated behind `EDICT_MODEL_TESTS=1` like the other model suites: not deterministic across OS
/// updates, seconds per call, and they need Apple Intelligence on the machine running them.
///
///     EDICT_MODEL_TESTS=1 swift test --filter MeetingNotesModel
///
/// Assertions check facts, language and shape, never wording. Each test prints its latency and
/// which checks fired, which is the measurement this suite exists to take.
@Suite(
    "Meeting notes — real model",
    .enabled(if: ProcessInfo.processInfo.environment["EDICT_MODEL_TESTS"] == "1"),
    .serialized
)
struct MeetingNotesModelTests {

    private static func requireReady(_ writer: MeetingNotesWriter, _ locale: String) async throws {
        if case .unavailable(let why) = await writer.availability(localeIdentifier: locale) {
            throw MeetingNotesFailure.modelUnavailable(why)
        }
    }

    private static func describe(_ card: MeetingCard) -> String {
        var out: [String] = card.points.map { "  point: \($0)" }
        out += card.decisions.map { "  decided: \($0)" }
        out += card.actions.map { "  to do: \($0.text)" + ($0.owner.map { " [\($0)]" } ?? "") }
        out += (card.questions ?? []).map { "  open: \($0)" }
        return out.isEmpty ? "  (empty)" : out.joined(separator: "\n")
    }

    private static func describe(_ report: MeetingNotesReport?) -> String {
        guard let report else { return "no report" }
        let fired = report.firings.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue)=\($0.value)" }
        return String(format: "%.2f s", report.duration) + ", attempts \(report.attempts), kept \(report.kept), checks [\(fired.joined(separator: ","))]"
    }

    /// Every item's figures are in the stretch — the check ran, so this holds by construction; it is
    /// asserted to catch the check being bypassed.
    private static func expectNoInventedFigures(_ card: MeetingCard, source: [MeetingLine]) {
        let supported = MeetingNotesCheck.supportedNumbers(in: source.map(\.text).joined(separator: "\n"))
        for item in MeetingNotesCheck.items(of: card) {
            #expect(MeetingNotesCheck.unsupportedNumber(in: item, supported: supported) == nil, "\(item)")
        }
    }

    @Test("English: points, the twelve-percent decision, actions, and only said owners")
    func englishCard() async throws {
        let writer = MeetingNotesWriter()
        try await Self.requireReady(writer, "en-US")
        let card = try await writer.card(for: MeetingNotesFixtures.english, earlier: [], title: "Northwind renewal", localeIdentifier: "en-US")
        print("[meeting-notes] en card: \(Self.describe(await writer.lastReport))\n\(Self.describe(card))")

        #expect(!card.isEmpty)
        let all = MeetingNotesCheck.items(of: card).joined(separator: " ").lowercased()
        #expect(all.contains("12") || all.contains("twelve"), "the agreed figure is noted")
        #expect(!card.actions.isEmpty, "two people said they would do something")
        for owner in card.actions.compactMap(\.owner) {
            #expect(MeetingNotesFixtures.english.contains { $0.text.contains(owner) }, "owner \(owner) was said")
        }
        Self.expectNoInventedFigures(card, source: MeetingNotesFixtures.english)
        #expect(card.from == 5)
        #expect(card.to == 77)
    }

    @Test("Indonesian: written in Indonesian, with the figure as said")
    func indonesianCard() async throws {
        let writer = MeetingNotesWriter()
        try await Self.requireReady(writer, "id-ID")
        let card = try await writer.card(for: MeetingNotesFixtures.indonesian, earlier: [], title: "Anggaran Contoso", localeIdentifier: "id-ID")
        print("[meeting-notes] id card: \(Self.describe(await writer.lastReport))\n\(Self.describe(card))")

        #expect(!card.isEmpty)
        let written = MeetingNotesCheck.items(of: card).joined(separator: ". ")
        #expect(!TextRefiner.languageDrifted(from: MeetingNotesFixtures.indonesian.map(\.text).joined(separator: " "), to: written))
        Self.expectNoInventedFigures(card, source: MeetingNotesFixtures.indonesian)
    }

    @Test("Small talk yields an empty card", arguments: ["en-US", "id-ID"])
    func smallTalk(locale: String) async throws {
        let writer = MeetingNotesWriter()
        try await Self.requireReady(writer, locale)
        let lines = locale == "en-US" ? MeetingNotesFixtures.smallTalk : MeetingNotesFixtures.smallTalkIndonesian
        let card = try await writer.card(for: lines, earlier: [], title: "", localeIdentifier: locale)
        print("[meeting-notes] small talk \(locale): \(Self.describe(await writer.lastReport))\n\(Self.describe(card))")
        #expect(card.decisions.isEmpty)
        #expect(card.actions.isEmpty)
        // Points are reported rather than required empty: whether the model notes "the holiday was
        // discussed" is the quality question this suite measures, and the print above records it.
        if !card.points.isEmpty { print("[meeting-notes] small talk \(locale) produced \(card.points.count) point(s)") }
    }

    @Test("The same stretch again, with its own card as earlier, adds nothing new")
    func noRepeats() async throws {
        let writer = MeetingNotesWriter()
        try await Self.requireReady(writer, "en-US")
        let first = try await writer.card(for: MeetingNotesFixtures.english, earlier: [], title: "Northwind renewal", localeIdentifier: "en-US")
        let again = try await writer.card(for: MeetingNotesFixtures.english, earlier: [first], title: "Northwind renewal", localeIdentifier: "en-US")
        print("[meeting-notes] repeat: \(Self.describe(await writer.lastReport))\n\(Self.describe(again))")
        let before = MeetingNotesCheck.items(of: first)
        for item in MeetingNotesCheck.items(of: again) {
            #expect(!MeetingNotesCheck.isDuplicate(item, of: before), "\(item)")
        }
    }

    // MARK: - Topics, the overview and the closing pass

    private static func describe(_ notes: MeetingNotes) -> String {
        var out = ["  overview: \(notes.overview)"]
        for topic in notes.topics {
            out.append("  topic [\(MeetingClock.string(topic.from))–\(MeetingClock.string(topic.to))] \(topic.title.isEmpty ? "(no title)" : topic.title)")
            out += topic.points.map { "    - \($0)" }
        }
        out += notes.decisions.map { "  decided: \($0)" }
        out += notes.followUps.map { "  after: \($0.text)" + ($0.owner.map { " [\($0)]" } ?? "") }
        return out.joined(separator: "\n")
    }

    /// One card per stretch of the briefing, as the meeting would have produced them.
    private static func briefingCards(_ writer: MeetingNotesWriter) async throws -> [MeetingCard] {
        var cards: [MeetingCard] = []
        for stretch in MeetingBriefingFixture.stretches {
            cards.append(try await writer.card(for: stretch, earlier: cards, title: "", localeIdentifier: "en-US"))
        }
        return cards
    }

    private static func expectNoInventedFigures(_ notes: MeetingNotes, source: [MeetingLine]) {
        let supported = MeetingNotesCheck.supportedNumbers(in: source.map(\.text).joined(separator: "\n"))
        for item in notes.topics.flatMap(\.points) + notes.topics.map(\.title) + [notes.overview] + notes.decisions + notes.followUps.map(\.text) {
            #expect(MeetingNotesCheck.unsupportedNumber(in: item, supported: supported) == nil, "\(item)")
        }
    }

    @Test("A topic from two cards has a title and a few points, in English", .timeLimit(.minutes(2)))
    func englishTopic() async throws {
        let writer = MeetingNotesWriter()
        try await Self.requireReady(writer, "en-US")
        let card1 = try await writer.card(for: MeetingNotesFixtures.english, earlier: [], title: "Northwind renewal", localeIdentifier: "en-US")
        let card2 = try await writer.card(for: MeetingNotesFixtures.englishLater, earlier: [card1], title: "Northwind renewal", localeIdentifier: "en-US")
        let topic = try #require(try await writer.topic(from: [card1, card2], title: "Northwind renewal", localeIdentifier: "en-US"))
        print("[meeting-notes] en topic: \(Self.describe(await writer.lastReport))\n  title: \(topic.title)\n" + topic.points.map { "  - \($0)" }.joined(separator: "\n"))

        #expect(!topic.points.isEmpty && topic.points.count <= MeetingNotesWriter.topicPoints)
        #expect(topic.title.split(separator: " ").count <= MeetingNotesCheck.titleWords)
        #expect(topic.from == card1.from)
        #expect(topic.to == card2.to)
        let lines = MeetingNotesFixtures.english + MeetingNotesFixtures.englishLater
        let supported = MeetingNotesCheck.supportedNumbers(in: lines.map(\.text).joined(separator: "\n"))
        for point in topic.points { #expect(MeetingNotesCheck.unsupportedNumber(in: point, supported: supported) == nil, "\(point)") }
    }

    @Test("A topic and an overview in Indonesian stay Indonesian", .timeLimit(.minutes(2)))
    func indonesianTopic() async throws {
        let writer = MeetingNotesWriter()
        try await Self.requireReady(writer, "id-ID")
        let source = MeetingNotesFixtures.indonesian.map(\.text).joined(separator: " ")
        let card = try await writer.card(for: MeetingNotesFixtures.indonesian, earlier: [], title: "Anggaran Contoso", localeIdentifier: "id-ID")
        let topic = try #require(try await writer.topic(from: [card], title: "Anggaran Contoso", localeIdentifier: "id-ID"))
        print("[meeting-notes] id topic: \(Self.describe(await writer.lastReport))\n  title: \(topic.title)\n" + topic.points.map { "  - \($0)" }.joined(separator: "\n"))
        #expect(!TextRefiner.languageDrifted(from: source, to: topic.points.joined(separator: ". ")))

        let overview = try await writer.overview(
            title: "Anggaran Contoso", topics: [topic], decisions: card.decisions, followUps: card.actions,
            localeIdentifier: "id-ID", finished: false
        )
        print("[meeting-notes] id overview: \(Self.describe(await writer.lastReport))\n  \(overview)")
        #expect(!TextRefiner.languageDrifted(from: source, to: overview))
        let points = MeetingNotes(overview: overview).highlights
        #expect(!points.isEmpty && points.count <= MeetingNotesWriter.overviewPoints)
        #expect(points.allSatisfy { CleanUpCheck.words(in: $0).count <= MeetingNotesWriter.overviewPointWords })
    }

    @Test("The briefing built up card by card, then closed", .timeLimit(.minutes(6)))
    func briefing() async throws {
        let writer = MeetingNotesWriter()
        try await Self.requireReady(writer, "en-US")
        let lines = MeetingBriefingFixture.lines
        let started = Date()

        // While it runs: each card joins the open topic or opens the next, as the controller does.
        var cards: [MeetingCard] = []
        var notes = MeetingNotes(stage: .live)
        var slowest = 0.0
        for stretch in MeetingBriefingFixture.stretches {
            let step = Date()
            let card = try await writer.card(for: stretch, earlier: cards, title: "", localeIdentifier: "en-US")
            cards.append(card)
            guard !card.isEmpty else { continue }
            let withNotes = cards.filter { !$0.isEmpty }
            var open = notes.topics.last
            if !MeetingOutline.joinsOpenTopic(withNotes, lines: lines, open: open) { open = nil }
            let openCards = open.map { topic in withNotes.filter { $0.from >= topic.from - 0.001 && $0.id != card.id } } ?? []
            let topic = try #require(try await writer.topic(from: openCards + [card], id: open?.id ?? UUID(), title: "", localeIdentifier: "en-US"))
            if open == nil { notes.topics.append(topic) } else { notes.topics[notes.topics.count - 1] = topic }
            notes.decisions = MeetingOutline.decisions(cards)
            notes.followUps = MeetingOutline.followUps(cards)
            if let overview = try? await writer.overview(
                title: "", topics: notes.topics, decisions: notes.decisions, followUps: notes.followUps,
                localeIdentifier: "en-US", finished: false
            ) { notes.overview = overview }
            slowest = max(slowest, Date().timeIntervalSince(step))
        }
        let live = Date().timeIntervalSince(started)
        print("[meeting-notes] briefing, built up: \(cards.count) cards, \(cards.filter { !$0.isEmpty }.count) with notes, "
            + "\(String(format: "%.1f", live)) s in all, slowest step \(String(format: "%.1f", slowest)) s\n\(Self.describe(notes))")
        #expect(notes.topics.count == MeetingBriefingFixture.subjects.count, "a topic for each subject")
        Self.expectNoInventedFigures(notes, source: lines)

        // At the end.
        let closing = Date()
        let closed = try await writer.notes(
            cards: cards, lines: lines, title: "", localeIdentifier: "en-US", duration: MeetingBriefingFixture.duration,
            stage: .closed, reusing: notes.topics, previousOverview: notes.overview
        )
        print("[meeting-notes] briefing, closed in \(String(format: "%.1f", Date().timeIntervalSince(closing))) s: "
            + "\(notes.decisions.count) → \(closed.decisions.count) decisions, \(notes.followUps.count) → \(closed.followUps.count) tasks\n\(Self.describe(closed))")
        #expect(closed.stage == .closed)
        #expect(closed.topics.count == MeetingBriefingFixture.subjects.count)
        #expect(closed.topics.allSatisfy { !$0.points.isEmpty && $0.points.count <= MeetingNotesWriter.topicPoints })
        // The briefing has three tasks and no decision. Reported, not required to the item: which
        // the model notes at all is the measurement; that no rule is among them is the check's job.
        print("[meeting-notes] briefing: \(closed.followUps.count) tasks (3 were taken on), \(closed.decisions.count) decisions (none was taken)")
        #expect(closed.followUps.count <= 4)
        #expect(closed.decisions.count <= 1)
        #expect(!closed.overview.isEmpty)
        #expect(closed.highlights.count <= MeetingNotesWriter.overviewPoints)
        print("[meeting-notes] briefing key points:\n" + closed.highlights.map { "  • \($0)" }.joined(separator: "\n"))
        Self.expectNoInventedFigures(closed, source: lines)
    }

    @Test("Notes rebuilt from a transcript after the call", .timeLimit(.minutes(6)))
    func afterTheCall() async throws {
        let writer = MeetingNotesWriter()
        try await Self.requireReady(writer, "en-US")
        // The after-call transcript is one line per turn; a presenter's turn runs long.
        let turns = MeetingBriefingFixture.stretches.map { stretch in
            MeetingLine(speaker: .others, start: stretch[0].start, end: stretch[stretch.count - 1].end + 300,
                        text: stretch.map(\.text).joined(separator: " "), voice: "A")
        }
        let started = Date()
        let cards = try await writer.cards(for: turns, title: "", localeIdentifier: "en-US")
        let carded = Date().timeIntervalSince(started)
        let notes = try await writer.notes(
            cards: cards, lines: MeetingOutline.split(turns), title: "", localeIdentifier: "en-US",
            duration: MeetingBriefingFixture.duration, stage: .accurate
        )
        print("[meeting-notes] after the call: \(cards.count) cards in \(String(format: "%.1f", carded)) s, "
            + "notes in \(String(format: "%.1f", Date().timeIntervalSince(started) - carded)) s\n\(Self.describe(notes))")
        #expect(!cards.isEmpty)
        #expect(notes.stage == .accurate)
        #expect(!notes.topics.isEmpty)
        Self.expectNoInventedFigures(notes, source: turns)
    }

    @Test("Cancelling a card releases the caller promptly")
    func cancellation() async throws {
        let writer = MeetingNotesWriter()
        try await Self.requireReady(writer, "en-US")
        let started = Date()
        let task = Task { try await writer.card(for: MeetingNotesFixtures.english, earlier: [], title: "", localeIdentifier: "en-US") }
        try await Task.sleep(for: .milliseconds(200))
        await writer.cancel()
        let result = await task.result
        let released = Date().timeIntervalSince(started)
        print("[meeting-notes] cancel: released after \(String(format: "%.2f", released)) s")
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(released < 2)
    }
}

/// The whole notes pass over a real meeting, in numbers only.
///
///     EDICT_MODEL_TESTS=1 EDICT_NOTES_MEETING=<meeting.json> swift test --filter MeetingNotesCorpus
///
/// Writes the notes the way the app would after the call — cards over the after-call transcript
/// when the record has one, else its own cards — and prints how long it took and how much came out.
/// Never prints a word of the meeting, and saves nothing.
@Suite(
    "Meeting notes — a real meeting",
    .enabled(if: ProcessInfo.processInfo.environment["EDICT_MODEL_TESTS"] == "1"
        && ProcessInfo.processInfo.environment["EDICT_NOTES_MEETING"] != nil),
    .serialized
)
struct MeetingNotesCorpusTests {

    @Test("Counts and durations", .timeLimit(.minutes(20)))
    func corpus() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["EDICT_NOTES_MEETING"])
        let record = try MeetingStore.makeDecoder().decode(MeetingRecord.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let writer = MeetingNotesWriter()
        let locale = record.localeIdentifier
        let duration = record.duration ?? (record.lines.map(\.end).max() ?? 0)

        var cards = record.cards
        var lines = record.lines
        var stage = MeetingNotes.Stage.closed
        let started = Date()
        if let saved = ProcessInfo.processInfo.environment["EDICT_NOTES_CARDS"] {
            // Cards dumped by an earlier run: the closing pass alone, for measuring a change to
            // the topics or the summary without reading the transcript again.
            cards = try JSONDecoder().decode([MeetingCard].self, from: Data(contentsOf: URL(fileURLWithPath: saved)))
            if let accurate = record.accurateLines, !accurate.isEmpty {
                lines = MeetingOutline.noteLines(accurate)
                stage = .accurate
            }
        } else if let accurate = record.accurateLines, !accurate.isEmpty {
            lines = MeetingOutline.noteLines(accurate)
            // The writer's own loop, opened up so each card's report can be counted.
            cards = []
            var why: [String: Int] = [:]
            var emptyWords: [Int] = []
            for stretch in MeetingOutline.noteStretches(accurate) {
                do {
                    let card = try await writer.card(
                        for: stretch, earlier: cards, title: "", localeIdentifier: locale, sidesKnown: record.accurateSidesKnown
                    )
                    cards.append(card)
                    let report = await writer.lastReport
                    for (firing, count) in report?.firings ?? [:] { why[(card.isEmpty ? "empty." : "kept.") + firing.rawValue, default: 0] += count }
                    if card.isEmpty { emptyWords.append(stretch.reduce(0) { $0 + $1.wordCount }) }
                } catch let failure as MeetingNotesFailure {
                    why["failed." + failure.kind, default: 0] += 1
                }
            }
            print("NOTES checks fired, by whether the card ended empty: \(why.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
            print("NOTES words in the stretches that gave an empty card: \(emptyWords.sorted())")
            // The cards, for counting offline afterwards. A private file: it holds the meeting's notes.
            if let dump = ProcessInfo.processInfo.environment["EDICT_NOTES_DUMP"] {
                try JSONEncoder().encode(cards).write(to: URL(fileURLWithPath: dump), options: .atomic)
            }
            stage = .accurate
        }
        let carded = Date().timeIntervalSince(started)
        let notes = try await writer.notes(cards: cards, lines: lines, title: "", localeIdentifier: locale, duration: duration, stage: stage)
        let total = Date().timeIntervalSince(started)
        // The notes themselves, beside the cards and as private: for reading what a real meeting got.
        if let dump = ProcessInfo.processInfo.environment["EDICT_NOTES_DUMP"] {
            try MeetingStore.makeEncoder().encode(notes).write(to: URL(fileURLWithPath: dump + ".notes.json"), options: .atomic)
        }

        let withNotes = cards.filter { !$0.isEmpty }
        print("NOTES \(Int(duration / 60)) min, stage \(stage.rawValue): \(cards.count) cards (\(withNotes.count) with notes) in \(String(format: "%.0f", carded)) s, "
            + "notes in \(String(format: "%.0f", total - carded)) s")
        let tasks = withNotes.flatMap(\.actions)
        print("NOTES cards hold \(withNotes.flatMap(\.points).count) points, \(withNotes.flatMap(\.decisions).count) decisions, \(tasks.count) tasks "
            + "(\(tasks.filter { $0.owner != nil }.count) with a named owner, \(tasks.filter { $0.by != nil }.count) taken on by a speaker, "
            + "\(tasks.filter { $0.askedBy != nil }.count) asked for, \(tasks.filter { $0.due != nil }.count) with a date)")
        print("NOTES open questions: \(withNotes.flatMap { $0.questions ?? [] }.count) on the cards, \(notes.openQuestions?.count ?? -1) in the notes; one-sided \(record.mySideMissing)")
        print("NOTES sides known: live \(record.sidesKnown), after the call \(record.accurateSidesKnown)")
        let open = notes.followUps.filter { $0.ownerLabel() == nil && $0.askedBy == nil }.count
        print("NOTES action items \(notes.followUps.count): \(open) with nobody named, \(notes.followUps.filter { $0.due != nil }.count) with a date; "
            + "summary bullets \(notes.highlights.count), marked as only discussed or to do \(notes.highlights.filter { $0.contains(": ") }.count), "
            + "still worded as commands \(notes.highlights.filter(MeetingNotesCheck.isInstruction).count)")
        print("NOTES topics \(notes.topics.count): points in each \(notes.topics.map(\.points.count)), words in each title \(notes.topics.map { $0.title.split(separator: " ").count }), "
            + "minutes each \(notes.topics.map { Int(($0.to - $0.from) / 60) })")
        print("NOTES decided \(notes.decisions.count), after the meeting \(notes.followUps.count), overview \(CleanUpCheck.words(in: notes.overview).count) words")
        #expect(!notes.topics.isEmpty)
        #expect(notes.topics.count <= MeetingOutline.maxTopics)
        #expect(notes.topics.allSatisfy { !$0.points.isEmpty && $0.points.count <= MeetingNotesWriter.topicPoints })
        let supported = MeetingNotesCheck.supportedNumbers(in: lines.map(\.text).joined(separator: "\n"))
        let written = notes.topics.flatMap(\.points) + notes.topics.map(\.title) + [notes.overview] + notes.decisions + notes.followUps.map(\.text)
        print("NOTES items with a figure the transcript does not hold: \(written.filter { MeetingNotesCheck.unsupportedNumber(in: $0, supported: supported) != nil }.count) of \(written.count)")
    }
}

