import Foundation
import NaturalLanguage

// MARK: - The deterministic checks

/// What the notes must not do, checked in code after the model has answered. The instructions ask
/// for all of it; this is the part that cannot be talked out of it.
///
/// Pure functions over strings, so every rule is a unit test without the model.
public enum MeetingNotesCheck {

    public enum Firing: String, Sendable, Hashable, CaseIterable, Codable {
        /// An item held a figure that appears nowhere in the stretch.
        case unsupportedNumber
        /// An item repeated one already on the board, or another on the same card.
        case duplicate
        /// An item was empty, or a placeholder such as "None" or "Tidak ada".
        case placeholder
        /// An action's owner was removed because that name was never said.
        case ownerDropped
        /// The answer came back in another language.
        case languageDrift
        /// The summary held a figure that is in neither the previous summary nor the card.
        case summaryNumber
        /// The summary ran past its word limit: asked again shorter, or, on the second attempt, cut at
        /// sentence boundaries.
        case summaryTrimmed
        /// The model judged the stretch to be only small talk, so the card was left empty.
        case smallTalk
    }

    // MARK: Card

    struct VettedCard: Sendable, Hashable {
        var points: [String]
        var decisions: [String]
        var actions: [MeetingAction]
        var firings: [Firing: Int]
    }

    /// Drop what the stretch does not support. Decisions and actions are vetted before points, so a
    /// point that only restates a decision on the same card is the one that goes.
    static func vet(
        points: [String],
        decisions: [String],
        actions: [MeetingAction],
        source: String,
        earlier: [String]
    ) -> VettedCard {
        var firings: [Firing: Int] = [:]
        let supported = supportedNumbers(in: source)
        var seen = earlier

        func keep(_ raw: String) -> String? {
            let item = tidyItem(raw)
            if isPlaceholder(item) { firings[.placeholder, default: 0] += 1; return nil }
            // Repeats before figures: measured, the model re-emits "already noted" items, whose
            // figures are naturally absent from the new stretch, and they should count as repeats.
            if isDuplicate(item, of: seen) { firings[.duplicate, default: 0] += 1; return nil }
            if unsupportedNumber(in: item, supported: supported) != nil { firings[.unsupportedNumber, default: 0] += 1; return nil }
            seen.append(item)
            return item
        }

        let keptDecisions = decisions.compactMap(keep).prefix(3)
        var keptActions: [MeetingAction] = []
        for action in actions {
            guard let text = keep(action.text) else { continue }
            let owner = verifiedOwner(action.owner, in: source)
            if action.owner.map({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }) == true, owner == nil {
                firings[.ownerDropped, default: 0] += 1
            }
            keptActions.append(MeetingAction(text: text, owner: owner))
        }
        let keptPoints = points.compactMap(keep).prefix(3)
        return VettedCard(points: Array(keptPoints), decisions: Array(keptDecisions), actions: Array(keptActions.prefix(4)), firings: firings)
    }

    /// Every item on a card as text, in board order.
    static func items(of card: MeetingCard) -> [String] {
        card.points + card.decisions + card.actions.map(\.text)
    }

