import Foundation
import NaturalLanguage

// MARK: - CaretFit

/// Fits a dictation to the text it is being typed into: a leading space where one is missing, and a
/// lowercase first letter when the dictation continues a sentence that is already there.
///
/// The speech engine starts every utterance with a capital and no leading space, because it hears
/// each one as a new sentence. Dictated in the middle of one — "I talked to the team" and then, a
/// breath later, "and they agreed" — that comes out as `teamAnd they agreed`. The idea is taken
/// from FluidVoice, Talon's `dictation_peek` and Hex (see `docs/COMPARISON-dictation-apps.md`);
/// the rules below are Edict's own.
///
/// ## The rule that keeps this safe
///
/// Every decision needs evidence, and no evidence means no change. `before == nil` — the field
/// could not be read, which is every terminal and a good share of Electron apps — returns the text
/// untouched. A space is added only after a character that ordinarily takes one; a capital is
/// lowered only when the word is not one this type can recognise as a name. The failure the second
/// rule cannot rule out is a name it has never seen ("Budi" mid-sentence, with no dictionary entry
/// and no tagger hit), which is why this is a switch and why the edit rate is watched per app.
///
/// Pure and `Sendable`: the Accessibility read that produces `before` lives in `TextInjector`.
public struct CaretFit: Sendable {

    /// What was read around the caret. Both are short windows, never the whole field.
    public struct Context: Sendable, Hashable {
        /// Text immediately before the caret, or `nil` when it could not be read. An empty string is
        /// a real answer: the caret is at the very start of the field.
        public var before: String?
        /// Text immediately after the caret, or `nil` when it could not be read.
        public var after: String?

        public init(before: String?, after: String? = nil) {
            self.before = before
            self.after = after
        }

        public static let unknown = Context(before: nil, after: nil)
    }

    /// What `fit` did, for the log and for tests. Counts and flags only — never the text.
    public struct Change: Sendable, Hashable {
        public var addedLeadingSpace = false
        public var loweredFirstLetter = false
        public var addedTrailingSpace = false

        public init() {}

        public var isEmpty: Bool { !addedLeadingSpace && !loweredFirstLetter && !addedTrailingSpace }
    }

    /// How many characters before the caret are worth reading. A sentence boundary is decided by
    /// the last non-space character, and the quote-parity rule needs the current line at most.
    public static let windowUTF16 = 200

    /// First words that keep their capital mid-sentence, compared exactly. The dictionary's terms
    /// and the write side of its corrections, so "Vercel" stays "Vercel".
    private let protectedWords: Set<String>
    private let localeIdentifier: String
    private let isName: @Sendable (_ word: String, _ sentence: String, _ localeIdentifier: String) -> Bool

    /// - Parameters:
    ///   - protectedWords: words that must keep their capital. Matched on the dictation's first word.
    ///   - isName: asked whether the first word is a proper noun. Defaults to Apple's on-device
    ///     tagger; injected so tests are not pinned to whatever model the OS ships this year.
    public init(
        protectedWords: Set<String> = [],
        localeIdentifier: String = "en-US",
        isName: @escaping @Sendable (String, String, String) -> Bool = CaretFit.taggerSaysName
    ) {
        self.protectedWords = protectedWords
        self.localeIdentifier = localeIdentifier
        self.isName = isName
    }

    // MARK: Fit

    public func fit(_ text: String, to context: Context) -> (text: String, change: Change) {
        var change = Change()
        guard !text.isEmpty, let before = context.before else { return (text, change) }

        var result = text

        // Capital first, on the text as dictated, so a leading space added below cannot hide the
        // first letter from it.
        if Self.continuesSentence(before), shouldLower(text) {
            result = Self.loweringFirstLetter(result)
            change.loweredFirstLetter = result != text
        }

        if Self.needsLeadingSpace(before: before, text: result) {
            result = " " + result
            change.addedLeadingSpace = true
        }

        if let after = context.after, Self.needsTrailingSpace(text: result, after: after) {
            result += " "
            change.addedTrailingSpace = true
        }

        return (result, change)
    }

    /// Make the same changes to different text.
    ///
    /// For a dictation re-read in the other language: the new words go into the same place as the
    /// old ones, so whatever that place needed — a leading space, a lowercase first letter — it
    /// still needs, and the field must not be read a second time to find out, because by then it
    /// holds the first reading.
    public static func reapply(_ change: Change, to text: String) -> String {
        var result = text
        if change.loweredFirstLetter { result = loweringFirstLetter(result) }
        if change.addedLeadingSpace, result.first.map({ !$0.isWhitespace }) ?? false { result = " " + result }
        if change.addedTrailingSpace, result.last.map({ !$0.isWhitespace }) ?? false { result += " " }
        return result
    }

    // MARK: Spacing

    /// Characters after which a following word ordinarily takes a space.
    private static let closers: Set<Character> = [
        ".", ",", ";", ":", "!", "?", ")", "]", "}", "\u{201D}", "\u{2019}", "\u{00BB}", "%", "\u{2026}",
    ]

