import Foundation
import Synchronization
import Testing
@testable import EdictKit

/// Finding the words a user replaced after a dictation.
@Suite("Corrections — what was replaced")
struct EditSubstitutionTests {

    @Test("One misheard word, replaced in place")
    func oneWord() {
        let found = EditCheck.substitutions(
            inserted: "Please send the report to Contazo by Friday.",
            in: "Please send the report to Contoso by Friday."
        )
        #expect(found == [EditSubstitution(heard: "Contazo", typed: "Contoso")])
    }

    @Test("Punctuation stuck to the word is not part of the replacement")
    func punctuation() {
        let found = EditCheck.substitutions(
            inserted: "We met Budi Santosa, then left.",
            in: "We met Budi Santoso, then left."
        )
        #expect(found == [EditSubstitution(heard: "Santosa", typed: "Santoso")])
    }

    @Test("Two words heard as one name, and one name heard as two words")
    func spans() {
        #expect(EditCheck.substitutions(
            inserted: "open cloud code and run it",
            in: "open Claude Code and run it"
        ) == [EditSubstitution(heard: "cloud code", typed: "Claude Code")])
        #expect(EditCheck.substitutions(
            inserted: "deploy to north wind today",
            in: "deploy to Northwind today"
        ) == [EditSubstitution(heard: "north wind", typed: "Northwind")])
    }

    @Test("A capital fixed by hand is a replacement")
    func caseOnly() {
        #expect(EditCheck.substitutions(
            inserted: "ask contoso for the invoice",
            in: "ask Contoso for the invoice"
        ) == [EditSubstitution(heard: "contoso", typed: "Contoso")])
    }

    @Test("Words added or removed on their own are not replacements")
    func insertionsAndDeletions() {
        #expect(EditCheck.substitutions(
            inserted: "send the report today",
            in: "send the final report today"
        ).isEmpty)
        #expect(EditCheck.substitutions(
            inserted: "send the final report today",
            in: "send the report today"
        ).isEmpty)
    }

    @Test("Only punctuation changing is not a replacement")
    func punctuationOnly() {
        #expect(EditCheck.substitutions(
            inserted: "okay, see you then",
            in: "okay see you then!"
        ).isEmpty)
    }

    @Test("The dictation is found inside a longer field")
    func insideADocument() {
        let before = Array(repeating: "Earlier paragraph with other words in it.", count: 30).joined(separator: " ")
        let after = Array(repeating: "A later paragraph follows here too.", count: 30).joined(separator: " ")
        let found = EditCheck.substitutions(
            inserted: "Please send the report to Contazo by Friday.",
            in: before + " Please send the report to Contoso by Friday. " + after
        )
        #expect(found == [EditSubstitution(heard: "Contazo", typed: "Contoso")])
    }

    @Test("A replaced last word is found without reading on into the rest of the field")
    func lastWord() {
        let found = EditCheck.substitutions(
            inserted: "the invoice goes to Contazo",
            in: "the invoice goes to Contoso and then the next sentence starts here"
        )
        #expect(found == [EditSubstitution(heard: "Contazo", typed: "Contoso")])
    }

    @Test("A rewritten clause is too long to be a correction")
    func rewrite() {
        #expect(EditCheck.substitutions(
            inserted: "we should probably think about moving it",
            in: "we will definitely reschedule the whole thing to next quarter it"
        ).allSatisfy { $0.heard.split(separator: " ").count <= EditCheck.substitutionSpan })
    }

    @Test("Nothing to compare gives nothing back")
    func degenerate() {
        #expect(EditCheck.substitutions(inserted: "", in: "anything").isEmpty)
        #expect(EditCheck.substitutions(inserted: "hello there", in: "").isEmpty)
        #expect(EditCheck.substitutions(inserted: "same text here", in: "same text here").isEmpty)
    }
}

/// Which replacements become suggestions.
@Suite("Corrections — rule suggestions")
struct RuleSuggestionTests {

    private let id = UUID()

    @Test("A replaced word the engine was unsure of becomes a correction")
    func unsureWord() {
        let suggestions = RuleSuggestion.from(
            [EditSubstitution(heard: "Contazo", typed: "Contoso")],
            lowConfidenceWords: ["Contazo"],
            dictationWordCount: 8,
            transcriptID: id
        )
        #expect(suggestions.count == 1)
        #expect(suggestions.first?.kind == .correction)
        #expect(suggestions.first?.entryKind == .correction(heard: "Contazo", write: "Contoso"))
    }

