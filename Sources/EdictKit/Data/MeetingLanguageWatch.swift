import Foundation

// MARK: - MeetingLanguageWatch

/// Decides, from two readings of the same opening minutes, which language a meeting is in.
///
/// A speech model handed the wrong language does not fail: it writes confident nonsense in the
/// language it was built for, and the notes are then written from that. Measured on a real
/// fifteen-minute Indonesian call (2026-12-03): the English model wrote 175 words nobody said
/// where the Indonesian model wrote 885 that read as the conversation. Nothing can be asked of
/// either model — neither has language identification — so while a meeting opens Edict reads it
/// in both of the user's languages and compares what came out.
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

    public enum Verdict: Sendable, Hashable {
        /// The meeting is in the language it is being read in.
        case keep
        /// The other reading is the real one.
        case change
        /// Not enough said yet to tell.
        case undecided
    }

    /// The fewest markers the stronger reading must hold before anything is decided while the
    /// meeting runs. About a minute of one person talking.
    public static let enoughMarkers = 25
    /// The same, for the decision taken when a meeting ends before `enoughMarkers` was reached: a
    /// two-minute call still deserves the right language, and there is no later chance.
    public static let enoughMarkersAtTheEnd = 12
    /// How many times the loser's markers the winner must hold.
    public static let ratio = 2.5
    /// How long the two readings run side by side before Edict stops waiting and keeps the
    /// language it started in. Reading twice costs a second analyzer per track.
    public static let longestWatch: TimeInterval = 600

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

    /// Which reading to believe.
    /// - Parameter atTheEnd: the meeting is over, so this is the last chance to decide.
    public static func verdict(current: Evidence, other: Evidence, atTheEnd: Bool = false) -> Verdict {
        let enough = atTheEnd ? enoughMarkersAtTheEnd : enoughMarkers
        guard max(current.markers, other.markers) >= enough else { return .undecided }
        if Double(other.markers) >= ratio * Double(max(current.markers, 1)) { return .change }
        if Double(current.markers) >= ratio * Double(max(other.markers, 1)) { return .keep }
        return .undecided
    }

    /// "Indonesian" for "id-ID". In English, as the rest of the board is.
    public static func name(_ identifier: String) -> String {
        let code = Locale(identifier: identifier).language.languageCode?.identifier ?? identifier
        return Locale(identifier: "en_US").localizedString(forLanguageCode: code) ?? identifier
    }

    /// The sentence the board shows after a change.
    public static func notice(from old: String, to new: String) -> String {
        "Edict started this meeting in \(name(old)), heard \(name(new)) and changed to it. "
            + "The transcript was written again from the start."
    }
}
