import Foundation
import Testing
@testable import EdictKit

/// `CaretFit` — a dictation joined to the sentence it lands in.
///
/// The tagger is replaced with a closure throughout, so these pin Edict's own rules and not
/// whichever name model the OS ships. One test at the end asks the real tagger a question, and
/// asserts only that asking is safe.
@Suite("Caret fit")
struct CaretFitTests {

    private static let noNames: @Sendable (String, String, String) -> Bool = { _, _, _ in false }

    private func fit(
        _ text: String,
        before: String?,
        after: String? = nil,
        protected: Set<String> = [],
        locale: String = "en-US",
        isName: @escaping @Sendable (String, String, String) -> Bool = CaretFitTests.noNames
    ) -> (text: String, change: CaretFit.Change) {
        CaretFit(protectedWords: protected, localeIdentifier: locale, isName: isName)
            .fit(text, to: .init(before: before, after: after))
    }

    // MARK: No evidence, no change

    @Test("A field that cannot be read leaves the text exactly as dictated")
    func unreadableChangesNothing() {
        let result = fit("And they agreed.", before: nil)
        #expect(result.text == "And they agreed.")
        #expect(result.change.isEmpty)
    }

    @Test("The start of a field keeps the capital and adds no space")
    func fieldStart() {
        let result = fit("Hello there.", before: "")
        #expect(result.text == "Hello there.")
        #expect(result.change.isEmpty)
    }

    @Test("An empty dictation is left alone")
    func empty() {
        #expect(fit("", before: "word").text == "")
    }

    // MARK: Continuing a sentence

    @Test("Mid-sentence, straight after a word: a space and a lowercase letter")
    func continuesAfterWord() {
        let result = fit("And they agreed.", before: "I talked to the team")
        #expect(result.text == " and they agreed.")
        #expect(result.change.addedLeadingSpace)
        #expect(result.change.loweredFirstLetter)
    }

    @Test("Mid-sentence with the space already typed: lowercase only")
    func continuesAfterSpace() {
        let result = fit("And they agreed.", before: "I talked to the team ")
        #expect(result.text == "and they agreed.")
        #expect(!result.change.addedLeadingSpace)
        #expect(result.change.loweredFirstLetter)
    }

    @Test("After a comma the sentence is still going")
    func afterComma() {
        #expect(fit("But not today.", before: "Yes,").text == " but not today.")
    }

    // MARK: Starting a sentence

    @Test("After a full stop: a space, and the capital stays", arguments: [".", "!", "?", "\u{2026}"])
    func afterTerminator(terminator: String) {
        let result = fit("The next thing.", before: "Done\(terminator)")
        #expect(result.text == " The next thing.")
        #expect(!result.change.loweredFirstLetter)
    }

    @Test("At the start of a new line the capital stays and no space is added")
    func newLine() {
        let result = fit("Second point.", before: "First point,\n")
        #expect(result.text == "Second point.")
        #expect(result.change.isEmpty)
    }

    @Test("A new line followed by indentation is still a new line")
    func indentedLine() {
        #expect(fit("Second point.", before: "first,\n    ").text == "Second point.")
    }

    // MARK: Words that keep their capital

    @Test("\"I\" and its contractions are never lowered", arguments: ["I", "I'm", "I\u{2019}ll", "I've"])
    func pronoun(word: String) {
        let result = fit("\(word) think so.", before: "and")
        #expect(result.text == " \(word) think so.")
        #expect(!result.change.loweredFirstLetter)
    }

    @Test("A dictionary term keeps its capital mid-sentence")
    func dictionaryTerm() {
        let result = fit("Vercel is down.", before: "they said", protected: ["Vercel"])
        #expect(result.text == " Vercel is down.")
    }

    @Test("A word the tagger calls a name keeps its capital")
    func taggedName() {
        let result = fit("Budi agreed.", before: "and", isName: { word, _, _ in word == "Budi" })
        #expect(result.text == " Budi agreed.")
    }

    @Test("An acronym or an inner capital is not a sentence capital",
          arguments: ["API calls fail.", "GitHub is slow.", "McKinsey called."])
    func innerCapitals(text: String) {
        #expect(fit(text, before: "and").text == " " + text)
    }

