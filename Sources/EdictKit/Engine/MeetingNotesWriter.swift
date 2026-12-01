import Foundation
import FoundationModels

// MARK: - Failure

/// Everything the meeting notes writer can fail with, each carrying a sentence for the board.
///
/// A failure never costs the meeting anything: the transcript is already saved, a failed card is
/// retried with the next batch, and a failed summary leaves the previous one standing.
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
    /// The summary twice contained a figure that is in neither the previous summary nor the card.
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
            "The recap mentioned a figure nobody said, so the previous recap was kept."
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
    public enum Call: String, Sendable, Hashable { case card, summary }

    public var call: Call
    /// Wall-clock seconds for the whole call, both attempts included.
    public var duration: TimeInterval
    /// 1, or 2 when the first answer failed a check and the model was asked again.
    public var attempts: Int
    /// How often each deterministic check fired on this call.
    public var firings: [MeetingNotesCheck.Firing: Int]
    /// Items on the card, or words in the summary, after the checks.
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
    @Guide(description: "What the group decided or agreed. Empty if nothing was decided.", .maximumCount(3))
    var decisions: [String]
    @Guide(description: "Tasks a person said they will do. Empty if none.", .maximumCount(4))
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

// MARK: - Writer

/// Writes the live board's pointers and its running summary, entirely on this Mac.
///
/// Two small calls rather than one large one. A card reads the new stretch of transcript; the summary
/// reads only the previous summary and the new card's items, never the raw transcript, so its input
/// stays a few hundred words however long the meeting runs and the 8192-token context is never
/// approached after three hours.
///
/// Every answer is checked in code before it is used, because a prompt is not a guard
/// (`MeetingNotesCheck`): a figure nobody said is dropped, a pointer already on the board is
/// dropped, an owner whose name was never said loses the name, and a summary that changed language
/// or gained a figure is asked for once more and otherwise discarded in favour of the last good one.
///
/// A fresh `LanguageModelSession` per call and greedy sampling, as in `TextRefiner`: a reused
/// session would let the previous stretch condition the next, and temperature is what turns notes
/// into embroidery.
public actor MeetingNotesWriter {

    private let model = SystemLanguageModel.default
    private var running: [UUID: Task<String, any Error>] = [:]
    private var runningCards: [UUID: Task<MeetingNotesDraft, any Error>] = [:]

    /// What the last call did, in counts. Read by the controller for its log line and by the gated
    /// tests for their measurements.
    public private(set) var lastReport: MeetingNotesReport?

    /// The summary's ceiling in words: about forty-five seconds read aloud, which is as long as a
    /// recap can run before the room stops listening.
    static let summaryWordLimit = 120
    /// How many earlier items are shown to the card call as "already noted". All earlier items are
    /// still checked for duplicates in code; this only bounds the prompt.
    static let alreadyNotedInPrompt = 8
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
    public func card(
        for lines: [MeetingLine],
        earlier: [MeetingCard],
        title: String,
        localeIdentifier: String
    ) async throws -> MeetingCard {
        let spoken = lines.filter { $0.wordCount > 0 }.sorted { $0.start < $1.start }
        guard let first = spoken.first else { throw MeetingNotesFailure.nothingToWrite }
        try requireModel(localeIdentifier)

        let started = Date()
        let source = spoken.map(\.text).joined(separator: "\n")
        let earlierItems = earlier.flatMap(MeetingNotesCheck.items(of:))
        let language = Self.languageName(for: localeIdentifier)
        var prompt = Self.cardPrompt(lines: spoken, alreadyNoted: Array(earlierItems.suffix(Self.alreadyNotedInPrompt)), title: title, language: language)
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
                return MeetingCard(from: first.start, to: spoken.map(\.end).max() ?? first.end)
            }
            let vetted = MeetingNotesCheck.vet(
                points: draft.points,
                decisions: draft.decisions,
                actions: draft.actions.map { MeetingAction(text: $0.task, owner: $0.owner) },
                source: title + "\n" + source,
                earlier: earlierItems
            )
            firings.merge(vetted.firings, uniquingKeysWith: +)
            let card = MeetingCard(
                from: first.start, to: spoken.map(\.end).max() ?? first.end,
                points: vetted.points, decisions: vetted.decisions, actions: vetted.actions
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

    // MARK: Summary

    /// The running summary, rewritten to cover `card` too: three to six sentences a person can read
    /// aloud, in the meeting's language, at most ``summaryWordLimit`` words. An empty card returns
    /// `previous` without calling the model.
    ///
    /// Throws ``MeetingNotesFailure/languageDrifted`` or ``MeetingNotesFailure/inventedNumber`` when
    /// both attempts fail a check; the caller keeps `previous`. A recap that is merely too long is
    /// asked for once more, shorter, and then cut in code — see `MeetingNotesCheck.trimmed`.
    public func updatedSummary(previous: String, adding card: MeetingCard, localeIdentifier: String) async throws -> String {
        let previous = previous.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !card.isEmpty else { return previous }
        try requireModel(localeIdentifier)

        let started = Date()
        let language = Self.languageName(for: localeIdentifier)
        let basis = ([previous] + MeetingNotesCheck.items(of: card)).joined(separator: "\n")
        var prompt = Self.summaryPrompt(previous: previous, card: card, localeIdentifier: localeIdentifier)

        var attempts = 0
        var firings: [MeetingNotesCheck.Firing: Int] = [:]
        var failure = MeetingNotesFailure.failed("The recap could not be written this time. The previous recap was kept.")
        while attempts < 2 {
            attempts += 1
            let raw = try await generateText(prompt: prompt, instructions: Self.summaryInstructions, maxTokens: 450)
            let verdict = MeetingNotesCheck.vetSummary(raw, basis: basis, wordLimit: Self.summaryWordLimit, finalAttempt: attempts == 2)
            firings.merge(verdict.firings, uniquingKeysWith: +)
            switch verdict.result {
            case .success(let summary):
                finish(.summary, started: started, attempts: attempts, firings: firings, kept: CleanUpCheck.words(in: summary).count)
                return summary
            case .failure(let problem):
                failure = problem
                try Task.checkCancellation()
                // Greedy sampling answers an identical prompt identically, so the retry has to say
                // what went wrong — one plain sentence, appended rather than added to the
                // instructions, so it does not dilute them on the first attempt.
                switch problem {
                case .languageDrifted: prompt += "\n\nWrite the recap in \(language)."
                case .inventedNumber: prompt += "\n\nUse no number that is not written above."
                default: prompt += "\n\nWrite at most six short sentences in all, merging older points."
                }
            }
        }
        finish(.summary, started: started, attempts: attempts, firings: firings, kept: 0)
        throw failure
    }

    /// Stop every generation in flight. The callers get `CancellationError`.
    public func cancel() async {
        for task in running.values { task.cancel() }
        for task in runningCards.values { task.cancel() }
        running.removeAll()
        runningCards.removeAll()
    }

    // MARK: - Instructions and prompts

    /// Three clauses, deliberately. The per-list rules are in the `@Guide`s and everything mechanical
    /// is checked in code afterwards.
    static let cardInstructions = """
        You take minutes of a work meeting. \
        Record only the business: decisions, tasks and the main facts discussed, never adding a name, number or fact. \
        Write in the language of the transcript.
        """

    /// No "past tense" here, though the recap is mostly past. Measured 2026-11-30: with "in the past
    /// tense" the model turned every to-do into a done deed — "The revised quote was sent to
    /// Northwind by Friday" — which is a false statement read aloud to the people who know better.
    /// "Keeping each task as still to be done", with tasks given owner-first ("Budi: run two
    /// sessions"), gave "Budi will run two training sessions" and "Budi Santoso akan mengirimkan
    /// kontrak".
    static let summaryInstructions = """
        You write a short recap of a meeting so far, to be read aloud to the people in it. \
        Combine the earlier recap and the new notes into three to six plain sentences, keeping each task as still to be done. \
        Use only what they say, in their language.
        """

    /// The stretch as "[mm:ss] You: …" lines, after the earlier items the model must not repeat.
    static func cardPrompt(lines: [MeetingLine], alreadyNoted: [String], title: String, language: String) -> String {
        var parts: [String] = []
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { parts.append("Meeting: \(name)") }
        parts.append("Language: \(language)")
        if !alreadyNoted.isEmpty {
            parts.append("Already noted, do not repeat:\n" + alreadyNoted.map { "- \($0)" }.joined(separator: "\n"))
        }
        let transcript = lines
            .map { "[\(MeetingClock.string($0.start))] \($0.speaker.label): \($0.text.trimmingCharacters(in: .whitespacesAndNewlines))" }
            .joined(separator: "\n")
        parts.append("Transcript:\n" + transcript)
        return parts.joined(separator: "\n\n")
    }

    /// The previous recap and the card, under headings in the meeting's language.
    ///
    /// Headings in the meeting's language because English ones leaked: measured 2026-11-30, an
    /// Indonesian recap came back ending "To do: kirim kontrak ke Northwind (Budi Santoso)", and an
    /// empty "(nothing yet)" recap was narrated as "Tidak ada rekaman sebelumnya". So an empty recap
    /// is left out altogether, and a task's owner comes first ("Budi: …") — an owner in brackets after
    /// the task was read as "I will check … (Budi)".
    static func summaryPrompt(previous: String, card: MeetingCard, localeIdentifier: String) -> String {
        let labels = SummaryLabels(localeIdentifier: localeIdentifier)
        var parts = [labels.language]
        if !previous.isEmpty { parts.append("\(labels.recap):\n\(previous)") }
        var notes: [String] = []
        if !card.points.isEmpty {
            notes.append("\(labels.discussed):\n" + card.points.map { "- \($0)" }.joined(separator: "\n"))
        }
        if !card.decisions.isEmpty {
            notes.append("\(labels.decided):\n" + card.decisions.map { "- \($0)" }.joined(separator: "\n"))
        }
        if !card.actions.isEmpty {
            notes.append("\(labels.willDo):\n" + card.actions.map { action in
                "- " + (action.owner.map { "\($0): " } ?? "") + action.text
            }.joined(separator: "\n"))
        }
        parts.append("\(labels.newNotes):\n" + notes.joined(separator: "\n"))
        return parts.joined(separator: "\n\n")
    }

    /// The summary prompt's headings. Indonesian and English are the languages meetings are held in;
    /// any other language gets the English headings.
    struct SummaryLabels {
        var language, recap, newNotes, discussed, decided, willDo: String

        init(localeIdentifier: String) {
            if Locale(identifier: localeIdentifier).language.languageCode?.identifier == "id" {
                self.init("Bahasa: Indonesia", "Rangkuman sejauh ini", "Catatan baru", "Dibahas", "Diputuskan", "Akan dikerjakan")
            } else {
                let name = MeetingNotesWriter.languageName(for: localeIdentifier)
                self.init("Language: \(name)", "Recap so far", "New notes", "Discussed", "Decided", "Will do")
            }
        }

        private init(_ language: String, _ recap: String, _ newNotes: String, _ discussed: String, _ decided: String, _ willDo: String) {
            self.language = language
            self.recap = recap
            self.newNotes = newNotes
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

    private func generateText(prompt: String, instructions: String, maxTokens: Int) async throws -> String {
        let id = UUID()
        let task = Task { try await Self.respondText(prompt: prompt, instructions: instructions, maxTokens: maxTokens) }
        running[id] = task
        defer { running[id] = nil }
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

    private nonisolated static func respondText(prompt: String, instructions: String, maxTokens: Int) async throws -> String {
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: Instructions(instructions))
        return try await session.respond(to: Prompt(prompt), options: options(maxTokens: maxTokens)).content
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
