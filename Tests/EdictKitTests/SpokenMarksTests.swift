import Foundation
import Testing
@testable import EdictKit

/// The inputs are what `DictationTranscriber` returned for the spoken sentence in the comment,
/// taken from `SpokenPunctuationProbeTests` on 2026-12-01 (synthetic voices).
@Suite("Spoken marks")
struct SpokenMarksTests {

    private func en(_ text: String, escape: Bool = true) -> String {
        SpokenMarks(localeIdentifier: "en-US", literalEscape: escape, extraMarks: true).apply(text).text
    }
    private func id(_ text: String, escape: Bool = true, extra: Bool = true) -> String {
        SpokenMarks(localeIdentifier: "id-ID", literalEscape: escape, extraMarks: extra).apply(text).text
    }

    @Test("The escape turns the engine's mark back into the word that was said")
    func escapeMarks() {
        // "The key is called literal comma"
        #expect(en("The key is called literal,") == "The key is called comma")
        // "Say literal exclamation mark please"
        #expect(en("Say literal! Please") == "Say exclamation mark please")
        // "Type literal new line in the box"
        #expect(en("Type literal.\nIn the box") == "Type new line in the box")
        #expect(en("Write literal, after the name") == "Write comma after the name")
        #expect(en("He typed literal? Twice") == "He typed question mark twice")
        #expect(en("Then literal: and stop") == "Then colon and stop")
    }

    @Test("Where the engine left the name as words, only the escape word comes out")
    func escapeWords() {
        // "It ends with literal period and stops"
        #expect(en("It ends with literal period and stops") == "It ends with period and stops")
        #expect(en("Literal new line is what I said") == "New line is what I said")
    }

    @Test("Indonesian, with either escape word")
    func indonesianEscape() {
        // "Tulis kata literal koma setelah nama"
        #expect(id("Tulis kata literal, setelah nama") == "Tulis kata koma setelah nama")
        // "Diakhiri dengan literal titik lalu berhenti"
        #expect(id("Diakhiri dengan literal. Lalu berhenti") == "Diakhiri dengan titik lalu berhenti")
        // "Ketik literal baris baru di kotak"
        #expect(id("Ketik literal\nDi kotak") == "Ketik baris baru di kotak")
        // "Tulis harfiah koma di sini"
        #expect(id("Tulis harfiah, di sini") == "Tulis koma di sini")
    }

    @Test("A capital the word would have had anyway is kept")
    func capitals() {
        #expect(en("Type literal. I think so") == "Type period I think so")
        #expect(en("Type literal. GitHub is next") == "Type period GitHub is next")
        #expect(en("Literal, is the key") == "Comma is the key")
    }

    @Test("The escape word alone, and inside other words, changes nothing")
    func notAnEscape() {
        for text in ["A literal translation", "He literally, said so", "Too illiteral, maybe", "literal"] {
            let result = SpokenMarks(localeIdentifier: "en-US", literalEscape: true, extraMarks: true).apply(text)
            #expect(result.text == text)
            #expect(result.changes == 0)
        }
    }

    @Test("With the escape off, a sentence ending in the word is safe")
    func escapeOff() {
        #expect(en("That reading is too literal, I think", escape: false) == "That reading is too literal, I think")
        // And with it on, this is the hazard the switch exists for.
        #expect(en("That reading is too literal, I think") == "That reading is too comma I think")
    }

    @Test("Indonesian quote commands become marks that sit against the quoted words")
    func quotes() {
        // "Buka kutip halo tutup kutip"
        #expect(id("Buka kutip halo tutup kutip") == "\"halo\"")
        // "Dia bilang buka kutip ya tutup kutip"
        #expect(id("Dia bilang buka kutip ya tutup kutip.") == "Dia bilang \"ya\".")
        // "tanda kutip" opens, then closes.
        #expect(id("Dia bilang tanda kutip ya tanda kutip lalu pergi") == "Dia bilang \"ya\" lalu pergi")
    }

    @Test("Quote commands are whole phrases, and English has none of its own")
    func quoteBoundaries() {
        #expect(id("Membuka kutipan itu sulit") == "Membuka kutipan itu sulit")
        #expect(id("Buka kutip halo tutup kutip", extra: false) == "Buka kutip halo tutup kutip")
        #expect(en("Buka kutip halo tutup kutip") == "Buka kutip halo tutup kutip")
    }

    @Test("Both switches off is a pass-through, and the count is of things acted on")
    func counts() {
        let off = SpokenMarks(localeIdentifier: "id-ID", literalEscape: false, extraMarks: false)
        #expect(off.isEmpty)
        #expect(off.apply("Buka kutip literal, tutup kutip") == .init(text: "Buka kutip literal, tutup kutip", changes: 0))
        let on = SpokenMarks(localeIdentifier: "id-ID", literalEscape: true, extraMarks: true)
        #expect(on.apply("Buka kutip literal, tutup kutip").changes == 3)
        #expect(on.apply("Buka kutip literal, tutup kutip").text == "\"koma\"")
    }
}
