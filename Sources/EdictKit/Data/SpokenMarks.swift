import Foundation

// MARK: - SpokenMarks

/// The two things Apple's dictation engine does not do with spoken punctuation.
///
/// ## What the engine already does, so this does not
///
/// Measured on 2026-12-01 with synthetic voices (RECON, "Spoken punctuation — what the engine does
/// by itself"): `DictationTranscriber` turns "comma", "period", "question mark", "new line", "new
/// paragraph", "open parenthesis", "dash", "ellipsis", "hashtag", "slash", "all caps" and their
/// Indonesian counterparts ("koma", "titik", "tanda tanya", "baris baru", "buka kurung", "garis
/// miring") into the marks themselves. A table of Edict's own for those would write every mark
/// twice. What is left is small, and it is all this type holds:
///
/// 1. **Saying a mark's name and meaning the word.** "Type the word comma here" comes back as
///    "Type the word, here", with no way to stop it. With the escape on, "literal comma" — which
///    the engine returns as `literal,` — becomes the word "comma".
/// 2. **Marks the engine leaves as words.** Indonesian "buka kutip" and "tutup kutip" came back
///    verbatim where English "open quote" became `"`.
///
/// ## The hazard, stated
///
/// The escape cannot tell "literal comma" from a clause that really ends in the word "literal":
/// "That reading is too literal, I think" loses its comma and gains the word. That is why it is a
/// switch and why it is off unless asked for. The quote commands have no such reading — nobody says
/// "tutup kutip" and means anything else.
///
/// Pure and `Sendable`. Text with nothing to change comes back identical.
public struct SpokenMarks: Sendable {

    public struct Result: Sendable, Hashable {
        public var text: String
        /// How many escapes and marks were acted on. A count only.
        public var changes: Int
    }

    private let language: String
    private let literalEscape: Bool
    private let extraMarks: Bool

    public init(localeIdentifier: String, literalEscape: Bool, extraMarks: Bool) {
        self.language = CaretFit.languageCode(localeIdentifier)
        self.literalEscape = literalEscape
        self.extraMarks = extraMarks
    }

    public var isEmpty: Bool { !literalEscape && !extraMarks }

    // MARK: Tables

    /// The word said before a mark's name to mean the name itself.
    static func escapeWords(for language: String) -> [String] {
        switch language {
        case "id", "ms": ["literal", "harfiah"]
        default: ["literal"]
        }
    }

    /// What each mark is called, per language: the word the escape puts back.
    static func names(for language: String) -> [(mark: String, name: String)] {
        switch language {
        case "id", "ms":
            [
                ("\n\n", "paragraf baru"), ("\n", "baris baru"), ("...", "titik titik titik"),
                ("\u{2026}", "titik titik titik"), (",", "koma"), (".", "titik"), ("!", "tanda seru"),
                ("?", "tanda tanya"), (":", "titik dua"), ("(", "buka kurung"), (")", "tutup kurung"),
                ("/", "garis miring"),
            ]
        default:
            [
                ("\n\n", "new paragraph"), ("\n", "new line"), ("...", "ellipsis"), ("\u{2026}", "ellipsis"),
                (",", "comma"), (".", "period"), ("!", "exclamation mark"), ("?", "question mark"),
                (":", "colon"), (";", "semicolon"), ("(", "open parenthesis"), (")", "close parenthesis"),
                ("/", "slash"), ("#", "hashtag"), ("*", "asterisk"), ("_", "underscore"),
            ]
        }
    }

    enum Hug: Sendable { case next, previous, byParity }

    /// Marks the engine was measured leaving as words.
    static func extra(for language: String) -> [(phrase: [String], mark: String, hug: Hug)] {
        switch language {
        case "id", "ms":
            [
                (["buka", "kutip"], "\"", .next),
                (["tutup", "kutip"], "\"", .previous),
                (["tanda", "kutip"], "\"", .byParity),
            ]
        default:
            []
        }
    }

    // MARK: Apply

    public func apply(_ text: String) -> Result {
        guard !isEmpty, !text.isEmpty else { return Result(text: text, changes: 0) }
        var chars = Array(text)
        var changes = 0
        if extraMarks { changes += Self.applyExtra(&chars, language: language) }
        if literalEscape { changes += Self.applyEscape(&chars, language: language) }
        return changes == 0 ? Result(text: text, changes: 0) : Result(text: String(chars), changes: changes)
    }

    // MARK: Matching primitives

