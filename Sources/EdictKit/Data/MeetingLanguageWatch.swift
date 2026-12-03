import Foundation

// MARK: - MeetingLanguageWatch

/// What a reading of a meeting amounts to as speech in its own language.
///
/// A speech model handed the wrong language does not fail: it writes confident nonsense in the
/// language it was built for, and the notes are then written from that. Measured on a real
/// fifteen-minute Indonesian call (2026-12-03): the English model wrote 175 words nobody said
/// where the Indonesian model wrote 885 that read as the conversation. Nothing can be asked of
/// either model — neither has language identification — so Edict reads a meeting in both of the
/// user's languages and compares what came out, stretch by stretch (`MeetingLanguageWeave`).
///
/// What is compared is **how many function words each reading holds in its own language**, not the
/// share `LanguageScorer` reports. The share cannot tell them apart: the nonsense is made of
/// English words too, and on that call both readings scored 0.99–1.00 as their own language. The
/// count can, because a model reading a language it does not know hears far fewer words, and
/// fewer still that are the small words of real speech. RECON, "The language of a meeting", has
/// the measurements.
public enum MeetingLanguageWatch {

    /// What one reading amounts to.
    public struct Evidence: Sendable, Hashable {
        /// Word-like tokens.
        public var words: Int
        /// Tokens that are function words or carry affixes of the reading's own language.
        public var markers: Int

        public init(words: Int = 0, markers: Int = 0) {
            self.words = words
            self.markers = markers
        }
    }

    /// Words that answer or fill in any language, and that a model writes for a grunt it cannot
    /// place. They are a quarter of what the English model wrote over that Indonesian call ("iya"
    /// comes out as "yeah"), so they are no evidence of English, and by the same rule "iya" is
    /// none of Indonesian.
    static let interjections: Set<String> = [
        "yeah", "yes", "yep", "yup", "no", "ok", "okay", "oh", "ah", "uh", "um", "mm", "hmm", "hm", "so", "well", "right",
        "ya", "iya", "oke", "eh", "nah", "lah", "sih", "kan", "dong", "deh",
    ]

    /// What `texts`, read as `localeIdentifier`, amount to.
    public static func evidence(of texts: [String], as localeIdentifier: String, scorer: LanguageScorer = LanguageScorer()) -> Evidence {
        let words = texts.joined(separator: " ")
            .split(whereSeparator: { !$0.isLetter && $0 != "'" && $0 != "’" })
            .filter { !interjections.contains($0.lowercased()) }
        let score = scorer.score(words.joined(separator: " "), as: localeIdentifier)
        return Evidence(words: score.totalTokens, markers: score.matchedTokens)
    }

    /// "Indonesian" for "id-ID". In English, as the rest of the board is.
    public static func name(_ identifier: String) -> String {
        let code = Locale(identifier: identifier).language.languageCode?.identifier ?? identifier
        return Locale(identifier: "en_US").localizedString(forLanguageCode: code) ?? identifier
    }
}
