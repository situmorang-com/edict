import Foundation
import Testing
@testable import EdictKit

@Suite("Snippets")
@MainActor
struct SnippetTests {

    private let signOff = "Salam,\nBudi Santoso\nNorthwind"

    private func matcher(_ pairs: [(String, String)]) -> SnippetMatcher {
        SnippetMatcher(snippets: pairs.map { Snippet(entryID: UUID(), trigger: $0.0, expansion: $0.1) })
    }

    @Test("A whole-utterance trigger expands, ignoring case, punctuation and spacing")
    func wholeUtteranceMatches() {
        let m = matcher([("my sign off", signOff)])
        #expect(m.match("My sign-off.")?.expansion == signOff)
        #expect(m.match("  my   SIGN off  ")?.expansion == signOff)
    }

    @Test("The trigger inside a sentence stays as words")
    func notInsideASentence() {
        let m = matcher([("my sign off", signOff)])
        #expect(m.match("please add my sign off to the email") == nil)
        #expect(m.match("my sign off please") == nil)
    }

    @Test("Indonesian triggers work the same way")
    func indonesian() {
        let m = matcher([("salam penutup", signOff)])
        #expect(m.match("Salam penutup.")?.expansion == signOff)
        #expect(m.match("tolong pakai salam penutup") == nil)
    }

    @Test("A duplicate trigger keeps the first snippet added")
    func duplicates() {
        let m = matcher([("sig", "first"), ("SIG", "second")])
        #expect(m.match("sig")?.expansion == "first")
    }

    @Test("The expansion is recorded as one hit, from what was said to what was inserted")
    func expansionHit() {
        let snippet = Snippet(entryID: UUID(), trigger: "sig", expansion: signOff)
        let result = SnippetMatcher.expansionResult(snippet, said: "Sig.")
        #expect(result.text == signOff)
        #expect(result.hits.count == 1)
        #expect(result.hits[0].entryID == snippet.entryID)
        #expect(result.hits[0].from == "Sig.")
    }

    // MARK: Storage and dictionary

    @Test("A hand-written snippet loads, keeping its line breaks")
    func handWrittenLoads() throws {
        let json = #"{"type":"snippet","trigger":"my sign off","expansion":"Salam,\nBudi Santoso"}"#
        let entry = try JSONDecoder().decode(DictionaryEntry.self, from: Data(json.utf8))
        #expect(entry.kind == .snippet(trigger: "my sign off", expansion: "Salam,\nBudi Santoso"))
    }

    @Test("A snippet with nothing to expand to is rejected, not loaded as an empty insertion")
    func missingExpansionRejected() {
        let json = #"{"type":"snippet","trigger":"my sign off"}"#
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(DictionaryEntry.self, from: Data(json.utf8))
        }
    }

    @Test("A snippet round-trips through the file format with readable keys")
    func roundTrip() throws {
        let entry = DictionaryEntry(kind: .snippet(trigger: "sig", expansion: signOff))
        let data = try JSONEncoder().encode(entry)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains(#""type":"snippet""#))
        #expect(text.contains(#""trigger":"sig""#))
        #expect(try JSONDecoder().decode(DictionaryEntry.self, from: data).kind == entry.kind)
    }

    @Test("Snippets never become correction rules or biasing strings, and disabled ones never match")
    func keptOutOfTheOtherLayers() {
        let store = DictionaryStore(fileURL: URL(fileURLWithPath: "/dev/null"))
        store.add(DictionaryEntry(kind: .snippet(trigger: "Quarterly Template", expansion: "Q-template")))
        store.add(DictionaryEntry(kind: .snippet(trigger: "old sig", expansion: "x"), enabled: false))
        store.add(DictionaryEntry(kind: .term("Danantara")))
        #expect(store.compiledRules(includeTermCaseNormalisation: true).count == 1)
        #expect(store.biasingStrings(limit: 50) == ["Danantara"])
        let matcher = store.snippetMatcher()
        #expect(matcher.match("quarterly template")?.expansion == "Q-template")
        #expect(matcher.match("old sig") == nil)
    }

    @Test("A one-word trigger gets a notice; two words are fine; an empty half is a warning")
    func risk() {
        #expect(DictionaryStore.assessRisk(for: .snippet(trigger: "thanks", expansion: "Thanks!")).level == .notice)
        #expect(DictionaryStore.assessRisk(for: .snippet(trigger: "my sign off", expansion: "x")) == .ok)
        #expect(DictionaryStore.assessRisk(for: .snippet(trigger: "sig", expansion: "  ")).level == .warning)
    }

    @Test("The editor round-trips a snippet")
    func editorDraft() {
        let entry = DictionaryEntry(kind: .snippet(trigger: "sig", expansion: signOff))
        var draft = EntryDraft(editing: entry)
        #expect(draft.mode == .snippet)
        #expect(draft.kind == entry.kind)
        #expect(draft.isSavable)
        draft.mode = .correction
        #expect(!draft.isSnippet)
        #expect(draft.isCorrection)
    }
}
