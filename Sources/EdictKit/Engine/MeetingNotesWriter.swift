import Foundation
import FoundationModels

// MARK: - Failure

/// Everything the meeting notes writer can fail with, each carrying a sentence for the board.
///
/// A failure never costs the meeting anything: the transcript is already saved, a failed card is
/// retried with the next batch, a topic the model cannot write is made from its cards' own items,
/// and a failed overview leaves the previous one standing.
public enum MeetingNotesFailure: Error, LocalizedError, Sendable, Hashable {
    /// Nothing was said in the stretch. Raised without calling the model.
    case nothingToWrite
    /// The model cannot run; the sentence says why and what to do.
    case modelUnavailable(String)
    /// The stretch does not fit the model's context. The policy's batch ceiling should make this
    /// unreachable; it is here for the one monologue line longer than the ceiling.
    case tooLong
    /// The model's guardrails declined the stretch. Not a bug: a meeting about health or a legal
    /// matter can trip them.
    case declined
    /// The answer came back in another language twice. Nothing is translated, ever.
    case languageDrifted
    /// The overview twice contained a figure that is nowhere in the notes it was written from.
    case inventedNumber
    /// Anything else, already reduced to a sentence.
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .nothingToWrite:
            "Nothing new has been said yet."
        case .modelUnavailable(let why):
            why
        case .tooLong:
            "This stretch of the meeting is too long for the on-device model at once. The next notes will take a shorter one."
        case .declined:
            "The on-device model declined to write notes for this stretch. The transcript is unaffected."
        case .languageDrifted:
            "The notes came back in a different language, so they were not used. Nothing is ever translated."
        case .inventedNumber:
            "The overview mentioned a figure nobody said, so the previous one was kept."
        case .failed(let why):
            why
        }
    }

    /// A word for the log; never meeting text.
    public var kind: String {
        switch self {
        case .nothingToWrite: "nothingToWrite"
        case .modelUnavailable: "modelUnavailable"
        case .tooLong: "tooLong"
        case .declined: "declined"
        case .languageDrifted: "languageDrifted"
        case .inventedNumber: "inventedNumber"
        case .failed: "failed"
        }
    }
}

// MARK: - What a call did

/// The outcome of the last call, in counts and durations only, for the log and for the gated tests
/// that measure the model. Never carries meeting text.
public struct MeetingNotesReport: Sendable, Hashable {
    public enum Call: String, Sendable, Hashable { case card, topic, overview }

    public var call: Call
    /// Wall-clock seconds for the whole call, both attempts included.
    public var duration: TimeInterval
    /// 1, or 2 when the first answer failed a check and the model was asked again.
    public var attempts: Int
    /// How often each deterministic check fired on this call.
    public var firings: [MeetingNotesCheck.Firing: Int]
    /// Items on the card, points in the topic or words in the overview, after the checks.
    public var kept: Int

    public init(call: Call, duration: TimeInterval, attempts: Int, firings: [MeetingNotesCheck.Firing: Int], kept: Int) {
        self.call = call
        self.duration = duration
        self.attempts = attempts
        self.firings = firings
        self.kept = kept
    }
}

// MARK: - Structured output

/// The typed shape of one card. `@Generable` rather than parsed text for the reason RECON gives for
/// bullets: a parsed list acquires stray dashes, empty items and a "Here are the notes:" heading.
///
/// The guides carry the per-list rules so the session instructions can stay at three clauses
/// (RECON: a fourth clause measurably diluted the first three on this model).
///
/// **The property order is load-bearing**, because the model generates fields in declaration order.
/// Measured 2026-11-30 on the English fixture: with `points` first, the model filled its three
/// points by copying the first three lines of the transcript — "Morning everyone, can you hear me
/// okay?" — and never reached the twelve-percent decision. With the small-talk flag, decisions and
/// actions first, the same transcript gave the decision, both actions and three condensed points.
/// The flag goes first so the model commits to "is there anything here" before it starts listing;
/// on the small-talk fixture it said `true` where the lists alone had produced "grab a coffee".
@Generable
struct MeetingNotesDraft {
    @Guide(description: "True when the stretch is only greetings, small talk or waiting, with no work discussed.")
    var onlySmallTalk: Bool
    @Guide(
        description: "What the people in the meeting decided or agreed between them. A rule or a fact someone explained is not a decision. Empty if nothing was decided.",
        .maximumCount(3)
    )
    var decisions: [String]
    @Guide(
        description: "Tasks someone said they will do, or was asked to do, after the meeting. A rule, a requirement or general advice is not a task. Empty if none.",
        .maximumCount(4)
    )
    var actions: [MeetingActionDraft]
    @Guide(
        description: "Short notes, in your own words, on the work discussed. Never a greeting, a question or small talk. Empty if no work was discussed.",
        .maximumCount(3)
    )
    var points: [String]
}

