import Foundation

// MARK: - What the user changed

/// A word or short phrase of a dictation that the user replaced by hand.
///
/// Read out of somebody else's text field, so it lives in memory and nowhere else: it is never
/// logged, never written to history, and reaches disk only if the user accepts the suggestion it
/// becomes — at which point it is a dictionary entry they chose to make.
public struct EditSubstitution: Sendable, Hashable {
    /// What Edict typed.
    public var heard: String
    /// What is there now.
    public var typed: String

    public init(heard: String, typed: String) {
        self.heard = heard
        self.typed = typed
    }
}

extension EditCheck {

    /// Dictations longer than this are not examined for replacements. The alignment is a full
    /// table, and a dictation this long that was edited is being rewritten, not corrected.
    static let substitutionWordCeiling = 400
    /// A replacement spans at most this many words on either side: "cloud code" for "Claude Code"
    /// is a correction, a rewritten clause is not.
    static let substitutionSpan = 3

    /// The short replacements between what Edict inserted and what the field holds now.
    ///
    /// Each one is anchored: it sits between words that did *not* change, so there is no doubt
    /// about which words of the dictation it replaced. An insertion or a deletion on its own is not
    /// a replacement and is ignored, as is a change of punctuation alone.
    static func substitutions(inserted: String, in field: String) -> [EditSubstitution] {
        let said = words(inserted).map(String.init)
        guard !said.isEmpty, said.count <= substitutionWordCeiling else { return [] }
        let all = words(field).map(String.init)
        guard !all.isEmpty, all.count <= alignmentWordCeiling else { return [] }

        // The dictation is somewhere inside a field that may hold a whole document. Find the
        // stretch that holds most of its words, then align only against that.
        let window = densestWindow(of: said, in: all)
        let there = Array(all[window])
        let saidCores = said.map(core)
        let thereCores = there.map(core)

        // Full LCS table over the cores, so punctuation stuck to a word does not break a match.
        let n = saidCores.count, m = thereCores.count
        var table = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                table[i][j] = saidCores[i] == thereCores[j] && !saidCores[i].isEmpty
                    ? table[i + 1][j + 1] + 1
                    : max(table[i + 1][j], table[i][j + 1])
            }
        }

        // Walk the alignment, collecting the gaps between matched words.
        var result: [EditSubstitution] = []
        var i = 0, j = 0
        var gapStart: (i: Int, j: Int)?
        var anchoredBefore = false
        func closeGap(at endI: Int, _ endJ: Int, anchoredAfter: Bool) {
            guard let start = gapStart else { return }
            let heard = saidCores[start.i..<endI].filter { !$0.isEmpty }
            let typed = thereCores[start.j..<endJ].filter { !$0.isEmpty }
            // Anchored on at least one side, and both sides non-empty and short.
            if anchoredBefore || anchoredAfter,
               (1...substitutionSpan).contains(heard.count), (1...substitutionSpan).contains(typed.count),
               heard.joined(separator: " ") != typed.joined(separator: " ") {
                result.append(EditSubstitution(
                    heard: heard.joined(separator: " "), typed: typed.joined(separator: " ")))
            }
        }
        while i < n, j < m {
            if saidCores[i] == thereCores[j], !saidCores[i].isEmpty {
                closeGap(at: i, j, anchoredAfter: true)
                gapStart = nil
                anchoredBefore = true
                i += 1; j += 1
            } else {
                if gapStart == nil { gapStart = (i, j) }
                if table[i + 1][j] >= table[i][j + 1] { i += 1 } else { j += 1 }
            }
        }
        // A gap that runs to the end of the dictation: whatever is left on both sides.
        if gapStart != nil || i < n {
            if gapStart == nil { gapStart = (i, j) }
            // Only as much of the field as the dictation has left, so the document that follows the
            // dictation is not read as its replacement.
            let leftSaid = n - (gapStart?.i ?? i)
            let endJ = min(m, (gapStart?.j ?? j) + leftSaid)
            closeGap(at: n, endJ, anchoredAfter: false)
        }
        return result
    }

    /// A word without the punctuation stuck to its edges. Case is kept: a capital fixed by hand is
    /// something the user did.
    static func core(_ word: String) -> String {
        word.trimmingCharacters(in: .punctuationCharacters.union(.symbols))
    }

    /// The stretch of `field` that holds the most of `said`'s words, half as long again as `said`.
    static func densestWindow(of said: [String], in field: [String]) -> Range<Int> {
        let length = min(field.count, said.count + said.count / 2 + 2)
        guard field.count > length else { return 0..<field.count }
        let vocabulary = Set(said.map(core))
        var count = 0
        for index in 0..<length where vocabulary.contains(core(field[index])) { count += 1 }
        var best = count, bestStart = 0
        for start in 1...(field.count - length) {
            if vocabulary.contains(core(field[start - 1])) { count -= 1 }
            if vocabulary.contains(core(field[start + length - 1])) { count += 1 }
            if count > best { best = count; bestStart = start }
        }
        return bestStart..<(bestStart + length)
    }
}

