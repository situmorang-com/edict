import Foundation

// MARK: - FillerFilter

/// Takes hesitation sounds — "uh", "um", "hmm" — out of a transcript, by rule and by language.
///
/// ## Where this runs, and why not everywhere
///
/// Measured on this user's own data on 2026-12-01 (RECON, "Fillers — which engine emits them"):
/// `DictationTranscriber`, which every live dictation uses, emitted **none** in 2,690 words, so a
/// dictation is never passed through here. `SpeechTranscriber`, which meetings and long file
/// imports use, emitted 633 in 18,364 words of meeting transcript, 483 of them "uh". So this runs
/// on meeting lines and on imported files, and nowhere else.
///
/// ## What counts as a filler
///
/// Only sounds that are never a word in the language. The idea is Handy's: it removes "um" only
/// with evidence the text is English, because "um" is a word in Portuguese and German. Edict knows
/// the language of every line, so the gate is exact:
///
/// - English loses `uh`, `um`, `er`, `erm`, `hmm`, `mm` and their stretched spellings.
/// - Indonesian loses `em`, `emm`, `hmm`, `mm`. It keeps `eh`, which opens a sentence with meaning
///   ("Eh, tunggu"), and `anu`, which stands in for a word the speaker cannot find.
/// - Any other language loses only `hmm` and `mm`.
///
/// "Like", "you know", "I mean" and "oh" are words that are sometimes fillers. Telling which needs
/// judgment, and a rule that guesses would delete meaning, so they stay. "Mhm" and "uh-huh" are
/// answers, not hesitations, and stay too.
///
/// Pure and `Sendable`. Text with nothing to remove comes back identical, byte for byte.
public enum FillerFilter {

    public struct Result: Sendable, Hashable {
        public var text: String
        /// How many fillers came out. A count, never the words — see CLAUDE.md.
        public var removed: Int
    }

    private static let english: Set<String> = [
        "uh", "uhh", "uhm", "um", "umm", "er", "erm", "hm", "hmm", "hmmm", "mm", "mmm",
    ]
    private static let indonesian: Set<String> = ["em", "emm", "emmm", "hm", "hmm", "hmmm", "mm", "mmm"]
    private static let anyLanguage: Set<String> = ["hm", "hmm", "hmmm", "mm", "mmm"]

    static func fillers(for localeIdentifier: String) -> Set<String> {
        switch CaretFit.languageCode(localeIdentifier) {
        case "en": english
        case "id", "ms": indonesian
        default: anyLanguage
        }
    }

    // MARK: Tokens

    private enum Token {
        case word(String)
        case space(String)
        case mark(Character)

        var isSpace: Bool { if case .space = self { true } else { false } }
        var mark: Character? { if case .mark(let m) = self { m } else { nil } }
    }

    /// Letters, digits, apostrophes and hyphens make one word, so "uh-huh" and "um's" are never
    /// split into a filler and a remainder.
    private static func isWordCharacter(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "'" || c == "\u{2019}" || c == "-" || c == "\u{2011}"
    }

    private static func tokenise(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var word = "", space = ""
        func flush() {
            if !word.isEmpty { tokens.append(.word(word)); word = "" }
            if !space.isEmpty { tokens.append(.space(space)); space = "" }
        }
        for c in text {
            if isWordCharacter(c) {
                if !space.isEmpty { flush() }
                word.append(c)
            } else if c.isWhitespace || c.isNewline {
                if !word.isEmpty { flush() }
                space.append(c)
            } else {
                flush()
                tokens.append(.mark(c))
            }
        }
        flush()
        return tokens
    }

    private static let terminators: Set<Character> = [".", "!", "?"]
    private static let pauses: Set<Character> = [",", "\u{2026}", ";", "\u{2014}", "\u{2013}"]

    // MARK: Strip

    public static func strip(_ text: String, localeIdentifier: String) -> Result {
        let fillers = fillers(for: localeIdentifier)
        var tokens = tokenise(text)
        guard tokens.contains(where: { if case .word(let w) = $0 { fillers.contains(w.lowercased()) } else { false } })
        else { return Result(text: text, removed: 0) }

        var removed = 0
        var i = 0
        while i < tokens.count {
            guard case .word(let word) = tokens[i], fillers.contains(word.lowercased()) else { i += 1; continue }

            // What stands before the filler, skipping spaces.
            var before = i - 1
            while before >= 0, tokens[before].isSpace { before -= 1 }
            let previousMark = before >= 0 ? tokens[before].mark : nil
            let startsSentence = before < 0
                || previousMark.map(terminators.contains) == true
                || tokens[(before + 1)..<i].contains { if case .space(let s) = $0 { s.contains(where: \.isNewline) } else { false } }

            // What follows it, with no space between: the marks that belong to the filler.
            var end = i + 1          // first token after the filler and its own marks
            var dropPrecedingPause = false
            if end < tokens.count, let next = tokens[end].mark {
                if pauses.contains(next) {
                    end += 1
                } else if next == "." {
                    // "uh..." is a trailing-off, three marks that go with the sound; "uh." closes a
                    // sentence.
                    var dots = end
                    while dots < tokens.count, tokens[dots].mark == "." { dots += 1 }
                    if dots - end >= 2 || startsSentence { end = dots } else { dropPrecedingPause = true }
                } else if terminators.contains(next) {
                    if startsSentence { end += 1 } else { dropPrecedingPause = true }
                }
            } else if end >= tokens.count {
                // The filler ends the text: a comma left dangling before it goes too.
                dropPrecedingPause = true
            }

            // The filler takes one neighbouring space with it: the one after, or at the end of the
            // text or before a closing mark, the one before.
            var start = i
            if end < tokens.count, tokens[end].isSpace, !spaceHasNewline(tokens[end]) {
                end += 1
            } else if start > 0, tokens[start - 1].isSpace, !spaceHasNewline(tokens[start - 1]) {
                start -= 1
            }
            if dropPrecedingPause, let previousMark, pauses.contains(previousMark) {
                // Everything from the pause mark up to the filler.
                start = before
            }

            let wasCapital = word.first?.isUppercase == true
            tokens.removeSubrange(start..<end)
            removed += 1
            i = start

            // A sentence that opened with the filler now opens with the next word.
            if startsSentence, wasCapital,
               let next = tokens[i...].firstIndex(where: { !$0.isSpace }),
               case .word(let following) = tokens[next] {
                tokens[next] = .word(following.prefix(1).uppercased() + following.dropFirst())
            }
        }

        var out = ""
        for token in tokens {
            switch token {
            case .word(let w): out += w
            case .space(let s): out += s
            case .mark(let m): out.append(m)
            }
        }
        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
        // Nothing but punctuation left: the line was only hesitation.
        if !trimmed.contains(where: { $0.isLetter || $0.isNumber }) {
            return Result(text: "", removed: removed)
        }
        return Result(text: trimmed, removed: removed)
    }

    private static func spaceHasNewline(_ token: Token) -> Bool {
        if case .space(let s) = token { s.contains(where: \.isNewline) } else { false }
    }
}