    @Test("Indonesian titles and day names keep their capital in an Indonesian dictation")
    func indonesian() {
        #expect(fit("Pak Budi sudah setuju.", before: "kata", locale: "id-ID").text == " Pak Budi sudah setuju.")
        #expect(fit("Senin kita mulai.", before: "jadi", locale: "id_ID").text == " Senin kita mulai.")
        // And an ordinary Indonesian word is lowered like any other.
        #expect(fit("Dan mereka setuju.", before: "sudah", locale: "id-ID").text == " dan mereka setuju.")
    }

    @Test("English day names are only protected in English")
    func dayNamesFollowTheLanguage() {
        #expect(fit("Monday works.", before: "so").text == " Monday works.")
        #expect(fit("Monday works.", before: "so", locale: "id-ID").text == " monday works.")
    }

    @Test("A lone capital letter is left alone, except the article")
    func singleLetters() {
        #expect(fit("B is the answer.", before: "option").text == " B is the answer.")
        #expect(fit("A new plan.", before: "and").text == " a new plan.")
    }

    // MARK: Spacing against punctuation and symbols

    @Test("No space after an opening bracket or inside an open quote")
    func openers() {
        #expect(fit("Like this.", before: "(").text == "Like this.")
        #expect(fit("Fix the build.", before: "git commit -m \"").text == "Fix the build.")
    }

    @Test("A space after a closing quote")
    func closingQuote() {
        #expect(fit("And then left.", before: "he said \"yes\"").text == " And then left.")
    }

    @Test("Quote parity is counted on the current line only")
    func quoteParityPerLine() {
        // One stray quote two lines up must not make this line's closing quote look like an opener.
        #expect(fit("Then left.", before: "a \" stray\nhe said \"yes\"").text == " Then left.")
    }

    @Test("No space is guessed after a symbol", arguments: ["/", "@", "#", "-", "_", "="])
    func symbols(symbol: String) {
        let result = fit("Something.", before: "path\(symbol)")
        #expect(!result.change.addedLeadingSpace)
    }

    @Test("A dictation that starts with punctuation hugs what came before")
    func leadingPunctuation() {
        #expect(fit(", and more.", before: "this").text == ", and more.")
    }

    @Test("A trailing space when the next character is a letter")
    func trailing() {
        let result = fit("Really", before: "It is ", after: "good")
        #expect(result.text == "really ")
        #expect(result.change.addedTrailingSpace)
        // Not when the dictation already ends in whitespace, and not before punctuation.
        #expect(!fit("really ", before: "It is ", after: "good").change.addedTrailingSpace)
        #expect(!fit("really", before: "It is ", after: ".").change.addedTrailingSpace)
        #expect(!fit("really", before: "It is ", after: "").change.addedTrailingSpace)
    }

    // MARK: Helpers

    @Test("First word and language code")
    func helpers() {
        #expect(CaretFit.firstWord(of: "  Hello, world") == "Hello")
        #expect(CaretFit.firstWord(of: "I'm here") == "I'm")
        #expect(CaretFit.firstWord(of: "...") == nil)
        #expect(CaretFit.languageCode("id-ID") == "id")
        #expect(CaretFit.languageCode("en_US") == "en")
        #expect(CaretFit.loweringFirstLetter("  Hello") == "  hello")
    }

    @Test("The real tagger can be asked, in both languages, without incident")
    func realTagger() {
        // No assertion on the answer: the model is Apple's and changes with the OS.
        _ = CaretFit.taggerSaysName("Budi", "Budi agreed to the plan.", "en-US")
        _ = CaretFit.taggerSaysName("Budi", "Budi sudah setuju.", "id-ID")
        _ = CaretFit.taggerSaysName("", "", "en-US")
    }
}

/// The dictionary's contribution to `CaretFit`.
@MainActor
@Suite("Caret fit — protected words")
struct CaretFitDictionaryTests {

    @Test("Capitalised first words of enabled terms and correction targets")
    func protectedWords() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("edict-caret-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = DictionaryStore(fileURL: directory.appendingPathComponent("dictionary.json"))
        store.add(DictionaryEntry(kind: .term("Contoso Cloud")))
        store.add(DictionaryEntry(kind: .term("northwind")))
        store.add(DictionaryEntry(kind: .correction(heard: "boo dee", write: "Budi Santoso")))
        var disabled = DictionaryEntry(kind: .term("Fabrikam"))
        disabled.enabled = false
        store.add(disabled)
        store.add(DictionaryEntry(kind: .snippet(trigger: "my sign off", expansion: "Regards,\nBudi")))

        #expect(store.capitalisedFirstWords() == ["Contoso", "Budi"])
    }
}