    /// Characters a dictation can start with that sit tight against what came before.
    private static let huggers: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "}", "\u{201D}", "\u{2019}", "%"]

    static func needsLeadingSpace(before: String, text: String) -> Bool {
        guard let last = before.last, let first = text.first else { return false }
        if last.isWhitespace || last.isNewline { return false }
        if first.isWhitespace || first.isNewline { return false }
        if huggers.contains(first) { return false }

        if last.isLetter || last.isNumber { return true }
        if closers.contains(last) { return true }
        if last == "\"" {
            // A straight quote is a closer only when it closes something. Counted on the current
            // line, because an unbalanced quote three paragraphs up says nothing about this one.
            let line = before.split(whereSeparator: \.isNewline).last.map(String.init) ?? before
            return line.filter { $0 == "\"" }.count.isMultiple(of: 2)
        }
        // Anything else — an opening bracket, a slash, an at-sign, a hyphen — binds to what
        // follows often enough that adding a space would be a guess.
        return false
    }

    static func needsTrailingSpace(text: String, after: String) -> Bool {
        guard let next = after.first, let last = text.last else { return false }
        if last.isWhitespace || last.isNewline { return false }
        return next.isLetter || next.isNumber
    }

    // MARK: Capitals

    /// True when the caret sits inside a sentence that has already begun.
    ///
    /// The start of the field, the start of a line and the space after a full stop are all the
    /// beginning of a sentence, and there the engine's capital is right. Everything else — a word, a
    /// comma, a closing bracket — is the middle of one.
    static func continuesSentence(_ before: String) -> Bool {
        // A line break anywhere in the trailing whitespace is a fresh line.
        var index = before.endIndex
        while index > before.startIndex {
            let previous = before.index(before: index)
            let character = before[previous]
            if character.isNewline { return false }
            if !character.isWhitespace { break }
            index = previous
        }
        guard index > before.startIndex else { return false }   // nothing but whitespace: field start
        let last = before[before.index(before: index)]

        if last.isLetter || last.isNumber { return true }
        switch last {
        case ",", ";", ":", ")", "]", "}", "\u{2014}", "\u{2013}", "-":
            return true
        default:
            // A terminator, an opening quote or bracket, or a symbol: the capital stays. For a
            // symbol that is the cautious answer rather than the certain one.
            return false
        }
    }

    private static let englishKeptCapitals: Set<String> = [
        "I", "I'm", "I\u{2019}m", "I'll", "I\u{2019}ll", "I've", "I\u{2019}ve", "I'd", "I\u{2019}d",
        "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday",
        "January", "February", "March", "April", "May", "June", "July", "August", "September",
        "October", "November", "December",
    ]

    private static let indonesianKeptCapitals: Set<String> = [
        "Senin", "Selasa", "Rabu", "Kamis", "Jumat", "Sabtu", "Minggu",
        "Januari", "Februari", "Maret", "April", "Mei", "Juni", "Juli", "Agustus", "September",
        "Oktober", "November", "Desember",
        // Titles, which this user's dictations lead with constantly ("Pak Budi sudah…").
        "Pak", "Bu", "Bapak", "Ibu", "Mas", "Mbak", "Kak",
    ]

    /// Whether the dictation's first letter may be lowered.
    func shouldLower(_ text: String) -> Bool {
        guard let firstWord = Self.firstWord(of: text), let first = firstWord.first else { return false }
        guard first.isUppercase else { return false }

        // An acronym or an inner capital: API, iPhone has none first, GitHub, McKinsey.
        if firstWord.dropFirst().contains(where: \.isUppercase) { return false }
        // A single capital letter followed by nothing: "A" as an article is the one that should
        // lower, and it is also a grade, an option and an initial. Left alone.
        if firstWord.count == 1, firstWord != "A" { return false }

        if protectedWords.contains(firstWord) { return false }
        if Self.languageCode(localeIdentifier) == "id" {
            if Self.indonesianKeptCapitals.contains(firstWord) { return false }
        } else if Self.englishKeptCapitals.contains(firstWord) {
            return false
        }
        if isName(firstWord, text, localeIdentifier) { return false }
        return true
    }

    /// `id-ID`, `id_ID` and `ID` all to `id`. Its own two lines rather than `Settings.localeKey`,
    /// which is main-actor-isolated and this type runs on the injector's queue.
    static func languageCode(_ localeIdentifier: String) -> String {
        let head = localeIdentifier.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? ""
        return head.lowercased()
    }

    static func firstWord(of text: String) -> String? {
        let trimmed = text.drop(while: { $0.isWhitespace || $0.isNewline })
        let word = trimmed.prefix(while: { $0.isLetter || $0.isNumber || $0 == "'" || $0 == "\u{2019}" || $0 == "-" })
        return word.isEmpty ? nil : String(word)
    }

    static func loweringFirstLetter(_ text: String) -> String {
        guard let index = text.firstIndex(where: { !$0.isWhitespace && !$0.isNewline }) else { return text }
        var result = text
        result.replaceSubrange(index...index, with: String(text[index]).lowercased())
        return result
    }

    // MARK: Names

    /// Apple's on-device tagger, asked whether the first word of `sentence` is a person, a place or
    /// an organisation. On-device and offline; it returns `false` for a language it has no model
    /// for, which is the cautious direction only when paired with the other checks above.
    public static let taggerSaysName: @Sendable (String, String, String) -> Bool = { word, sentence, localeIdentifier in
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = sentence
        let language = NLLanguage(rawValue: CaretFit.languageCode(localeIdentifier))
        tagger.setLanguage(language, range: sentence.startIndex..<sentence.endIndex)
        guard let start = sentence.firstIndex(where: { !$0.isWhitespace && !$0.isNewline }) else { return false }
        let (tag, _) = tagger.tag(at: start, unit: .word, scheme: .nameType)
        switch tag {
        case .personalName?, .placeName?, .organizationName?: return true
        default: return false
        }
    }
}