    private static func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "'" || c == "\u{2019}" }

    /// The end index when `word` stands at `at` as a whole word, compared without case.
    private static func match(_ word: String, in chars: [Character], at start: Int) -> Int? {
        if start > 0, isWord(chars[start - 1]) { return nil }
        var p = start
        for c in word {
            guard p < chars.count, String(chars[p]).lowercased() == String(c).lowercased() else { return nil }
            p += 1
        }
        if p < chars.count, isWord(chars[p]) { return nil }
        return p
    }

    /// The end index when the words of `phrase` stand at `at`, separated by plain spaces.
    private static func match(phrase: [String], in chars: [Character], at start: Int) -> Int? {
        var p = start
        for (index, word) in phrase.enumerated() {
            if index > 0 {
                let afterSpace = skipSpaces(chars, from: p)
                guard afterSpace > p else { return nil }
                p = afterSpace
            }
            guard let end = match(word, in: chars, at: p) else { return nil }
            p = end
        }
        return p
    }

    private static func skipSpaces(_ chars: [Character], from start: Int) -> Int {
        var p = start
        while p < chars.count, chars[p] == " " || chars[p] == "\t" { p += 1 }
        return p
    }

    private static func starts(_ chars: [Character], at start: Int, with string: String) -> Bool {
        let needle = Array(string)
        guard start + needle.count <= chars.count else { return false }
        return Array(chars[start..<(start + needle.count)]) == needle
    }

    // MARK: Extra marks

    private static func applyExtra(_ chars: inout [Character], language: String) -> Int {
        let table = extra(for: language)
        guard !table.isEmpty else { return 0 }
        var changes = 0
        var quotesOpen = false
        var i = 0
        while i < chars.count {
            if chars[i] == "\"" { quotesOpen.toggle() }
            var hit: (entry: (phrase: [String], mark: String, hug: Hug), end: Int)?
            for entry in table {
                if let end = match(phrase: entry.phrase, in: chars, at: i) { hit = (entry, end); break }
            }
            guard let hit else { i += 1; continue }

            let (entry, end) = hit
            let opens: Bool
            switch entry.hug {
            case .next: opens = true
            case .previous: opens = false
            case .byParity: opens = !quotesOpen
            }
            quotesOpen = opens

            var start = i, stop = end
            if opens {
                // An opening mark sits against the word after it.
                stop = skipSpaces(chars, from: stop)
            } else {
                // A closing mark sits against the word before it.
                while start > 0, chars[start - 1] == " " || chars[start - 1] == "\t" { start -= 1 }
            }
            chars.replaceSubrange(start..<stop, with: Array(entry.mark))
            changes += 1
            i = start + entry.mark.count
        }
        return changes
    }

    // MARK: Escape

    private static let closesSentence: Set<String> = [".", "!", "?", "\n", "\n\n", "...", "\u{2026}"]
    /// Marks the engine writes after a space rather than against the escape word.
    private static let standsApart: Set<String> = ["(", "/", "#", "*", "_"]

    private static func applyEscape(_ chars: inout [Character], language: String) -> Int {
        let escapes = escapeWords(for: language)
        let names = names(for: language)
        var changes = 0
        var i = 0
        while i < chars.count {
            var matched: Int?
            for escape in escapes {
                if let end = match(escape, in: chars, at: i) { matched = end; break }
            }
            guard let escapeEnd = matched else {
                i += 1
                continue
            }
            let capital = chars[i].isUppercase

            // "literal period" left as words by the engine: the escape word alone comes out.
            let afterSpaces = skipSpaces(chars, from: escapeEnd)
            var leftAsWords: (mark: String, name: String)?
            if afterSpaces > escapeEnd {
                for entry in names where match(phrase: entry.name.split(separator: " ").map(String.init), in: chars, at: afterSpaces) != nil {
                    leftAsWords = entry
                    break
                }
            }
            if let name = leftAsWords {
                chars.removeSubrange(i..<afterSpaces)
                if capital { chars[i] = Character(String(chars[i]).uppercased()) }
                changes += 1
                i += name.name.count
                continue
            }

            // "literal," — the mark the engine made of the name, straight after the word. The
            // engine closes a sentence before a line break, so "literal.\n" is a line break too.
            var markStart = escapeEnd
            var found: (mark: String, name: String)?
            for entry in names {
                if starts(chars, at: escapeEnd, with: entry.mark) {
                    found = entry
                    break
                }
                if entry.mark.hasPrefix("\n"), starts(chars, at: escapeEnd, with: "." + entry.mark) {
                    found = entry
                    markStart = escapeEnd + 1
                    break
                }
                if standsApart.contains(entry.mark), afterSpaces > escapeEnd, starts(chars, at: afterSpaces, with: entry.mark) {
                    found = entry
                    markStart = afterSpaces
                    break
                }
            }
            guard let found else {
                i = escapeEnd
                continue
            }

            let rest = skipSpaces(chars, from: markStart + found.mark.count)
            if rest < chars.count, closesSentence.contains(found.mark) {
                // The engine capitalised the word after a mark that is now a word.
                if chars[rest].isUppercase, !keepsCapital(chars, from: rest) {
                    chars[rest] = Character(String(chars[rest]).lowercased())
                }
            }
            var replacement = Array(found.name)
            if capital { replacement[0] = Character(String(replacement[0]).uppercased()) }
            if rest < chars.count, isWord(chars[rest]) { replacement.append(" ") }
            chars.replaceSubrange(i..<rest, with: replacement)
            changes += 1
            i += replacement.count
        }
        return changes
    }

    /// "I", "I'm" and anything with a capital further in ("iPhone" has none first; "GitHub",
    /// "API") keep the capital they would have had mid-sentence anyway.
    private static func keepsCapital(_ chars: [Character], from start: Int) -> Bool {
        var end = start
        while end < chars.count, isWord(chars[end]) { end += 1 }
        let word = chars[start..<end]
        if word.count == 1 { return chars[start] == "I" }
        if word.first == "I", word.count > 1, word[word.index(after: word.startIndex)] == "'" || word[word.index(after: word.startIndex)] == "\u{2019}" { return true }
        return word.dropFirst().contains(where: \.isUppercase)
    }
}