@Generable
struct MeetingActionDraft {
    @Guide(description: "The task, in a few words.")
    var task: String
    @Guide(description: "The name of the person who will do it, only if that name was said; otherwise nil.")
    var owner: String?
}

/// One topic: a name for it and what mattered in it. The title comes first for the reason the
/// card's flag does — the model generates in declaration order, and naming the subject before
/// listing commits it to one subject.
@Generable
struct MeetingTopicDraft {
    @Guide(description: "What this part of the meeting was about, in two to six words. A subject, not a sentence.")
    var title: String
    @Guide(
        description: "What matters most in these notes, most important first, with anything repeated said once. Each a full sentence that someone who missed the meeting would understand.",
        .maximumCount(5)
    )
    var points: [String]
}

/// The overview as sentences. A list of sentences rather than free text because free text came
/// back as a little document: measured 2026-12-02, "Meeting Notes – Funding and Engagement Rules
/// The meeting discussed … Action Items Submit nomination form …", headings and all.
///
/// Since 2026-12-03 each entry is one key point rather than a sentence of a paragraph: the user
/// asked for the summary as bullets, which is also how the note takers this was modelled on open
/// theirs (Fathom's "Takeaways", Zoom's "Quick recap").
@Generable
struct MeetingOverviewDraft {
    @Guide(description: "The things that matter most from the whole meeting, most important first. Each is one short plain sentence. No heading.", .maximumCount(5))
    var points: [String]
}

// MARK: - Writer