    @Test("A replaced word the engine was sure of is a change of mind, and is left alone")
    func confidentWord() {
        // "Tuesday" was heard perfectly. The user meant Wednesday; that is not a mishearing.
        let suggestions = RuleSuggestion.from(
            [EditSubstitution(heard: "Tuesday", typed: "Wednesday")],
            lowConfidenceWords: ["Contazo"],
            dictationWordCount: 8,
            transcriptID: id
        )
        #expect(suggestions.isEmpty)
    }

    @Test("With no unsure words in the dictation, nothing is suggested at all")
    func noUnsureWords() {
        #expect(RuleSuggestion.from(
            [EditSubstitution(heard: "Contazo", typed: "Contoso")],
            lowConfidenceWords: [], dictationWordCount: 8, transcriptID: id
        ).isEmpty)
    }

    @Test("Confidence is matched without regard to case or attached punctuation")
    func matching() {
        let suggestions = RuleSuggestion.from(
            [EditSubstitution(heard: "contazo", typed: "Contoso")],
            lowConfidenceWords: ["Contazo,"],
            dictationWordCount: 8,
            transcriptID: id
        )
        #expect(suggestions.count == 1)
    }

    @Test("One unsure word in a two-word span is enough")
    func span() {
        let suggestions = RuleSuggestion.from(
            [EditSubstitution(heard: "cloud code", typed: "Claude Code")],
            lowConfidenceWords: ["cloud"],
            dictationWordCount: 6,
            transcriptID: id
        )
        #expect(suggestions.first?.entryKind == .correction(heard: "cloud code", write: "Claude Code"))
    }

    @Test("The same word with new capitals is offered as a term, not a correction")
    func term() {
        let suggestions = RuleSuggestion.from(
            [EditSubstitution(heard: "contoso", typed: "Contoso")],
            lowConfidenceWords: ["contoso"],
            dictationWordCount: 5,
            transcriptID: id
        )
        #expect(suggestions.first?.kind == .term)
        #expect(suggestions.first?.entryKind == .term("Contoso"))
    }

    @Test("A dictation that was mostly replaced was rewritten, and suggests nothing")
    func rewritten() {
        let substitutions = [
            EditSubstitution(heard: "one two", typed: "alpha beta"),
            EditSubstitution(heard: "three", typed: "gamma"),
        ]
        #expect(RuleSuggestion.from(
            substitutions, lowConfidenceWords: ["one", "three"], dictationWordCount: 6, transcriptID: id
        ).isEmpty)
    }

    @Test("Nothing already in the dictionary is offered again")
    func alreadyKnown() {
        let existing = [DictionaryEntry(kind: .correction(heard: "contazo", write: "Contoso"))]
        #expect(RuleSuggestion.from(
            [EditSubstitution(heard: "Contazo", typed: "Contoso")],
            lowConfidenceWords: ["Contazo"], dictationWordCount: 8, transcriptID: id, existing: existing
        ).isEmpty)
    }

    @Test("A short dictation with one misheard name is not mistaken for a rewrite")
    func shortDictation() {
        let suggestions = RuleSuggestion.from(
            [EditSubstitution(heard: "Contazo", typed: "Contoso")],
            lowConfidenceWords: ["Contazo"],
            dictationWordCount: 3,
            transcriptID: id
        )
        #expect(suggestions.count == 1)
    }

    @Test("At most three from one dictation")
    func cap() {
        let substitutions = (1...6).map { EditSubstitution(heard: "word\($0)x", typed: "fixed\($0)") }
        let suggestions = RuleSuggestion.from(
            substitutions,
            lowConfidenceWords: substitutions.map(\.heard),
            dictationWordCount: 100,
            transcriptID: id
        )
        #expect(suggestions.count == RuleSuggestion.perDictation)
    }
}

/// The watcher hands replacements over only when asked, and only for an edited dictation.
@Suite("Corrections — the watcher")
struct EditWatcherSubstitutionTests {

    private final class ScriptedProbe: FieldProbe, Sendable {
        private let readings: Mutex<[String?]>
        init(_ script: [String?]) { readings = Mutex(script) }
        func read() async -> String? {
            readings.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        }
    }

