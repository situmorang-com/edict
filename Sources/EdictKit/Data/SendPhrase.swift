import Foundation

/// "…and tell her I'll be late, send it" — a dictation that ends by asking to be sent.
///
/// The phrase is removed and Return is pressed instead of the phrase being typed. FluidVoice and
/// Aqua Voice both do this; the rule here is narrower than either, because a wrong Return sends a
/// message that cannot be unsent:
///
/// - **Only at the very end.** "Send it to Budi tomorrow" starts with the phrase and is a sentence.
/// - **Only as whole words.** "Resend it" is not "send it".
/// - **Only a phrase the user has listed.** There is no built-in vocabulary beyond the two defaults,
///   and the feature is off until it is switched on.
///
/// What the engine does with the phrase was measured, not assumed (RECON, "Spoken punctuation"):
/// it joins it to the sentence with a comma — "Remind me to call Budi tomorrow, send it" — and for
/// Indonesian with nothing at all. So the comma and space in front are removed with the phrase, and
/// a full stop the engine put after it goes too.
///
/// Pure. The pressing of Return, and every check that has to pass first, is `TextInjector`'s.
public enum SendPhrase {

    public struct Result: Sendable, Hashable {
        /// The dictation with the phrase removed. Empty when the phrase was all that was said —
        /// which is a real request: send what is already in the field.
        public var text: String
        public var matched: Bool
    }

    public static func strip(_ text: String, phrases: [String]) -> Result {
        let trailing = CharacterSet(charactersIn: ".!?\u{2026}").union(.whitespacesAndNewlines)
        let body = text.trimmingCharacters(in: trailing)
        guard !body.isEmpty else { return Result(text: text, matched: false) }
        let lowered = body.lowercased()

        // Longest first, so "send it now" is not left as "… now" by a shorter "send it".
        let candidates = phrases
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }

        for phrase in candidates where lowered.hasSuffix(phrase) {
            let cut = body.index(body.endIndex, offsetBy: -phrase.count)
            // A whole word: the character before the phrase must not be part of one.
            if cut > body.startIndex {
                let before = body[body.index(before: cut)]
                if before.isLetter || before.isNumber { continue }
            }
            let leading = CharacterSet(charactersIn: ",;:\u{2014}\u{2013}-").union(.whitespacesAndNewlines)
            let kept = String(body[..<cut]).trimmingCharactersAtEnd(in: leading)
            return Result(text: kept, matched: true)
        }
        return Result(text: text, matched: false)
    }
}

private extension String {
    func trimmingCharactersAtEnd(in set: CharacterSet) -> String {
        var scalars = unicodeScalars
        while let last = scalars.last, set.contains(last) { scalars.removeLast() }
        return String(scalars)
    }
}
