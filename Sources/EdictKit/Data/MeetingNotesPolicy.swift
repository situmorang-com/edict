import Foundation

/// When the live board writes its next card of pointers, and which lines go into it.
///
/// Pure and clock-free — `now` is a parameter — so every timing rule here is a unit test rather
/// than a two-minute wait. The meeting controller asks ``batch(lines:coveredThrough:lastCardAt:meetingStartedAt:now:force:)``
/// on a timer and whenever a line finishes; a non-nil answer is what it sends to
/// `MeetingNotesWriter.card(for:earlier:title:localeIdentifier:)`.
///
/// **Why a word floor and not just a clock.** A card is read aloud as a recap, so a card written
/// from twelve words of "can you hear me? — yes, one sec" is noise on the board and a wasted model
/// call. Two minutes of real talk is a few hundred words; forty is the floor below which a stretch
/// rarely holds a point. A quiet meeting must still move, though, so after twice the interval a
/// smaller stretch is accepted.
///
/// **Why a ceiling.** The on-device model's context is 8192 tokens (RECON, "On-device text
/// refinement"), shared by the instructions, the schema, the "already noted" list, the transcript
/// and the answer. Indonesian tokenises at a worse rate than English, so the ceiling is set in words
/// well inside it; a backlog bigger than one batch (the model was busy, or unavailable for a while)
/// is drained one batch per call rather than sent whole.
public struct MeetingNotesPolicy: Sendable {
    /// Try to write a card this often, in seconds.
    public var interval: TimeInterval = 120
    /// …when at least this many new words have been said.
    public var minWords = 40
    /// After this long since the last card, a smaller stretch is accepted…
    public var lowWordsAfter: TimeInterval = 240
    /// …of at least this many words.
    public var lowMinWords = 12
    /// The most words one card call is given. A longer backlog goes out in several batches.
    public var maxBatchWords = 1200

    public init() {}

    /// The lines not yet covered by a card that should be sent now, oldest first, or `nil` to wait.
    ///
    /// - Parameters:
    ///   - lines: every finished line of the meeting so far, in any order (the two tracks finish
    ///     their lines independently).
    ///   - coveredThrough: the `end` of the last line a card was written from; lines ending after it
    ///     are new. `0` before the first card.
    ///   - lastCardAt: when the last card was written, or `nil` before the first.
    ///   - force: the user pressed "notes now", or the meeting is ending. Any stretch of one word or
    ///     more goes, whatever the clock says.
    ///
    /// The batch is capped at ``maxBatchWords`` even when forced, so a caller finishing a meeting
    /// must keep asking until this returns `nil`.
    ///
    /// A line is "new" by its *end* time. A line from the other track that finishes late but ended
    /// before `coveredThrough` is therefore never carded — it is in the transcript, just not in a
    /// card. Accepted: at a two-minute cadence that window is the length of one overlapping
    /// sentence, and re-sending covered lines would repeat pointers instead.
    public func batch(
        lines: [MeetingLine],
        coveredThrough: TimeInterval,
        lastCardAt: Date?,
        meetingStartedAt: Date,
        now: Date,
        force: Bool
    ) -> [MeetingLine]? {
        let pending = lines
            .filter { $0.end > coveredThrough && $0.wordCount > 0 }
            .sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        let words = pending.reduce(0) { $0 + $1.wordCount }
        guard words > 0 else { return nil }

        if !force {
            let since = now.timeIntervalSince(lastCardAt ?? meetingStartedAt)
            // A full batch never waits: holding it only grows a backlog the next call cannot take.
            let full = words >= maxBatchWords
            let due = since >= interval && words >= minWords
            let dueQuietly = since >= lowWordsAfter && words >= lowMinWords
            guard full || due || dueQuietly else { return nil }
        }
        return capped(pending)
    }

    /// The earliest moment the next card can be written on the clock alone, for the board's
    /// "next notes at" caption. The word floor may still make it wait longer.
    public func nextDue(lastCardAt: Date?, meetingStartedAt: Date) -> Date {
        (lastCardAt ?? meetingStartedAt).addingTimeInterval(interval)
    }

    /// The oldest lines up to ``maxBatchWords``. Always at least one line, so a single line longer
    /// than the ceiling (a long monologue the recogniser never broke) still moves the meeting on
    /// instead of blocking it for ever; the writer's own length check catches it if it cannot fit.
    func capped(_ pending: [MeetingLine]) -> [MeetingLine] {
        var taken: [MeetingLine] = []
        var words = 0
        for line in pending {
            if !taken.isEmpty, words + line.wordCount > maxBatchWords { break }
            taken.append(line)
            words += line.wordCount
        }
        return taken
    }
}

/// Meeting time as the board, the prompt and the Markdown export all print it.
public enum MeetingClock {
    /// `mm:ss` from the start of the meeting. Minutes are not wrapped into hours: "75:03" reads
    /// unambiguously on a board and sorts as text, which "1:15:03" next to "59:58" does not.
    public static func string(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
