import Foundation

/// One enabled snippet, ready to match.
public struct Snippet: Sendable, Hashable {
    public var entryID: UUID
    public var trigger: String
    public var expansion: String
}

/// Expands a dictation that is *exactly* a snippet's trigger.
///
/// **Whole utterance or nothing.** Wispr Flow describes snippets as a short spoken phrase that
/// expands into a saved block. The hazard is the one the correction pass already lives with: a rule
/// that fires inside ordinary sentences. A snippet is far worse there — saying "my sign-off" in the
/// middle of a sentence would paste a five-line signature into it — so it only fires when the trigger
/// is all that was said. Case, punctuation and spacing are ignored, because the recogniser's choice
/// of "My sign-off." versus "my sign off" is not the user's.
///
/// Built at key-down, like the corrector, so a dictionary edit mid-utterance cannot change the rules
/// under it.
public struct SnippetMatcher: Sendable {

    private let byTrigger: [String: Snippet]

    public init(snippets: [Snippet]) {
        var map: [String: Snippet] = [:]
        // First added wins on a duplicate trigger — the same deterministic tie-break as the corrector.
        for snippet in snippets {
            let key = Self.normalise(snippet.trigger)
            guard !key.isEmpty, map[key] == nil else { continue }
            map[key] = snippet
        }
        byTrigger = map
    }

    public static let empty = SnippetMatcher(snippets: [])

    public var isEmpty: Bool { byTrigger.isEmpty }

    /// The snippet whose trigger is the whole of `dictation`, or `nil`.
    public func match(_ dictation: String) -> Snippet? {
        guard !byTrigger.isEmpty else { return nil }
        return byTrigger[Self.normalise(dictation)]
    }

    /// Lowercased, with everything but letters and digits treated as a space, and spaces collapsed.
    static func normalise(_ text: String) -> String {
        let mapped = text.lowercased().unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(mapped).split(separator: " ").joined(separator: " ")
    }

    /// The expansion as a correction result, so history records it the way it records a correction:
    /// one hit, from what was said to what was inserted.
    static func expansionResult(_ snippet: Snippet, said: String) -> CorrectionResult {
        CorrectionResult(
            text: snippet.expansion,
            hits: [CorrectionHit(entryID: snippet.entryID, from: said, to: snippet.expansion, offset: 0)]
        )
    }
}

extension DictionaryStore {
    /// Every enabled snippet, in creation order.
    public func snippetMatcher() -> SnippetMatcher {
        SnippetMatcher(snippets: entries.compactMap { entry in
            guard entry.enabled, case .snippet(let trigger, let expansion) = entry.kind else { return nil }
            return Snippet(entryID: entry.id, trigger: trigger, expansion: expansion)
        })
    }
}