    /// Trimmed, with a leading bullet or numeral removed.
    static func tidyItem(_ raw: String) -> String {
        var item = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = item.first, "-•*–—".contains(first) {
            item = String(item.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        if let match = item.firstMatch(of: /^\d{1,2}[.)]\s+/) {
            item = String(item[match.range.upperBound...])
        }
        return TextRefiner.stripLeadingEnumerator(item)
    }

    static func isPlaceholder(_ item: String) -> Bool {
        let n = normalized(item)
        if n.isEmpty { return true }
        let exact: Set<String> = ["none", "nothing", "n a", "na", "nil", "null", "tidak ada", "belum ada", "nihil", "kosong"]
        if exact.contains(n) { return true }
        let words = n.split(separator: " ")
        // "No decisions were made", "Tidak ada keputusan": short sentences that say a list is empty.
        if words.count <= 5, n.hasPrefix("no ") || n.hasPrefix("tidak ada ") || n.hasPrefix("belum ada ") {
            return true
        }
        return false
    }

    /// Lowercased, diacritics folded, everything but letters and digits turned into single spaces.
    static func normalized(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en"))
        let mapped = folded.map { $0.isLetter || $0.isNumber ? $0 : " " }
        return String(mapped).split(separator: " ").joined(separator: " ")
    }

    /// Equal after normalising, or sharing at least 80% of their words when both have three or
    /// more — "Budget is Rp 15 juta" and "The budget is Rp 15 juta." are the same pointer.
    static func isDuplicate(_ item: String, of seen: [String]) -> Bool {
        let n = normalized(item)
        let tokens = Set(n.split(separator: " "))
        for other in seen {
            let m = normalized(other)
            if m == n { return true }
            let otherTokens = Set(m.split(separator: " "))
            guard tokens.count >= 3, otherTokens.count >= 3 else { continue }
            let shared = Double(tokens.intersection(otherTokens).count)
            let union = Double(tokens.union(otherTokens).count)
            if shared / union >= 0.8 { return true }
        }
        return false
    }

    // MARK: Numbers

    /// The first figure in `item` that `supported` does not hold, or `nil`.
    ///
    /// Digits are checked, and so are spelled-out figures ("twelve", "dua puluh"), except a lone
    /// "one" or "satu", which is a word far more often than a figure ("salah satu", "no one").
    static func unsupportedNumber(in item: String, supported: Set<String>) -> String? {
        for token in CleanUpCheck.numbers(in: item) where canonicalForms(of: token).isDisjoint(with: supported) {
            return token
        }
        for run in spokenNumberRuns(in: item) where !(run.words == 1 && run.value == 1) {
            if !supported.contains(String(run.value)) { return String(run.value) }
        }
        return nil
    }

    /// Every figure `source` supports, in canonical form: the digits as written, the digits with
    /// thousands separators removed, a digit scaled by a following "juta", "million", "ribu" and so
    /// on, and spelled-out figures with and without their scale — "lima belas juta" supports both
    /// "15" (for "15 juta") and "15000000" (for "Rp 15.000.000").
    static func supportedNumbers(in source: String) -> Set<String> {
        var supported: Set<String> = []
        for token in CleanUpCheck.numbers(in: source) { supported.formUnion(canonicalForms(of: token)) }

        // "15 juta", "Rp15jt", "2.5 million": a digit run followed by a scale word.
        let words = scaleTokens(source)
        for (index, word) in words.enumerated() where index + 1 < words.count {
            guard let scale = scales[words[index + 1]], let value = Double(word.replacingOccurrences(of: ",", with: ".")) else { continue }
            let scaled = value * Double(scale)
            if scaled == scaled.rounded(), scaled < 1e15 { supported.insert(String(Int(scaled))) }
        }
        for run in spokenNumberRuns(in: source) {
            supported.insert(String(run.value))
            for part in run.parts { supported.insert(String(part)) }
        }
        return supported
    }

    /// The forms one written figure can take: as written, without leading zeros, and — when it is
    /// grouped in threes by "." — as a plain integer ("15.000.000" → "15000000").
    static func canonicalForms(of token: String) -> Set<String> {
        var forms: Set<String> = [token]
        if token.wholeMatch(of: /\d{1,3}(\.\d{3})+/) != nil {
            forms.insert(token.replacingOccurrences(of: ".", with: ""))
        }
        for form in forms where form.allSatisfy(\.isNumber) {
            let stripped = form.drop { $0 == "0" }
            forms.insert(stripped.isEmpty ? "0" : String(stripped))
        }
        return forms
    }

    private static let scales: [String: Int] = [
        "ribu": 1_000, "rb": 1_000, "thousand": 1_000, "k": 1_000,
        "juta": 1_000_000, "jt": 1_000_000, "million": 1_000_000, "m": 1_000_000, "mn": 1_000_000,
        "miliar": 1_000_000_000, "milyar": 1_000_000_000, "billion": 1_000_000_000, "bn": 1_000_000_000,
    ]

    /// Lowercased tokens with digit runs split from letters, so "Rp15jt" reads as "rp 15 jt".
    private static func scaleTokens(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var currentIsDigit = false
        for character in text.lowercased() {
            let isDigit = character.isASCII && (character.isNumber || ((character == "." || character == ",") && currentIsDigit))
            let isLetter = character.isLetter
            if !(isDigit || isLetter) {
                if !current.isEmpty { tokens.append(current); current = "" }
                continue
            }
            if !current.isEmpty, isDigit != currentIsDigit {
                tokens.append(current)
                current = ""
            }
            current.append(character)
            currentIsDigit = isDigit
        }
        if !current.isEmpty { tokens.append(current) }
        // Thousands separators inside a digit run: "15.000" → "15000" only when grouped in threes.
        return tokens.map { token in
            guard let first = token.first, first.isNumber else { return token }
            let trimmed = token.trimmingCharacters(in: CharacterSet(charactersIn: ".,"))
            if trimmed.wholeMatch(of: /\d{1,3}([.,]\d{3})+/) != nil {
                return trimmed.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: "")
            }
            return trimmed
        }
    }

