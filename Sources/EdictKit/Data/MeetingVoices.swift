import Foundation

// MARK: - MeetingVoices

/// Turns the after-call transcript into meeting lines, and says who each voice is.
///
/// The live transcript knows two things about a line: the user's microphone, or the call. The
/// after-call pass runs a speaker model over the mixed recording and knows voices — "A", "B", "C" —
/// and not which of them is the user. This type joins the two: a voice that talks when the user's
/// own track has words is the user's, and every other voice is somebody on the call, to be named by
/// the user or left as its letter.
///
/// Pure and `Sendable`.
public enum MeetingVoices {

    /// The share of a voice's talking time that has to fall on the user's own track before the
    /// voice is called the user's. A guess, not a measurement: the one real meeting this was worked
    /// out on by hand had the user's voice entirely on their track and nobody else's on it.
    static let mineShare = 0.5

    // MARK: Whose voice

    /// The voices that are the user's.
    ///
    /// For each voice: how many seconds of its turns overlap the live lines from the user's track,
    /// and how many overlap the call's. The voice is the user's when more of it falls on their
    /// track than on the call's and that is at least `mineShare` of everything the voice said. A
    /// user who never unmuted has no lines, and so no voice.
    public static func mine(turns: [MeetingTranscript.Line], live: [MeetingLine]) -> Set<String> {
        let mineLive = live.filter { $0.speaker == .me }
        let othersLive = live.filter { $0.speaker == .others }
        guard !mineLive.isEmpty else { return [] }

        var total: [String: Double] = [:], onMine: [String: Double] = [:], onOthers: [String: Double] = [:]
        for turn in turns {
            guard let voice = turn.speaker, voice != "?" else { continue }
            total[voice, default: 0] += max(0, turn.end - turn.start)
            onMine[voice, default: 0] += overlap(turn.start, turn.end, with: mineLive)
            onOthers[voice, default: 0] += overlap(turn.start, turn.end, with: othersLive)
        }
        var result = Set<String>()
        for (voice, seconds) in total where seconds > 0 {
            let mine = onMine[voice] ?? 0
            if mine > (onOthers[voice] ?? 0), mine >= mineShare * seconds { result.insert(voice) }
        }
        return result
    }

    private static func overlap(_ start: Double, _ end: Double, with lines: [MeetingLine]) -> Double {
        lines.reduce(0) { sum, line in
            sum + max(0, min(end, line.end) - max(start, line.start))
        }
    }

    // MARK: Lines

    /// The tool's turns as meeting lines, in time order.
    ///
    /// - Parameters:
    ///   - fillersIn: a locale to take hesitation sounds out in, or `nil` to leave them.
    ///   - languages: the locale each of the tool's language codes stands for, for a recording
    ///     read in two. A turn in one of them carries that locale and has its fillers taken out
    ///     in it.
    public static func lines(
        from transcript: MeetingTranscript, live: [MeetingLine], fillersIn localeIdentifier: String? = nil,
        languages: [String: String] = [:]
    ) -> [MeetingLine] {
        let mine = mine(turns: transcript.lines, live: live)
        let mineLive = live.filter { $0.speaker == .me }
        let othersLive = live.filter { $0.speaker == .others }
        var out: [MeetingLine] = []
        for turn in transcript.lines {
            var text = withoutMarkers(turn.text)
            let language = turn.language.flatMap { languages[$0] }
            if let localeIdentifier { text = FillerFilter.strip(text, localeIdentifier: language ?? localeIdentifier).text }
            guard !text.isEmpty else { continue }

            let speaker: MeetingSpeaker
            if let voice = turn.speaker, voice != "?" {
                speaker = mine.contains(voice) ? .me : .others
            } else {
                // No voice to go by: the track that has words at that moment.
                let m = overlap(turn.start, turn.end, with: mineLive)
                speaker = m > 0 && m > overlap(turn.start, turn.end, with: othersLive) ? .me : .others
            }
            out.append(MeetingLine(
                speaker: speaker, start: turn.start, end: turn.end, text: text,
                voice: turn.speaker, note: note(from: turn.flags), language: language
            ))
        }
        return out.sorted { $0.start < $1.start }
    }

    /// A turn's text without the speaker-change marker Whisper sometimes writes into the words
    /// themselves: a real call's transcript held "NEW SPEAKER: Sorry, …" as if it had been said.
    static func withoutMarkers(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s*(NEW SPEAKER|SPEAKER \d+)\s*:\s*|\s*>>+\s*"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The flags that mean "a person should listen to this", as one sentence. A line the tool only
    /// had to retry was read the same way twice in the end, and is not one of them.
    static func note(from flags: [String]) -> String? {
        let raised = flags.filter { flag in
            let lower = flag.lowercased()
            return lower.contains("disagree") || lower.contains("only")
        }
        return raised.isEmpty ? nil : raised.joined(separator: "; ")
    }

    // MARK: Labels

    /// What to call the speaker of `line`: "You", the name the user gave the voice, "Speaker B",
    /// "Unknown" for words the speaker model put in nobody's mouth, or the track's own word for a
    /// live line.
    public static func label(for line: MeetingLine, names: [String: String]?) -> String {
        guard let voice = line.voice else { return line.speaker.label }
        if let name = names?[voice]?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        if line.speaker == .me { return MeetingSpeaker.me.label }
        return voice == "?" ? "Unknown" : "Speaker \(voice)"
    }

    public struct Voice: Sendable, Hashable, Identifiable {
        public var id: String { letter }
        public var letter: String
        public var isMine: Bool
        public var lineCount: Int
        public var seconds: Double
        /// When the voice first speaks: the line worth playing to find out whose it is.
        public var firstLine: MeetingLine
    }

    /// The voices in `lines`, in the order they first speak. Words in nobody's mouth are not a voice.
    public static func voices(in lines: [MeetingLine]) -> [Voice] {
        var order: [String] = []
        var byLetter: [String: Voice] = [:]
        for line in lines.sorted(by: { $0.start < $1.start }) {
            guard let letter = line.voice, letter != "?" else { continue }
            if var voice = byLetter[letter] {
                voice.lineCount += 1
                voice.seconds += max(0, line.end - line.start)
                byLetter[letter] = voice
            } else {
                order.append(letter)
                byLetter[letter] = Voice(
                    letter: letter, isMine: line.speaker == .me, lineCount: 1,
                    seconds: max(0, line.end - line.start), firstLine: line
                )
            }
        }
        return order.compactMap { byLetter[$0] }
    }

    // MARK: Edits

    /// Give a voice a name, or take it away with an empty one.
    public static func rename(_ letter: String, to name: String, in record: inout MeetingRecord) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var names = record.speakerNames ?? [:]
        if trimmed.isEmpty { names[letter] = nil } else { names[letter] = trimmed }
        record.speakerNames = names.isEmpty ? nil : names
    }

    /// Say that a voice is, or is not, the user's — for when the overlap rule got it wrong.
    public static func setMine(_ letter: String, _ isMine: Bool, in record: inout MeetingRecord) {
        guard var lines = record.accurateLines else { return }
        for index in lines.indices where lines[index].voice == letter {
            lines[index].speaker = isMine ? .me : .others
        }
        record.accurateLines = lines
    }
}