    private struct ScriptedProber: FieldProbing {
        let script: [String?]
        func captureFocused() async -> (any FieldProbe)? { ScriptedProbe(script) }
    }

    @Test("An edited dictation yields its replacements")
    func edited() async {
        let inserted = "Please send the report to Contazo by Friday."
        let edited = "Please send the report to Contoso by Friday."
        let observed = await EditWatcher.observeDetailed(
            inserted: inserted,
            prober: ScriptedProber(script: [inserted, edited, edited, edited, edited, edited]),
            sleep: { _ in },
            findSubstitutions: true
        )
        #expect(observed?.check.outcome == .edited)
        #expect(observed?.substitutions == [EditSubstitution(heard: "Contazo", typed: "Contoso")])
    }

    @Test("Nothing is looked for unless it was asked for")
    func notAsked() async {
        let inserted = "Please send the report to Contazo by Friday."
        let edited = "Please send the report to Contoso by Friday."
        let observed = await EditWatcher.observeDetailed(
            inserted: inserted,
            prober: ScriptedProber(script: [edited, edited, edited, edited, edited, edited]),
            sleep: { _ in },
            findSubstitutions: false
        )
        #expect(observed?.check.outcome == .edited)
        #expect(observed?.substitutions.isEmpty == true)
    }

    @Test("A dictation sent as inserted has no replacements")
    func zeroEdit() async {
        let inserted = "See you at five."
        let observed = await EditWatcher.observeDetailed(
            inserted: inserted,
            prober: ScriptedProber(script: [inserted, inserted, "", "", "", ""]),
            sleep: { _ in },
            findSubstitutions: true
        )
        #expect(observed?.check.outcome == .zeroEdit)
        #expect(observed?.substitutions.isEmpty == true)
    }

    @Test("The plain observation still answers as it did")
    func plainObserve() async {
        let inserted = "See you at five."
        let check = await EditWatcher.observe(
            inserted: inserted,
            prober: ScriptedProber(script: [inserted, inserted, inserted, inserted, inserted, inserted]),
            sleep: { _ in }
        )
        #expect(check?.outcome == .zeroEdit)
    }
}

/// Suggestions in the model: held, accepted, dismissed, never stored.
@MainActor
@Suite("Corrections — offering a rule")
struct RuleSuggestionModelTests {

    /// Ephemeral stores throughout: `AppModel`'s defaults are the shared singletons, which read
    /// and write the real support directory (RECON amendment 39).
    private func isolatedModel() -> AppModel {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("edict-suggest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return AppModel(
            settings: Settings(defaults: EphemeralDefaults()),
            dictionary: DictionaryStore(fileURL: root.appendingPathComponent("dictionary.json")),
            history: HistoryStore(fileURL: root.appendingPathComponent("history.json")),
            loginItem: LoginItem(service: nil)
        )
    }

    @Test("A suggestion is added once, and the list is capped")
    func offer() {
        let model = isolatedModel()
        let id = UUID()
        let one = RuleSuggestion(transcriptID: id, heard: "Contazo", typed: "Contoso", kind: .correction)
        model.offer([one])
        model.offer([RuleSuggestion(transcriptID: id, heard: "Contazo", typed: "Contoso", kind: .correction)])
        #expect(model.ruleSuggestions.count == 1)

        model.offer((0..<20).map {
            RuleSuggestion(transcriptID: id, heard: "heard\($0)", typed: "typed\($0)", kind: .correction)
        })
        #expect(model.ruleSuggestions.count == AppModel.maxRuleSuggestions)
    }

    @Test("Accepting writes the rule to the dictionary; dismissing writes nothing")
    func acceptAndDismiss() {
        let model = isolatedModel()
        let before = model.dictionary.entries.count
        let id = UUID()
        let keep = RuleSuggestion(transcriptID: id, heard: "Contazo", typed: "Contoso", kind: .correction)
        let drop = RuleSuggestion(transcriptID: id, heard: "north wind", typed: "Northwind", kind: .correction)
        model.offer([keep, drop])

        model.dismiss(drop)
        #expect(model.dictionary.entries.count == before)
        #expect(model.ruleSuggestions == [keep])

        model.accept(keep)
        #expect(model.ruleSuggestions.isEmpty)
        #expect(model.dictionary.entries.count == before + 1)
        #expect(model.dictionary.entries.contains { $0.kind == .correction(heard: "Contazo", write: "Contoso") })
    }
}
