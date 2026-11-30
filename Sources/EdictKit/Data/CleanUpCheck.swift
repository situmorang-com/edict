import CryptoKit
import Foundation

/// What a clean-up must not do to a dictation, checked in code after the model has answered.
///
/// The instructions already say all of this — "add nothing, lose nothing" are rules 1 and 2 — and
/// that is exactly why it is checked again here. A prompt is a request; on a ~3B on-device model it
/// is honoured most of the time, and "most of the time" is not a property a transcription tool can
/// advertise. `TextRefiner.languageDrifted` set the pattern: ask the model, then verify the answer
/// with something that cannot be talked out of it.
///
/// The failures these exist for are other people's, read in public and not reproduced here: a
/// reviewer of superwhisper found a figure transposed by its clean-up, and FluidVoice's tracker
/// has the model *answering* the dictation instead of cleaning it (#388). See
/// `docs/COMPARISON-dictation-apps.md`, idea F.
///
/// A failed check never loses the dictation. The caller inserts what was said, unrefined, and the
/// history row says which check failed.
///
/// **Only for `cleanUp`.** A one-sentence summary is supposed to be shorter and to leave figures
/// out; bullets drop the speaker's own numbering on purpose.
public enum CleanUpCheck {

    public enum Violation: Sendable, Hashable {
        /// A number the speaker said is missing from the output, or appears fewer times.
        case numberLost(String)
        /// A dictionary term that was in the dictation is gone.
        case termLost(String)
        /// The output is much longer than the input: the model wrote something rather than
        /// cleaning something.
        case grew(inputWords: Int, outputWords: Int)
        /// Too few of the speaker's own words survive: a paraphrase, or an answer.
        case rewrote(kept: Int, of: Int)

        /// One sentence for the history pane. Says what was found and what was done about it; the
        /// number and the term are the user's own words, shown on their own screen.
        public var sentence: String {
            switch self {
            case .numberLost(let number):
                "The clean-up dropped or changed the number \(number), so your dictation was inserted as you said it."
            case .termLost(let term):
                "The clean-up dropped \u{201C}\(term)\u{201D}, which is in your dictionary, so your dictation was inserted as you said it."
            case .grew(let input, let output):
                "The clean-up came back at \(output) words for \(input) said, so your dictation was inserted as you said it."
            case .rewrote:
                "The clean-up reworded most of what you said, so your dictation was inserted as you said it."
            }
        }

        /// A word for the log. Never the number or the term themselves.
        public var kind: String {
            switch self {
            case .numberLost: "numberLost"
            case .termLost: "termLost"
            case .grew: "grew"
            case .rewrote: "rewrote"
            }
        }
    }

    /// Output may run to this many times the input's words, plus `growthSlack`. Clean-up removes
    /// filler and adds punctuation; it has no business adding a third again.
    static let growthFactor = 1.3
    /// Slack for very short dictations, where one added word is a large fraction.
    static let growthSlack = 6
    /// At least this share of the input's distinct words must still be there. Half, deliberately
    /// loose: removing filler and false starts legitimately loses words, and the check is for an
    /// answer or a paraphrase, not for a tidy-up.
    static let retainedShare = 0.5
    /// Below this many words the retained-share check says nothing useful.
    static let retainedMinimumWords = 5

    /// The first rule the output breaks, or `nil` when it breaks none.
    ///
    /// - Parameters:
    ///   - protectedTerms: the dictionary's terms and correction targets. Only the ones actually
    ///     present in `input` are required of `output`.
    ///   - checksWording: false for the formal and casual tones, whose whole job is to change the
    ///     speaker's words ("gue gak tau" → "Saya tidak tahu" keeps none of them).
    public static func firstViolation(
        input: String,
        output: String,
        protectedTerms: [String] = [],
        checksWording: Bool = true
    ) -> Violation? {
        // 1. Numbers. A multiset: "5 and 5" must not come back as one "5".
        var remaining = Dictionary(grouping: numbers(in: output), by: { $0 }).mapValues(\.count)
        for number in numbers(in: input) {
            guard let left = remaining[number], left > 0 else { return .numberLost(number) }
            remaining[number] = left - 1
        }

        // 2. Dictionary terms that were said.
        let loweredInput = input.lowercased()
        let loweredOutput = output.lowercased()
        for term in protectedTerms {
            let needle = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard needle.count >= 2 else { continue }
            if containsWholePhrase(loweredInput, needle), !containsWholePhrase(loweredOutput, needle) {
                return .termLost(term)
            }
        }

        // 3. Length.
        let inputWords = words(in: input)
        let outputWords = words(in: output)
        let ceiling = Int((Double(inputWords.count) * growthFactor).rounded(.up)) + growthSlack
        if outputWords.count > ceiling {
            return .grew(inputWords: inputWords.count, outputWords: outputWords.count)
        }

        // 4. The speaker's own words.
        if checksWording {
            let said = Set(inputWords)
            if said.count >= retainedMinimumWords {
                let kept = said.intersection(Set(outputWords)).count
                if Double(kept) < Double(said.count) * retainedShare {
                    return .rewrote(kept: kept, of: said.count)
                }
            }
        }
        return nil
    }

    /// Digit runs, with the separators that belong to one number kept together and thousands commas
    /// removed, so "1,200" and "1200" are the same number and "5:10" is one token.
    static func numbers(in text: String) -> [String] {
        var found: [String] = []
        var current = ""
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            if character.isASCII, character.isNumber {
                current.append(character)
            } else if !current.isEmpty, ".,:".contains(character),
                      index + 1 < characters.count, characters[index + 1].isASCII, characters[index + 1].isNumber {
                if character != "," { current.append(character) }
            } else if !current.isEmpty {
                found.append(current)
                current = ""
            }
        }
        if !current.isEmpty { found.append(current) }
        return found
    }

    /// Lowercased words with punctuation stripped from both ends. Apostrophes inside stay.
    static func words(in text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .map { $0.trimmingCharacters(in: .punctuationCharacters.union(.symbols)) }
            .filter { !$0.isEmpty }
    }

    /// `needle` present in `haystack` with no letter or digit immediately either side.
    static func containsWholePhrase(_ haystack: String, _ needle: String) -> Bool {
        var searchStart = haystack.startIndex
        while let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            let beforeOK = range.lowerBound == haystack.startIndex
                || !isWordCharacter(haystack[haystack.index(before: range.lowerBound)])
            let afterOK = range.upperBound == haystack.endIndex
                || !isWordCharacter(haystack[range.upperBound])
            if beforeOK, afterOK { return true }
            searchStart = haystack.index(after: range.lowerBound)
        }
        return false
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    /// A short, stable fingerprint of an instruction text.
    ///
    /// Stored with each refinement so the history pane can show the instructions that were sent and
    /// say plainly when the wording has changed since. Twelve hex characters of SHA-256 — stable
    /// across launches, which `hashValue` is not — rather than the two kilobytes of text itself.
    public static func fingerprint(of instructions: String) -> String {
        SHA256.hash(data: Data(instructions.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }
}
