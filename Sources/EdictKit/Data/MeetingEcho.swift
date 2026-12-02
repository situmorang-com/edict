import Foundation

// MARK: - MeetingEcho

/// Tells a microphone line that is only the call coming out of the speakers from one the user
/// said.
///
/// ## What goes wrong without it
///
/// A meeting is two tracks: the call app's output ("Them") and the microphone ("You"). With the
/// call on the Mac's speakers the microphone hears the other people too, and its transcriber
/// writes them down a second time, as the user. Measured on 2026-12-02 on a live Teams call with
/// the built-in speakers and the built-in microphone (RECON, "Echo — the microphone hearing the
/// call"): of 43 microphone lines, 41 repeated a call line and one more was a lone full stop.
///
/// ## The rule
///
/// A microphone line is echo when at least `coverage` of its words appear, in order, in what the
/// call said *while that line was being spoken*. Both halves were measured on that call:
///
/// - **Words.** The 41 echoed lines were covered 0.67–1.00 (the microphone mishears a word or two
///   through the room); the one line that was not echo was covered 0.00. `coverage` sits in the
///   gap. One line is thin evidence for the "kept" side: the user hardly spoke on that call.
/// - **Time.** Echo is simultaneous: the microphone line started a median 0.1 s before the call
///   line it repeated. So only call lines overlapping the microphone line count, with `leadPad`
///   and `tailPad` of slack for the two transcribers cutting their lines in different places.
///   That is what keeps a reply — "Thursday then." said *after* "So, Thursday then?" — from being
///   taken for echo: it starts after the other line has ended.
///
/// What this cannot do: where the user talks over the others, the microphone line is a mix, and it
/// is kept or dropped whole by which side has more of its words. And a one-word answer said at the
/// same moment the same word comes out of the speakers is dropped. The recording is untouched
/// either way; only the live transcript is filtered.
///
/// Pure. Words only ever stay in memory here; nothing is logged but counts.
public enum MeetingEcho {

    /// The share of a microphone line's words the call must account for.
    public static let coverage = 0.6
    /// How long before a microphone line starts a call line may have ended and still count.
    public static let tailPad: TimeInterval = 0.5
    /// How long after a microphone line ends a call line may start and still count.
    public static let leadPad: TimeInterval = 1.0
    /// How far back a still-forming microphone line is compared with what the call has said.
    public static let volatileReach: TimeInterval = 15

    // MARK: Words

    /// Lowercased words with the punctuation gone, apostrophes kept ("that's" is one word).
    static func words(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        for character in text.lowercased() {
            if character.isLetter || character.isNumber || character == "'" || character == "\u{2019}" {
                current.append(character == "\u{2019}" ? "'" : character)
            } else if !current.isEmpty {
                words.append(current)
                current = ""
            }
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    /// The share of `words` that appear in `other` in the same order: the longest common
    /// subsequence over the count. Zero for no words.
    static func covered(_ words: [String], by other: [String]) -> Double {
        guard !words.isEmpty, !other.isEmpty else { return 0 }
        var previous = [Int](repeating: 0, count: other.count + 1)
        var current = previous
        for word in words {
            for (j, candidate) in other.enumerated() {
                current[j + 1] = word == candidate ? previous[j] + 1 : max(previous[j + 1], current[j])
            }
            swap(&previous, &current)
        }
        return Double(previous[other.count]) / Double(words.count)
    }

    // MARK: Lines

    /// The words the call said while `line` was being spoken.
    private static func callWords(around line: MeetingLine, in lines: [MeetingLine]) -> [String] {
        lines
            .filter { $0.speaker == .others && $0.start - leadPad <= line.end && $0.end + tailPad >= line.start }
            .sorted { $0.start < $1.start }
            .flatMap { words($0.text) }
    }

    /// Whether a microphone line only repeats the call. Always false for a call line.
    public static func isEcho(_ line: MeetingLine, in lines: [MeetingLine]) -> Bool {
        guard line.speaker == .me else { return false }
        let own = words(line.text)
        guard !own.isEmpty else { return false }
        return covered(own, by: callWords(around: line, in: lines)) >= coverage
    }

    /// The microphone lines already kept that a newly arrived call line shows to be echo.
    ///
    /// The two transcribers finish their lines in either order, so a microphone line is often
    /// kept before the call line it repeats exists.
    public static func echoes(revealedBy callLine: MeetingLine, in lines: [MeetingLine]) -> [UUID] {
        guard callLine.speaker == .others else { return [] }
        let all = lines.contains(where: { $0.id == callLine.id }) ? lines : lines + [callLine]
        return all
            .filter { $0.speaker == .me && callLine.start - leadPad <= $0.end && callLine.end + tailPad >= $0.start }
            .filter { isEcho($0, in: all) }
            .map(\.id)
    }

    // MARK: The line still forming

    /// Whether the microphone's unfinished text is the call being heard, so it is not shown.
    ///
    /// - Parameters:
    ///   - callVolatile: the call's own unfinished text.
    ///   - now: seconds from the start of the meeting.
    public static func isEcho(
        volatile text: String, lines: [MeetingLine], callVolatile: String, now: TimeInterval
    ) -> Bool {
        let own = words(text)
        guard !own.isEmpty else { return false }
        let recent = lines
            .filter { $0.speaker == .others && $0.end >= now - volatileReach }
            .sorted { $0.start < $1.start }
            .flatMap { words($0.text) }
        return covered(own, by: recent + words(callVolatile)) >= coverage
    }

    /// A line with no letter or digit in it — the lone "." a transcriber returns for a breath.
    public static func isEmpty(_ text: String) -> Bool {
        !text.contains { $0.isLetter || $0.isNumber }
    }
}