// MARK: - The suggestion

/// "You changed X to Y — make that a rule?"
///
/// ## Why only where the engine was unsure
///
/// Every app that learns from edits — FluidVoice, Willow, Typeless, Wispr, VoiceInk, Amical — has
/// the same problem: a diff cannot tell a *correction* from a *change of mind*. The user who
/// replaces "Tuesday" with "Wednesday" has not been misheard. Those apps guess, with repeat counts
/// and edit-distance thresholds.
///
/// Edict has a signal none of them has. Apple's engine reports a confidence per word, and RECON
/// measured it as strongly discriminative: a misheard word scored 0.05 where a correctly heard one
/// scored 0.998. So a replacement becomes a suggestion only when a word it replaced is one the
/// engine itself was unsure of. A confident word the user changed is a change of mind and is left
/// alone. That this cuts false suggestions is the design's claim; how sharply is unmeasured.
///
/// Held in memory until accepted or dismissed. Never persisted, never logged.
public struct RuleSuggestion: Identifiable, Hashable, Sendable {

    public enum Kind: Sendable, Hashable {
        /// A different word: "When you hear `heard`, write `typed`."
        case correction
        /// The same word with different capitals: teach the engine the term as typed.
        case term
    }

    public var id: UUID
    public var transcriptID: UUID
    public var heard: String
    public var typed: String
    public var kind: Kind

    public init(id: UUID = UUID(), transcriptID: UUID, heard: String, typed: String, kind: Kind) {
        self.id = id
        self.transcriptID = transcriptID
        self.heard = heard
        self.typed = typed
        self.kind = kind
    }

    /// The dictionary entry accepting this makes.
    public var entryKind: DictionaryEntry.Kind {
        switch kind {
        case .correction: .correction(heard: heard, write: typed)
        case .term: .term(typed)
        }
    }

    /// At most this many from one dictation. More than that and the user rewrote it.
    public static let perDictation = 3
    /// If more than this share of a dictation's words were replaced, none of it is a correction.
    public static let rewriteShare = 0.3
    /// …but never fewer than this many words, or a three-word dictation with one misheard name
    /// ("Call Contazo tomorrow") would count as rewritten.
    public static let rewriteFloor = 2

    /// Turn what the user replaced into suggestions, keeping only replacements of words the engine
    /// was unsure of.
    ///
    /// - Parameters:
    ///   - lowConfidenceWords: `Transcript.lowConfidenceWords` for the dictation.
    ///   - dictationWordCount: for the rewrite check.
    ///   - existing: the dictionary as it is, so nothing already there is offered again.
    public static func from(
        _ substitutions: [EditSubstitution],
        lowConfidenceWords: [String],
        dictationWordCount: Int,
        transcriptID: UUID,
        existing: [DictionaryEntry] = []
    ) -> [RuleSuggestion] {
        guard !substitutions.isEmpty, !lowConfidenceWords.isEmpty else { return [] }
        let replacedWords = substitutions.reduce(0) { $0 + $1.heard.split(separator: " ").count }
        if dictationWordCount > 0 {
            let allowed = max(rewriteFloor, Int((Double(dictationWordCount) * rewriteShare).rounded(.up)))
            if replacedWords > allowed { return [] }
        }

        let unsure = Set(lowConfidenceWords.map { EditCheck.core($0).lowercased() }.filter { !$0.isEmpty })
        var known: Set<String> = []
        for entry in existing {
            switch entry.kind {
            case .term(let term): known.insert("t:" + term)
            case .correction(let heard, _): known.insert("c:" + heard.lowercased())
            case .snippet: break
            }
        }

        var suggestions: [RuleSuggestion] = []
        for substitution in substitutions {
            let heardWords = substitution.heard.split(separator: " ").map { $0.lowercased() }
            guard heardWords.contains(where: unsure.contains) else { continue }
            guard substitution.typed.count >= 2, substitution.heard.count >= 2 else { continue }

            let caseOnly = substitution.heard.lowercased() == substitution.typed.lowercased()
            let kind: Kind = caseOnly ? .term : .correction
            let key = caseOnly ? "t:" + substitution.typed : "c:" + substitution.heard.lowercased()
            guard !known.contains(key) else { continue }
            known.insert(key)

            suggestions.append(RuleSuggestion(
                transcriptID: transcriptID, heard: substitution.heard, typed: substitution.typed, kind: kind))
            if suggestions.count == perDictation { break }
        }
        return suggestions
    }
}
