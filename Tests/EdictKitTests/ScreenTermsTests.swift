import Foundation
import Testing
@testable import EdictKit

/// Names picked out of on-screen text, to bias one utterance.
@Suite("Screen terms")
struct ScreenTermsTests {

    @Test("A capitalised word mid-sentence is a name; the capital a sentence starts with is not")
    func midSentence() {
        let text = "Yesterday we spoke to Contoso about the renewal. Tomorrow we call them again."
        #expect(ScreenTerms.extract(from: text) == ["Contoso"])
    }

    @Test("A run of capitalised words is one name")
    func phrases() {
        let text = "Please forward this to Budi Santoso before the meeting."
        #expect(ScreenTerms.extract(from: text) == ["Budi Santoso"])
    }

    @Test("A name that opens a sentence is kept when another capital follows it")
    func nameAtSentenceStart() {
        let text = "Budi Santoso approved the budget for next quarter."
        #expect(ScreenTerms.extract(from: text) == ["Budi Santoso"])
    }

    @Test("A word with a capital inside it is a name wherever it stands")
    func innerCapitals() {
        let text = "GitHub is down again and the iPhone build is stuck."
        #expect(ScreenTerms.extract(from: text) == ["GitHub", "iPhone"])
    }

    @Test("A toolbar of capitals contributes nothing; an acronym in a sentence does")
    func allCaps() {
        #expect(ScreenTerms.extract(from: "SEND CANCEL HELP").isEmpty)
        #expect(ScreenTerms.extract(from: "the new SLA covers the API from next month") == ["SLA", "API"])
    }

    @Test("Days, months and sentence openers are not names")
    func stoplist() {
        let text = "we meet on Monday and again in October, and The plan is unchanged."
        #expect(ScreenTerms.extract(from: text).isEmpty)
    }

    @Test("Terms the engine is already given are left out, whatever their case")
    func excluding() {
        let text = "we spoke to Contoso and to Northwind about it"
        #expect(ScreenTerms.extract(from: text, excluding: ["contoso"]) == ["Northwind"])
    }

    @Test("Most frequent first, then first seen, and never more than the limit")
    func ranking() {
        let text = """
            talk to Northwind today
            then Contoso, then Northwind, then Fabrikam
            and Contoso again, and Northwind
            """
        #expect(ScreenTerms.extract(from: text) == ["Northwind", "Contoso", "Fabrikam"])
        #expect(ScreenTerms.extract(from: text, limit: 1) == ["Northwind"])
        #expect(ScreenTerms.extract(from: text, limit: 0).isEmpty)

        let many = (0..<30).map { "we like Vendor\($0)x here" }.joined(separator: "\n")
        #expect(ScreenTerms.extract(from: many).count == ScreenTerms.limit)
    }

    @Test("Indonesian prose works the same way")
    func indonesian() {
        let text = "kemarin kami bertemu dengan Budi Santoso di kantor Contoso."
        #expect(ScreenTerms.extract(from: text) == ["Budi Santoso", "Contoso"])
    }

    @Test("Nothing in, nothing out")
    func empty() {
        #expect(ScreenTerms.extract(from: "").isEmpty)
        #expect(ScreenTerms.extract(from: "all lowercase words and nothing else here").isEmpty)
    }

    // MARK: Merging

    @Test("The user's own terms come first, and the screen displaces only the tail")
    func merge() {
        let own = (1...10).map { "own\($0)" }
        let merged = ScreenTerms.merge(own: own, screen: ["Contoso", "Northwind"], limit: 10)
        #expect(merged.count == 10)
        #expect(Array(merged.prefix(8)) == Array(own.prefix(8)))
        #expect(Array(merged.suffix(2)) == ["Contoso", "Northwind"])
    }

    @Test("A short list simply grows; the limit always holds")
    func mergeWithRoom() {
        #expect(ScreenTerms.merge(own: ["a", "b"], screen: ["Contoso"], limit: 50) == ["a", "b", "Contoso"])
        #expect(ScreenTerms.merge(own: ["a", "b"], screen: [], limit: 50) == ["a", "b"])
        #expect(ScreenTerms.merge(own: ["a", "b"], screen: ["Contoso"], limit: 0).isEmpty)
        let screen = (0..<20).map { "S\($0)" }
        let merged = ScreenTerms.merge(own: ["a"], screen: screen, limit: 50)
        #expect(merged.count == 1 + ScreenTerms.limit, "never more than a handful from the screen")
    }

    @Test("Reading the real screen is safe, whatever is on it")
    func readerDoesNotThrow() {
        // Without Accessibility this returns nil; with it, some text. Either way, no assertion on
        // what the machine running the tests happens to be showing.
        _ = ScreenReader.focusedWindowText()
    }
}