/// Writes a meeting's pointers and its notes, entirely on this Mac.
///
/// Small calls, each with one job, rather than one large one:
///
/// - a **card** reads a stretch of transcript and notes its points, decisions and tasks;
/// - a **topic** reads the cards of one subject and keeps a title and the few points that matter;
/// - the **overview** reads the topics and says in two or three sentences what the meeting was about.
///
/// Only a card ever reads the transcript. Everything above it reads notes, so its input stays a few
/// hundred words however long the meeting runs and the 8192-token context is never approached.
/// Which cards make one topic is decided in code (`MeetingOutline`), not by the model.
///
/// Every answer is checked in code before it is used, because a prompt is not a guard
/// (`MeetingNotesCheck`): a figure nobody said is dropped, a pointer already on the board is
/// dropped, an owner whose name was never said loses the name, a "task" nobody took on and a
/// "decision" nobody agreed to are kept only as points, and an overview that changed language or
/// gained a figure is asked for once more and otherwise discarded in favour of the last good one.
///
/// A fresh `LanguageModelSession` per call and greedy sampling, as in `TextRefiner`: a reused
/// session would let the previous stretch condition the next, and temperature is what turns notes
/// into embroidery.
public actor MeetingNotesWriter {

    private let model = SystemLanguageModel.default
    private var runningCards: [UUID: Task<MeetingNotesDraft, any Error>] = [:]
    private var runningTopics: [UUID: Task<MeetingTopicDraft, any Error>] = [:]
    private var runningOverviews: [UUID: Task<MeetingOverviewDraft, any Error>] = [:]

    /// What the last call did, in counts. Read by the controller for its log line and by the gated
    /// tests for their measurements.
    public private(set) var lastReport: MeetingNotesReport?

    /// The most key points an overview has. Must match `MeetingOverviewDraft`'s guide.
    static let overviewPoints = 5
    /// A key point's ceiling in words: past this it is a paragraph.
    static let overviewPointWords = 30
    /// The most points one topic keeps. Must match `MeetingTopicDraft`'s guide.
    static let topicPoints = 5
    /// Tokens kept free for instructions, schema and answer when estimating whether a stretch fits.
    static let contextReserve = 1800
    static let bytesPerTokenEstimate = 3

    public init() {}

    // MARK: Availability

    /// Whether notes can be written for a meeting in `localeIdentifier`. `.localeUnsupported` is not
    /// a refusal — Indonesian measured well despite `supportsLocale(id_ID) == false` (RECON) — so the
    /// board writes notes and captions them.
    public func availability(localeIdentifier: String) -> RefinerAvailability {
        switch model.availability {
        case .available:
            let locale = Locale(identifier: localeIdentifier)
            if model.supportsLocale(locale) { return .ready }
            return .localeUnsupported(
                "Apple does not list \(Self.languageName(for: localeIdentifier)) as supported by its on-device model, "
                    + "so the notes may come back uneven. They are always written in the meeting's language."
            )
        case .unavailable(let reason):
            return .unavailable(Self.unavailableSentence(for: reason))
        }
    }

    // MARK: Card

    /// Pointers for one stretch. `earlier` is every card so far, so nothing is noted twice. Returns
    /// an empty card when the stretch held nothing worth noting — small talk yields nothing.
    ///
    /// - Parameter sidesKnown: whether a line's track says whose it is. True on a call, where the
    ///   microphone is the user and the call's sound is everyone else; false when the whole meeting
    ///   came in through the microphone, where "You" would be whoever happened to be in the room.
    ///   A line's voice still says who, once the after-call pass has told the voices apart.
    public func card(
        for lines: [MeetingLine],
        earlier: [MeetingCard],
        title: String,
        localeIdentifier: String,
        sidesKnown: Bool = true
    ) async throws -> MeetingCard {
        let spoken = lines.filter { $0.wordCount > 0 }.sorted { $0.start < $1.start }
        guard let first = spoken.first else { throw MeetingNotesFailure.nothingToWrite }
        try requireModel(localeIdentifier)

        let started = Date()
        let source = spoken.map(\.text).joined(separator: "\n")
        let earlierItems = earlier.flatMap(MeetingNotesCheck.items(of:))
        let language = Self.languageName(for: localeIdentifier)
        var prompt = Self.cardPrompt(lines: spoken, title: title, language: language)
        if prompt.utf8.count / Self.bytesPerTokenEstimate > model.contextSize - Self.contextReserve {
            throw MeetingNotesFailure.tooLong
        }

        var attempts = 0
        var firings: [MeetingNotesCheck.Firing: Int] = [:]
        while true {
            attempts += 1
            let draft = try await generateCard(prompt: prompt)
            if draft.onlySmallTalk {
                // The model's own verdict, and the conservative direction: it can only remove notes.
                firings[.smallTalk, default: 0] += 1
                finish(.card, started: started, attempts: attempts, firings: firings, kept: 0)
                return MeetingCard(from: first.start, to: spoken.map(\.end).max() ?? first.end, questions: [])
            }
            let vetted = MeetingNotesCheck.vet(
                points: draft.points,
                decisions: draft.decisions,
                actions: draft.actions.map { MeetingAction(text: $0.task, owner: $0.owner) },
                source: title + "\n" + source,
                earlier: earlierItems,
                said: spoken.map(\.text),
                discussedLabel: NoteLabels(localeIdentifier: localeIdentifier).discussed,
                parties: spoken.map { line -> MeetingAction.Party? in
                    let voice = line.voice == "?" ? nil : line.voice
                    if sidesKnown { return MeetingAction.Party(side: line.speaker, voice: voice) }
                    return voice.map { MeetingAction.Party(side: nil, voice: $0) }
                },
                questions: MeetingNotesCheck.openQuestions(in: spoken.map(\.text), source: source)
            )
            firings.merge(vetted.firings, uniquingKeysWith: +)
            let card = MeetingCard(
                from: first.start, to: spoken.map(\.end).max() ?? first.end,
                points: vetted.points, decisions: vetted.decisions, actions: vetted.actions, questions: vetted.questions
            )
            let written = MeetingNotesCheck.items(of: card).joined(separator: "\n")
            if !card.isEmpty, TextRefiner.languageDrifted(from: source, to: written) {
                firings[.languageDrift, default: 0] += 1
                if attempts < 2 {
                    try Task.checkCancellation()
                    prompt += "\n\nWrite the notes in \(language)."
                    continue
                }
                finish(.card, started: started, attempts: attempts, firings: firings, kept: 0)
                throw MeetingNotesFailure.languageDrifted
            }
            finish(.card, started: started, attempts: attempts, firings: firings, kept: MeetingNotesCheck.items(of: card).count)
            return card
        }
    }

    // MARK: Topic

    /// The cards of one subject as a topic: a title and the points that matter, at most
    /// ``topicPoints``. `nil` when the cards hold nothing.
    ///
    /// Never fails for want of the model: a topic it cannot write, or writes in a way the checks
    /// reject twice, is made from the cards' own items instead (`MeetingOutline.plainTopic`), so
    /// the notes always cover the whole meeting.
    public func topic(
        from cards: [MeetingCard], id: UUID = UUID(), title: String, localeIdentifier: String
    ) async throws -> MeetingTopic? {
        let own = cards.filter { !$0.isEmpty }.sorted { $0.from < $1.from }
        guard let plain = MeetingOutline.plainTopic(from: own, id: id, limit: Self.topicPoints) else { return nil }
        if case .unavailable = availability(localeIdentifier: localeIdentifier) { return plain }

        let started = Date()
        let labels = NoteLabels(localeIdentifier: localeIdentifier)
        var prompt = Self.topicPrompt(cards: own, title: title, labels: labels)
        guard prompt.utf8.count / Self.bytesPerTokenEstimate <= model.contextSize - Self.contextReserve else { return plain }
        let basis = title + "\n" + own.flatMap { Self.noteLines(of: $0, labels: labels) }.joined(separator: "\n")

        var attempts = 0
        var firings: [MeetingNotesCheck.Firing: Int] = [:]
        while attempts < 2 {
            attempts += 1
            let draft: MeetingTopicDraft
            do {
                draft = try await generateTopic(prompt: prompt)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Busy or throttled is usually over in a moment; anything else fails again at once.
                if attempts < 2 { try await Task.sleep(for: .seconds(1)); continue }
                break
            }
            // The notes mark a decision and a task with a word in front; the model copies it.
            let points = draft.points.map { labels.unlabelled($0) }
            let vetted = MeetingNotesCheck.vetTopic(title: draft.title, points: points, basis: basis, limit: Self.topicPoints)
            firings.merge(vetted.firings, uniquingKeysWith: +)
            guard !vetted.points.isEmpty else { break }
            if TextRefiner.languageDrifted(from: basis, to: vetted.points.joined(separator: "\n")) {
                firings[.languageDrift, default: 0] += 1
                if attempts < 2 {
                    try Task.checkCancellation()
                    prompt += "\n\nWrite in \(Self.languageName(for: localeIdentifier))."
                    continue
                }
                break
            }
            finish(.topic, started: started, attempts: attempts, firings: firings, kept: vetted.points.count)
            return MeetingTopic(id: id, title: vetted.title, from: plain.from, to: plain.to, points: vetted.points)
        }
        firings[.plainTopic, default: 0] += 1
        finish(.topic, started: started, attempts: attempts, firings: firings, kept: plain.points.count)
        return plain
    }

    // MARK: Overview

    /// The meeting's key points, one to a line — at most ``overviewPoints`` of them, in the
    /// meeting's language: what a reader who was not there most needs, before the topics.
    ///
    /// Written from the topics, not from the transcript and not from its own previous version, so
    /// the first ten minutes weigh what the last ten do. The rolling recap this replaces was
    /// rewritten from itself after every card, and by the end of a long meeting described its end.
    ///
    /// A point with a figure the notes do not hold, or said twice, is dropped rather than failing
    /// the rest. Throws ``MeetingNotesFailure/languageDrifted`` when both attempts answer in
    /// another language, and a failure when nothing usable came back; the caller keeps what it had.
    public func overview(
        title: String, topics: [MeetingTopic], decisions: [String], followUps: [MeetingAction],
        localeIdentifier: String, finished: Bool
    ) async throws -> String {
        guard !topics.isEmpty else { return "" }
        try requireModel(localeIdentifier)

        let started = Date()
        let language = Self.languageName(for: localeIdentifier)
        var prompt = Self.overviewPrompt(
            title: title, topics: topics, decisions: decisions, followUps: followUps, localeIdentifier: localeIdentifier
        )
        let basis = prompt
        let instructions = finished ? Self.overviewInstructions : Self.liveOverviewInstructions

        var attempts = 0
        var firings: [MeetingNotesCheck.Firing: Int] = [:]
        var failure = MeetingNotesFailure.failed("The key points could not be written this time. The previous ones were kept.")
        while attempts < 2 {
            attempts += 1
            let draft = try await generateOverview(prompt: prompt, instructions: instructions)
            let verdict = MeetingNotesCheck.vetHighlights(
                draft.points, basis: basis, limit: Self.overviewPoints, wordLimit: Self.overviewPointWords
            )
            firings.merge(verdict.firings, uniquingKeysWith: +)
            switch verdict.result {
            case .success(let points):
                finish(.overview, started: started, attempts: attempts, firings: firings, kept: points.count)
                // A summary says what happened. A bullet the model worded as a command is marked
                // for what it is — a task on the list below, or something that was only discussed.
                let labels = NoteLabels(localeIdentifier: localeIdentifier)
                return MeetingNotes.overview(from: points.map {
                    MeetingNotesCheck.labelled($0, discussed: labels.discussed, toDo: labels.toDo, actions: followUps)
                })
            case .failure(let problem):
                failure = problem
                try Task.checkCancellation()
                // Greedy sampling answers an identical prompt identically, so the retry has to say
                // what went wrong — one plain sentence, appended rather than added to the
                // instructions, so it does not dilute them on the first attempt.
                switch problem {
                case .languageDrifted: prompt += "\n\nWrite in \(language)."
                default: prompt += "\n\nGive at most five short sentences, using no number that is not written above."
                }
            }
        }
        finish(.overview, started: started, attempts: attempts, firings: firings, kept: 0)
        throw failure
    }

    /// The key points without the model: the first point of each topic. What the notes open with
    /// when the overview could not be written and there is none from before.
    static func plainOverview(from topics: [MeetingTopic]) -> String {
        MeetingNotes.overview(from: Array(topics.compactMap(\.points.first).prefix(overviewPoints)))
    }

    // MARK: A transcript, after the call

    /// Cards for a whole transcript, a stretch at a time: what the closing pass is written from
    /// once the after-call transcript is in.
    ///
    /// A stretch the model declines or cannot note is left out; the others still stand. Only a
    /// model that cannot run at all, or a cancellation, stops it.
    public func cards(
        for lines: [MeetingLine], title: String, localeIdentifier: String, sidesKnown: Bool = true,
        progress: @Sendable (Int, Int) -> Void = { _, _ in }
    ) async throws -> [MeetingCard] {
        try requireModel(localeIdentifier)
        let stretches = MeetingOutline.noteStretches(lines)
        var cards: [MeetingCard] = []
        for (index, stretch) in stretches.enumerated() {
            try Task.checkCancellation()
            progress(index, stretches.count)
            do {
                // Each stretch in the language it was spoken in, for a meeting held in two.
                cards.append(try await card(
                    for: stretch, earlier: cards, title: title,
                    localeIdentifier: MeetingLanguageWeave.language(of: stretch, fallback: localeIdentifier), sidesKnown: sidesKnown
                ))
            } catch is CancellationError {
                throw CancellationError()
            } catch MeetingNotesFailure.modelUnavailable(let why) {
                throw MeetingNotesFailure.modelUnavailable(why)
            } catch {
                continue
            }
        }
        return cards
    }

    // MARK: The closing pass

    /// The meeting's notes, written once it is over: its cards cut into topics with every boundary
    /// chosen at once, each topic written, the decisions and tasks with their repeats merged, and
    /// the overview.
    ///
    /// The lists are not picked over by the model. That was tried (2026-12-02): asked for the real
    /// tasks in a list of eight, three of them real, it kept one and two rules. Whether a task was
    /// taken on is decided where it was said, on the card (`MeetingNotesCheck.isCommitted`).
    ///
    /// - Parameters:
    ///   - lines: the transcript the cards were written from; it decides where the topics change.
    ///   - reusing: the topics built up while the meeting ran. One that covers exactly the stretch
    ///     the closing pass arrives at is kept as it is, without asking again.
    ///   - previousOverview: kept when the overview cannot be written.
    ///   - progress: step done, of how many.
    public func notes(
        cards: [MeetingCard], lines: [MeetingLine], title: String, localeIdentifier: String,
        duration: TimeInterval, stage: MeetingNotes.Stage, reusing: [MeetingTopic] = [],
        previousOverview: String = "", progress: @Sendable (Int, Int) -> Void = { _, _ in }
    ) async throws -> MeetingNotes {
        let own = cards.filter { !$0.isEmpty }.sorted { $0.from < $1.from }
        guard !own.isEmpty else { return MeetingNotes(overview: previousOverview, stage: stage) }
        try requireModel(localeIdentifier)

        let count = MeetingOutline.topicCount(cards: own.count, duration: duration)
        let runs = MeetingOutline.chapters(texts: own.map { MeetingOutline.text(of: $0, in: lines) }, count: count)
        let steps = runs.count + 1

        var topics: [MeetingTopic] = []
        for (index, run) in runs.enumerated() {
            try Task.checkCancellation()
            progress(index, steps)
            let group = Array(own[run])
            guard let first = group.first, let last = group.last else { continue }
            if let kept = reusing.first(where: { abs($0.from - first.from) < 0.01 && abs($0.to - last.to) < 0.01 && !$0.points.isEmpty }) {
                topics.append(kept)
            } else if let written = try await topic(
                from: group, title: title,
                localeIdentifier: MeetingLanguageWeave.language(of: lines, from: first.from, to: last.to, fallback: localeIdentifier)
            ) {
                topics.append(written)
            }
        }

        progress(runs.count, steps)
        let decisions = MeetingOutline.decisions(own)
        let tasks = MeetingOutline.followUps(own)
        var overview = previousOverview
        do {
            overview = try await self.overview(
                title: title, topics: topics, decisions: decisions, followUps: tasks,
                localeIdentifier: localeIdentifier, finished: true
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // The topics stand without it.
        }
        if overview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { overview = Self.plainOverview(from: topics) }
        progress(steps, steps)
        return MeetingNotes(
            overview: overview, topics: topics, decisions: decisions, followUps: tasks,
            openQuestions: MeetingOutline.openQuestions(cards), stage: stage
        )
    }

    /// Stop every generation in flight. The callers get `CancellationError`.
    public func cancel() async {
        for task in runningCards.values { task.cancel() }
        for task in runningTopics.values { task.cancel() }
        for task in runningOverviews.values { task.cancel() }
        runningCards.removeAll()
        runningTopics.removeAll()
        runningOverviews.removeAll()
    }

    // MARK: - Instructions and prompts

    /// Three clauses, deliberately. The per-list rules are in the `@Guide`s and everything mechanical
    /// is checked in code afterwards.
    static let cardInstructions = """
        You take minutes of a work meeting. \
        Record only the business: decisions, tasks and the main facts discussed, never adding a name, number or fact. \
        Write in the language of the transcript.
        """

    /// Three clauses, as everywhere. What a point is, and how many, is in the `@Guide`.
    static let topicInstructions = """
        You write up one part of a work meeting from the notes taken during it. \
        Keep only what matters most, never adding a name, number or fact. \
        Write in the language of the notes.
        """

    /// No "past tense" here, though an overview is mostly past. Measured 2026-11-30 on the recap
    /// this replaced: with "in the past tense" the model turned every to-do into a done deed — "The
    /// revised quote was sent to Northwind by Friday" — which is a false statement read aloud to
    /// the people who know better. "Keeping each task as still to be done", with tasks given
    /// owner-first ("Budi: run two sessions"), gave "Budi will run two training sessions" and "Budi
    /// Santoso akan mengirimkan kontrak".
    static let overviewInstructions = """
        You write the key points of a meeting for someone who was not there. \
        Give the few things that matter most: what was asked, offered, agreed or left open, keeping each task as still to be done. \
        Use only what the notes say, in their language.
        """

    /// The same while the meeting is still running, when the key points are what READ OUT opens with.
    static let liveOverviewInstructions = """
        You write the key points so far of a meeting still going on, to be read aloud to the people in it. \
        Give the few things that matter most: what was asked, offered, agreed or left open, keeping each task as still to be done. \
        Use only what the notes say, in their language.
        """

    /// The stretch as "[mm:ss] You: …" lines.
    ///
    /// Nothing about what earlier cards hold. The prompt used to open with the last eight items
    /// under "Already noted, do not repeat", and the model repeated exactly those. Measured
    /// 2026-12-02 on a two-hour call cut into 47 stretches: with the list, 15 stretches ended as
    /// empty cards — every item on them a copy of an earlier one, 241 copies dropped in all — and
    /// the cards held 79 points; without it, no card was empty, 6 repeats were dropped, and the
    /// cards held 223 points. Repeats are a job for the check in code, which does not get tempted.
    static func cardPrompt(lines: [MeetingLine], title: String, language: String) -> String {
        var parts: [String] = []
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { parts.append("Meeting: \(name)") }
        parts.append("Language: \(language)")
        let transcript = lines
            .map { "[\(MeetingClock.string($0.start))] \($0.speaker.label): \($0.text.trimmingCharacters(in: .whitespacesAndNewlines))" }
            .joined(separator: "\n")
        parts.append("Transcript:\n" + transcript)
        return parts.joined(separator: "\n\n")
    }

    /// One card's items as note lines: points bare, a decision and a task under the meeting-language
    /// word for it, a task's owner first.
    static func noteLines(of card: MeetingCard, labels: NoteLabels) -> [String] {
        card.points
            + card.decisions.map { "\(labels.decided): \($0)" }
            + card.actions.map { "\(labels.willDo): \(taskLine($0))" }
    }

    /// "Budi: send the quote". Owner first — an owner in brackets after the task was read as "I
    /// will check … (Budi)" (measured 2026-11-30).
    static func taskLine(_ action: MeetingAction) -> String {
        (action.owner.map { "\($0): " } ?? "") + action.text
    }

    /// The notes of one topic's cards, each under the time it started.
    static func topicPrompt(cards: [MeetingCard], title: String, labels: NoteLabels) -> String {
        var parts: [String] = []
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { parts.append("\(labels.meeting): \(name)") }
        parts.append(labels.language)
        let notes = cards.map { card in
            "[\(MeetingClock.string(card.from))]\n" + noteLines(of: card, labels: labels).map { "- \($0)" }.joined(separator: "\n")
        }
        parts.append("\(labels.notes):\n" + notes.joined(separator: "\n"))
        return parts.joined(separator: "\n\n")
    }

    /// The topics, each with its points, then what was decided and what is to do.
    ///
    /// Headings in the meeting's language because English ones leaked: measured 2026-11-30, an
    /// Indonesian recap came back ending "To do: kirim kontrak ke Northwind (Budi Santoso)". Every
    /// point of every topic — at most eight topics of five — and six of each list: the key points
    /// are chosen from the points, so the model has to be shown them all.
    static func overviewPrompt(
        title: String, topics: [MeetingTopic], decisions: [String], followUps: [MeetingAction], localeIdentifier: String
    ) -> String {
        let labels = NoteLabels(localeIdentifier: localeIdentifier)
        var parts = [labels.language]
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { parts.append("\(labels.meeting): \(name)") }
        let lines = topics.flatMap { topic in
            (topic.title.isEmpty ? [] : ["\(topic.title):"]) + topic.points.map { "- \($0)" }
        }
        parts.append("\(labels.discussed):\n" + lines.joined(separator: "\n"))
        if !decisions.isEmpty {
            parts.append("\(labels.decided):\n" + decisions.prefix(6).map { "- \($0)" }.joined(separator: "\n"))
        }
        if !followUps.isEmpty {
            parts.append("\(labels.willDo):\n" + followUps.prefix(6).map { "- \(taskLine($0))" }.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }

    /// The prompts' headings. Indonesian and English are the languages meetings are held in; any
    /// other language gets the English headings.
    struct NoteLabels {
        var language, meeting, notes, discussed, decided, willDo: String
        /// What a summary bullet that is one of the action items opens with.
        var toDo: String { language.hasPrefix("Bahasa") ? "Tindak lanjut" : "To do" }

        init(localeIdentifier: String) {
            if Locale(identifier: localeIdentifier).language.languageCode?.identifier == "id" {
                self.init("Bahasa: Indonesia", "Rapat", "Catatan", "Dibahas", "Diputuskan", "Akan dikerjakan")
            } else {
                let name = MeetingNotesWriter.languageName(for: localeIdentifier)
                self.init("Language: \(name)", "Meeting", "Notes", "Discussed", "Decided", "Will do")
            }
        }

        /// `point` without a leading "Decided:", "Will do:" or "Discussed:". A topic sits under
        /// the heading "Discussed" already.
        func unlabelled(_ point: String) -> String {
            let trimmed = point.trimmingCharacters(in: .whitespacesAndNewlines)
            for label in [decided, willDo, discussed] where trimmed.lowercased().hasPrefix(label.lowercased() + ":") {
                let rest = trimmed.dropFirst(label.count + 1).trimmingCharacters(in: .whitespaces)
                return rest.prefix(1).uppercased() + rest.dropFirst()
            }
            return trimmed
        }

        private init(_ language: String, _ meeting: String, _ notes: String, _ discussed: String, _ decided: String, _ willDo: String) {
            self.language = language
            self.meeting = meeting
            self.notes = notes
            self.discussed = discussed
            self.decided = decided
            self.willDo = willDo
        }
    }

    /// The English name of the meeting's language, for the prompt and for sentences on screen.
    static func languageName(for localeIdentifier: String) -> String {
        let code = Locale(identifier: localeIdentifier).language.languageCode?.identifier ?? localeIdentifier
        return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? localeIdentifier
    }

    // MARK: - Generation

    /// Greedy, for the reason `TextRefiner.options` gives: temperature is what turns a record into a
    /// paraphrase.
    private static func options(maxTokens: Int) -> GenerationOptions {
        GenerationOptions(samplingMode: .greedy, maximumResponseTokens: maxTokens)
    }

    private func requireModel(_ localeIdentifier: String) throws {
        if case .unavailable(let why) = availability(localeIdentifier: localeIdentifier) {
            throw MeetingNotesFailure.modelUnavailable(why)
        }
    }

    private func generateCard(prompt: String) async throws -> MeetingNotesDraft {
        let id = UUID()
        let task = Task { try await Self.respondCard(prompt: prompt) }
        runningCards[id] = task
        defer { runningCards[id] = nil }
        do {
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled || task.isCancelled { throw CancellationError() }
            throw Self.failure(for: error)
        }
    }

    private func generateTopic(prompt: String) async throws -> MeetingTopicDraft {
        let id = UUID()
        let task = Task { try await Self.respondTopic(prompt: prompt) }
        runningTopics[id] = task
        defer { runningTopics[id] = nil }
        do {
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled || task.isCancelled { throw CancellationError() }
            throw Self.failure(for: error)
        }
    }

    private func generateOverview(prompt: String, instructions: String) async throws -> MeetingOverviewDraft {
        let id = UUID()
        let task = Task { try await Self.respondOverview(prompt: prompt, instructions: instructions) }
        runningOverviews[id] = task
        defer { runningOverviews[id] = nil }
        do {
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled || task.isCancelled { throw CancellationError() }
            throw Self.failure(for: error)
        }
    }

    /// `nonisolated` so the generation does not hold the actor and `cancel()` can run during it.
    private nonisolated static func respondCard(prompt: String) async throws -> MeetingNotesDraft {
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: Instructions(cardInstructions))
        return try await session.respond(
            to: Prompt(prompt),
            generating: MeetingNotesDraft.self,
            includeSchemaInPrompt: true,
            options: options(maxTokens: 700)
        ).content
    }

    private nonisolated static func respondTopic(prompt: String) async throws -> MeetingTopicDraft {
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: Instructions(topicInstructions))
        return try await session.respond(
            to: Prompt(prompt),
            generating: MeetingTopicDraft.self,
            includeSchemaInPrompt: true,
            options: options(maxTokens: 500)
        ).content
    }

    private nonisolated static func respondOverview(prompt: String, instructions: String) async throws -> MeetingOverviewDraft {
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: Instructions(instructions))
        return try await session.respond(
            to: Prompt(prompt),
            generating: MeetingOverviewDraft.self,
            includeSchemaInPrompt: true,
            options: options(maxTokens: 320)
        ).content
    }

    private func finish(_ call: MeetingNotesReport.Call, started: Date, attempts: Int, firings: [MeetingNotesCheck.Firing: Int], kept: Int) {
        let report = MeetingNotesReport(call: call, duration: Date().timeIntervalSince(started), attempts: attempts, firings: firings, kept: kept)
        lastReport = report
        let fired = firings.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue)=\($0.value)" }.joined(separator: ",")
        Log.engine.notice(
            "meeting notes: \(call.rawValue, privacy: .public) in \(String(format: "%.2f", report.duration), privacy: .public) s, attempts \(attempts, privacy: .public), kept \(kept, privacy: .public), checks [\(fired, privacy: .public)]"
        )
    }

    // MARK: - Error mapping

    static func failure(for error: any Error) -> MeetingNotesFailure {
        if let failure = error as? MeetingNotesFailure { return failure }
        if let generation = error as? LanguageModelSession.GenerationError {
            switch generation {
            case .guardrailViolation, .refusal:
                return .declined
            case .exceededContextWindowSize:
                return .tooLong
            case .unsupportedLanguageOrLocale:
                return .failed("The on-device model will not write notes in this language. The transcript is unaffected.")
            case .assetsUnavailable:
                return .modelUnavailable(
                    "The on-device language model is not installed yet. macOS downloads it in the background; notes will start once it is ready."
                )
            case .rateLimited:
                return .failed("macOS is throttling on-device model requests. The next notes will try again.")
            case .concurrentRequests:
                return .failed("The on-device model is busy with another request. The next notes will try again.")
            case .decodingFailure:
                return .failed("The model's notes did not come back in a usable shape. The next notes will try again.")
            case .unsupportedGuide:
                return .failed("This version of macOS cannot write meeting notes.")
            @unknown default:
                return .failed("The on-device model could not write notes this time. The next notes will try again.")
            }
        }
        return .failed("The on-device model could not write notes this time. The next notes will try again.")
    }

    static func unavailableSentence(for reason: SystemLanguageModel.Availability.UnavailableReason) -> String {
        switch reason {
        case .appleIntelligenceNotEnabled:
            "Apple Intelligence is turned off, and the live notes use its on-device model. Turn it on in System Settings → "
                + "Apple Intelligence & Siri. Recording and the transcript are unaffected."
        case .modelNotReady:
            "macOS is still downloading the on-device language model. Notes will start once it is ready; recording and "
                + "the transcript are unaffected."
        case .deviceNotEligible:
            "This Mac cannot run Apple's on-device language model, so there are no live notes. Recording and the "
                + "transcript are unaffected."
        @unknown default:
            "macOS reports its on-device language model as unavailable, so there are no live notes. Recording and the "
                + "transcript are unaffected."
        }
    }
}
