import Foundation

/// Names worth telling the speech engine about, picked out of text that is on screen.
///
/// Aqua Voice takes a screenshot and has a model pull out the words likely to be misheard;
/// FluidVoice sends the window's text to a language model. Edict needs neither: its engine accepts
/// contextual strings at the acoustic level (RECON §1 — "Visa and soup base" became "Vercel and
/// Supabase"), so the job is only to find the handful of names in front of the user, and that is a
/// question of capital letters, not of intelligence.
///
/// What counts as a name here:
///
/// - a capitalised word in the *middle* of a sentence, and a run of up to three of them as one
///   phrase ("Budi Santoso", "Contoso Cloud") — a capital at the start of a sentence proves nothing;
/// - a word with a capital inside it ("GitHub", "iPhone", "DictationController");
/// - a short all-capitals word, on a line that also has ordinary words in it, so a toolbar reading
///   SEND CANCEL HELP contributes nothing.
///
/// RECON §5 measured that a long biasing list makes recognition *worse*, so the answer is capped
/// small and ranked by how often each name appears. Pure and `Sendable`; reading the screen is
/// `ScreenReader`'s job, and nothing here is stored or logged.
public enum ScreenTerms {

    /// How many names one utterance may borrow from the screen.
    public static let limit = 8

    /// Capitalised words that are not names however they are placed.
    private static let stoplist: Set<String> = [
        "I", "The", "A", "An", "And", "But", "Or", "If", "So", "To", "Of", "In", "On", "At", "For",
        "Is", "It", "This", "That", "We", "You", "He", "She", "They", "Yes", "No", "Ok", "OK",
        "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday",
        "January", "February", "March", "April", "May", "June", "July", "August", "September",
        "October", "November", "December",
        "Senin", "Selasa", "Rabu", "Kamis", "Jumat", "Sabtu", "Minggu",
        "Dan", "Yang", "Di", "Ke", "Dari", "Ini", "Itu", "Saya", "Kami", "Kita",
        "AM", "PM",
    ]

    /// - Parameters:
    ///   - text: whatever was read from the focused window, one element per line.
    ///   - excluding: terms the engine is already being given — the user's own dictionary. Compared
    ///     without regard to case.
    public static func extract(from text: String, excluding: [String] = [], limit: Int = ScreenTerms.limit) -> [String] {
        guard limit > 0 else { return [] }
        let known = Set(excluding.map { $0.lowercased() })
        var counts: [String: Int] = [:]
        var order: [String] = []

        func note(_ term: String) {
            guard term.count >= 2, !known.contains(term.lowercased()) else { return }
            if counts[term] == nil { order.append(term) }
            counts[term, default: 0] += 1
        }

        for line in text.split(whereSeparator: \.isNewline) {
            let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
            // A line with no ordinary lowercase word is a label, a heading or a toolbar.
            let hasProse = tokens.contains { token in
                let word = strip(token)
                return word.count >= 2 && word.allSatisfy { $0.isLowercase || !$0.isLetter } && word.contains(where: \.isLetter)
            }

            var run: [String] = []
            func flush() {
                if !run.isEmpty { note(run.prefix(3).joined(separator: " ")) }
                run = []
            }
            var sentenceStart = true
            for token in tokens {
                let word = strip(token)
                defer { sentenceStart = token.last.map { ".!?:".contains($0) } ?? false }
                guard let first = word.first, word.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "'" || $0 == "-" }) else {
                    flush()
                    continue
                }
                let capitals = word.filter(\.isUppercase).count
                let isAllCaps = word.count >= 2 && word.allSatisfy { $0.isUppercase || $0.isNumber }

                if isAllCaps {
                    flush()
                    if hasProse, (2...5).contains(word.count), !stoplist.contains(word) { note(word) }
                } else if capitals >= 2 || (capitals >= 1 && !first.isUppercase) {
                    // An inner capital: a product or a type name, wherever it stands.
                    flush()
                    note(word)
                } else if first.isUppercase, word.count >= 3, !stoplist.contains(word) {
                    if sentenceStart, run.isEmpty {
                        // Might be a name, might be the first word of a sentence. It joins a run only
                        // if the next word is capitalised too; alone, it is dropped.
                        run = [word]
                        continue
                    }
                    run.append(word)
                } else {
                    // An ordinary word ends a run. A run of one that began a sentence was never a name.
                    if run.count == 1, sentenceStartedRun(run, in: tokens) { run = [] }
                    flush()
                }
                if token.last.map({ ",;.!?:".contains($0) }) ?? false {
                    if run.count == 1, sentenceStartedRun(run, in: tokens) { run = [] }
                    flush()
                }
            }
            if run.count == 1, sentenceStartedRun(run, in: tokens) { run = [] }
            flush()
        }

        // Most frequent first; first seen breaks ties, so the answer is deterministic.
        let ranked = order.enumerated().sorted { a, b in
            let ca = counts[a.element] ?? 0, cb = counts[b.element] ?? 0
            return ca != cb ? ca > cb : a.offset < b.offset
        }
        return ranked.prefix(limit).map(\.element)
    }

    /// True when a one-word run is nothing more than the capital a sentence starts with.
    private static func sentenceStartedRun(_ run: [String], in tokens: [String]) -> Bool {
        guard let word = run.first else { return false }
        var sentenceStart = true
        for token in tokens {
            if strip(token) == word { return sentenceStart }
            sentenceStart = token.last.map { ".!?:".contains($0) } ?? false
        }
        return false
    }

    private static func strip(_ token: String) -> String {
        token.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?()[]{}\"\u{201C}\u{201D}\u{2018}\u{2019}<>/\\|*#@`~"))
    }

    /// Fold the borrowed names into the biasing list without making it longer than `limit`.
    ///
    /// The user's own terms come first and keep their order; the screen's names displace only the
    /// tail of that list, and only as many places as there are names to add.
    public static func merge(own: [String], screen: [String], limit: Int) -> [String] {
        guard limit > 0, !screen.isEmpty else { return Array(own.prefix(max(0, limit))) }
        let borrowed = Array(screen.prefix(min(ScreenTerms.limit, limit)))
        let kept = own.prefix(max(0, limit - borrowed.count))
        return Array(kept) + borrowed
    }
}