    struct SpokenRun: Hashable {
        var value: Int
        /// The value before each scale word: "lima belas juta" has the part 15.
        var parts: [Int]
        var words: Int
    }

    private static let units: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
        "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
        "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20, "thirty": 30,
        "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
        "nol": 0, "satu": 1, "dua": 2, "tiga": 3, "empat": 4, "lima": 5, "enam": 6, "tujuh": 7,
        "delapan": 8, "sembilan": 9, "sepuluh": 10, "sebelas": 11, "seratus": 100,
    ]
    private static let wordScales: [String: Int] = [
        "thousand": 1_000, "ribu": 1_000, "million": 1_000_000, "juta": 1_000_000,
        "billion": 1_000_000_000, "miliar": 1_000_000_000, "milyar": 1_000_000_000,
    ]

    /// Runs of spelled-out figures in English or Indonesian, with their values.
    ///
    /// Deliberately small: units, teens ("fifteen", "lima belas"), tens ("twenty", "dua puluh"),
    /// hundreds and the scale words. It exists to *allow* a figure the speaker said in words and the
    /// model wrote in digits, so a run it cannot read only makes the check stricter, never looser.
    static func spokenNumberRuns(in text: String) -> [SpokenRun] {
        // A comma or full stop ends a figure: "lima belas juta, tiga tahun" is fifteen million, then
        // three — not 15,000,003. `normalized` would erase the comma, so the clause
        // boundaries are marked first.
        let clauses = text.split(whereSeparator: { ",.;:!?()\n".contains($0) })
        let tokens = clauses.flatMap { normalized(String($0)).split(separator: " ").map(String.init) + [""] }
        var runs: [SpokenRun] = []
        var total = 0
        var small = 0
        var lastUnit = 0
        var lastWasScale = false
        var parts: [Int] = []
        var words = 0

        func flush() {
            // The figure after the last scale is a part too: speech without punctuation runs
            // "lima belas juta tiga tahun" together, and "3 tahun" must still be supported.
            if total > 0, small > 0 { parts.append(small) }
            if words > 0 { runs.append(SpokenRun(value: total + small, parts: parts, words: words)) }
            total = 0; small = 0; lastUnit = 0; lastWasScale = false; parts = []; words = 0
        }

        for token in tokens {
            var isScale = false
            if let unit = units[token] {
                small += unit
                lastUnit = unit
            } else if words > 0, token == "belas", lastUnit < 10 {
                // "lima belas": the unit just said, plus ten.
                small += 10
                lastUnit = 0
            } else if words > 0, token == "puluh", lastUnit < 10 {
                // "dua puluh": the unit just said, times ten — not the whole run, so "seratus lima
                // puluh" is 150 and not 1050.
                small += lastUnit * 9 + (lastUnit == 0 ? 10 : 0)
                lastUnit = 0
            } else if words > 0, token == "ratus" || token == "hundred" {
                small = (small == 0 ? 1 : small) * 100
                lastUnit = 0
                isScale = true
            } else if token == "seribu" || token == "sejuta" {
                let scale = token == "seribu" ? 1_000 : 1_000_000
                parts.append(1)
                total += scale
                lastUnit = 0
                isScale = true
            } else if let scale = wordScales[token], words > 0 {
                let part = small == 0 ? 1 : small
                parts.append(part)
                total += part * scale
                small = 0
                lastUnit = 0
                isScale = true
            } else if token == "and", lastWasScale {
                // "one hundred and five" is one figure; "two and three" is two.
                continue
            } else {
                flush()
                continue
            }
            lastWasScale = isScale
            words += 1
        }
        flush()
        return runs
    }

    // MARK: Owners

    /// Words that are never a person's name, whatever the model puts in the owner field.
    private static let notNames: Set<String> = [
        "you", "them", "i", "me", "we", "us", "they", "he", "she", "someone", "everyone", "team", "all",
        "unknown", "none", "nil", "null", "n a", "tbd", "saya", "aku", "kami", "kita", "mereka", "dia",
        "anda", "kamu", "semua", "tim", "seseorang", "tidak ada", "speaker", "pembicara",
    ]

    /// The owner, only if that name was said in `source`, and said as a name. A full name that was
    /// not said falls back to its first word when that was ("Budi Santoso" → "Budi" when only "Budi"
    /// was said). Never guessed: a name that is not in the transcript is removed, not corrected.
    static func verifiedOwner(_ owner: String?, in source: String) -> String? {
        guard let owner = owner?.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)),
              !owner.isEmpty, !notNames.contains(normalized(owner))
        else { return nil }
        if saidAsName(owner, in: source) { return owner }
        let first = owner.split(separator: " ").first.map(String.init) ?? owner
        if first.count >= 3, first != owner, !notNames.contains(normalized(first)), saidAsName(first, in: source) {
            return first
        }
        return nil
    }

    /// `name` occurs in `source` as a whole word and reads as a name there: capitalised somewhere
    /// other than the start of a sentence, or tagged a personal name by `NLTagger`.
    ///
    /// Present-in-the-source alone was not enough. Measured 2026-11-30 on the small-talk fixture, the
    /// model gave "grab a coffee" the owner "Sure" — from "Sure, I'll grab a coffee" — which is in the
    /// source, and capitalised, but only because it opens the sentence. The tagger is the second
    /// route because a name that only ever opens a sentence ("Budi offered to run…") is still a
    /// name; it tags English sentences well and missed "Budi" in "Budi akan cek jadwal", so an
    /// Indonesian owner who is only ever sentence-initial loses the name. That is the safe side.
    static func saidAsName(_ name: String, in source: String) -> Bool {
        let needle = normalized(name)
        guard !needle.isEmpty, CleanUpCheck.containsWholePhrase(normalized(source), needle) else { return false }
        var searchStart = source.startIndex
        while let range = source.range(of: name, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart..<source.endIndex) {
            let beforeOK = range.lowerBound == source.startIndex
                || !isWordCharacter(source[source.index(before: range.lowerBound)])
            let afterOK = range.upperBound == source.endIndex || !isWordCharacter(source[range.upperBound])
            if beforeOK, afterOK, source[range.lowerBound].isUppercase, !opensSentence(source, at: range.lowerBound) {
                return true
            }
            searchStart = source.index(after: range.lowerBound)
        }
        return personalNames(in: source).contains { tagged in
            CleanUpCheck.containsWholePhrase(normalized(tagged), needle)
        }
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    /// Nothing but spaces between `index` and the start of the text, a line break, or the end of a
    /// sentence or a label ("You: …").
    private static func opensSentence(_ text: String, at index: String.Index) -> Bool {
        var cursor = index
        while cursor > text.startIndex {
            cursor = text.index(before: cursor)
            let character = text[cursor]
            if character == " " || character == "\t" { continue }
            return character.isNewline || ".!?:;\"\u{201C}(".contains(character)
        }
        return true
    }

    private static func personalNames(in text: String) -> [String] {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var names: [String] = []
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
            options: [.omitWhitespace, .omitPunctuation, .joinNames]
        ) { tag, range in
            if tag == .personalName { names.append(String(text[range])) }
            return true
        }
        return names
    }

    // MARK: Summary

    struct SummaryVerdict {
        var result: Result<String, MeetingNotesFailure>
        var firings: [Firing: Int]
    }

    /// Clean the model's recap, then hold it to the previous recap plus the card (`basis`): no
    /// figure that is not in them, the same language, and at most `wordLimit` words. Over the limit,
    /// a first attempt fails so the caller can ask for a shorter one; the final attempt is cut.
    static func vetSummary(_ raw: String, basis: String, wordLimit: Int, finalAttempt: Bool = true) -> SummaryVerdict {
        var firings: [Firing: Int] = [:]
        let summary = tidySummary(raw)
        guard !summary.isEmpty else {
            return SummaryVerdict(result: .failure(.failed("The recap came back empty. The previous recap was kept.")), firings: firings)
        }
        if TextRefiner.languageDrifted(from: basis, to: summary) {
            firings[.languageDrift] = 1
            return SummaryVerdict(result: .failure(.languageDrifted), firings: firings)
        }
        if unsupportedNumber(in: summary, supported: supportedNumbers(in: basis)) != nil {
            firings[.summaryNumber] = 1
            return SummaryVerdict(result: .failure(.inventedNumber), firings: firings)
        }
        guard CleanUpCheck.words(in: summary).count > wordLimit else {
            return SummaryVerdict(result: .success(summary), firings: firings)
        }
        firings[.summaryTrimmed] = 1
        if !finalAttempt {
            return SummaryVerdict(result: .failure(.failed("The recap ran too long. The previous recap was kept.")), firings: firings)
        }
        return SummaryVerdict(result: .success(trimmed(summary, toWords: wordLimit)), firings: firings)
    }

    /// One paragraph of prose: a leading "Here is the recap:" line, markdown bullets and emphasis,
    /// and wrapping quotes removed.
    static func tidySummary(_ raw: String) -> String {
        var lines = raw.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if lines.count > 1, let first = lines.first, first.hasSuffix(":") { lines.removeFirst() }
        var text = lines
            .map { line in
                var line = line
                while let first = line.first, "-•*#".contains(first) {
                    line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
                }
                return line
            }
            .joined(separator: " ")
            .replacingOccurrences(of: "**", with: "")
        let quotes = CharacterSet(charactersIn: "\"“”'")
        text = text.trimmingCharacters(in: quotes.union(.whitespaces))
        return text
    }

    /// Whole sentences within `limit` words: the first, then the newest that fit, in their order.
    ///
    /// Not simply the first sentences. The model appends the new card's sentences at the end of the
    /// recap, so cutting the end would freeze the recap at whatever the first half hour said and
    /// drop exactly the part the room has not heard yet. The opening sentence stays because it is
    /// usually the one that says what the meeting is about; the oldest middle goes first. A first
    /// sentence that alone runs past the limit is cut at the limit and marked with an ellipsis.
    static func trimmed(_ text: String, toWords limit: Int) -> String {
        guard CleanUpCheck.words(in: text).count > limit else { return text }
        let all = sentences(in: text)
        func count(_ sentence: String) -> Int { sentence.split(whereSeparator: \.isWhitespace).count }
        guard let opening = all.first, count(opening) <= limit else {
            return text.split(whereSeparator: \.isWhitespace).prefix(limit).joined(separator: " ") + "\u{2026}"
        }
        var budget = limit - count(opening)
        var newest: [String] = []
        for sentence in all.dropFirst().reversed() {
            let words = count(sentence)
            if words > budget { break }
            newest.insert(sentence, at: 0)
            budget -= words
        }
        return ([opening] + newest).joined(separator: " ")
    }

    /// Sentences by their closing ".", "!" or "?" followed by a space. A decimal point ("2.5") is not
    /// followed by a space, so it does not split.
    static func sentences(in text: String) -> [String] {
        var result: [String] = []
        var current = ""
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            current.append(character)
            let atEnd = index + 1 == characters.count
            if ".!?".contains(character), atEnd || characters[index + 1].isWhitespace {
                let sentence = current.trimmingCharacters(in: .whitespaces)
                if !sentence.isEmpty { result.append(sentence) }
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { result.append(rest) }
        return result
    }
}
