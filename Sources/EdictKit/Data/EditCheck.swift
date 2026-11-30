import Foundation

// MARK: - The verdict

/// Whether a dictation was sent the way Edict inserted it, or changed by hand first.
///
/// This is the *zero edit rate* idea, taken from how Wispr Flow describes measuring itself: the share
/// of dictations a person accepts without touching. It is a better target than word accuracy, because
/// it is the thing the user actually feels — a transcript can be 98 % right and still need the one
/// wrong name fixed before it can be sent.
///
/// **What is stored, and what is not.** Only the outcome, a count of changed words and how long the
/// field was watched. Never the field's text, never the edited version: the watcher reads somebody
/// else's document to compute this, and keeping any of it would turn a metric into a copy of that
/// document. See `EditWatcher`.
public struct EditCheck: Codable, Hashable, Sendable {

    public enum Outcome: String, Codable, Hashable, Sendable {
        /// The inserted text was still in the field, word for word, the last time it could be found.
        case zeroEdit
        /// The inserted text was found with some of its words changed.
        case edited
        /// No honest answer: the field could not be read, or the text was never found in it. Never
        /// counted as a success — an unmeasured dictation is left out of the rate, not added to it.
        case unmeasured
    }

    public var outcome: Outcome
    /// Words of the inserted text that were changed or removed. Set only for `.edited`.
    public var changedWords: Int?
    /// Why there is no answer. Set only for `.unmeasured`; one plain sentence.
    public var reason: String?
    /// Seconds between the insertion and the last reading the verdict rests on.
    public var observedFor: TimeInterval

    public init(outcome: Outcome, changedWords: Int? = nil, reason: String? = nil, observedFor: TimeInterval = 0) {
        self.outcome = outcome
        self.changedWords = changedWords
        self.reason = reason
        self.observedFor = observedFor
    }
}

// MARK: - Matching one reading

/// How the inserted text relates to one reading of the field.
public enum FieldMatch: Sendable, Hashable {
    /// Present exactly as inserted.
    case verbatim
    /// Recognisably present, with `changedWords` of its words different or gone.
    case edited(changedWords: Int)
    /// Not recognisably there: the field was cleared, the message was sent, or focus moved elsewhere.
    case absent
}

extension EditCheck {

    /// Readings longer than this are matched verbatim only. The word-alignment below is O(n·m), and a
    /// field this large is a whole document, where a dictated sentence is found by `contains` or not
    /// at all.
    static let alignmentWordCeiling = 4000

    /// Classify one reading of the field against the text Edict inserted.
    ///
    /// Word-level and case-sensitive on purpose: a user fixing a capital letter has edited the
    /// dictation, and that is exactly what this metric exists to notice.
    static func match(inserted: String, in field: String) -> FieldMatch {
        let target = inserted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return .absent }
        if field.contains(target) { return .verbatim }

        let words = Self.words(target)
        let fieldWords = Self.words(field)
        guard !fieldWords.isEmpty, fieldWords.count <= alignmentWordCeiling else { return .absent }

        let kept = longestCommonSubsequence(words, fieldWords)
        // Recognisably the same dictation: at least half its words survive, in order. Below that, a
        // reading is far more likely to be different text than a heavily edited version of ours.
        let needed = max(1, Int((Double(words.count) * 0.5).rounded(.up)))
        guard kept >= needed else { return .absent }
        return .edited(changedWords: max(1, words.count - kept))
    }

    /// Combine a series of readings, oldest first, into one verdict.
    ///
    /// `nil` in the series means the read failed. The verdict rests on the **last reading in which the
    /// text was still recognisable**: a chat field that showed the dictation verbatim and was then
    /// cleared by pressing Return was sent as inserted, which is a zero-edit. The known blind spot is
    /// the reverse — text deleted wholesale and retyped from scratch also ends in an absent reading,
    /// and reads as whatever was seen before it. That is a rare case and it is left as one.
    static func classify(inserted: String, readings: [(at: TimeInterval, value: String?)]) -> EditCheck {
        let readable = readings.filter { $0.value != nil }
        guard !readable.isEmpty else {
            return EditCheck(outcome: .unmeasured, reason: "The field could not be read.")
        }
        var last: (at: TimeInterval, match: FieldMatch)?
        for reading in readable {
            let m = match(inserted: inserted, in: reading.value ?? "")
            if m != .absent { last = (reading.at, m) }
        }
        guard let last else {
            return EditCheck(
                outcome: .unmeasured,
                reason: "The dictation was not found in the field.",
                observedFor: readable.last?.at ?? 0
            )
        }
        switch last.match {
        case .verbatim:
            return EditCheck(outcome: .zeroEdit, observedFor: last.at)
        case .edited(let changed):
            return EditCheck(outcome: .edited, changedWords: changed, observedFor: last.at)
        case .absent:
            return EditCheck(outcome: .unmeasured, observedFor: last.at)   // unreachable: filtered above
        }
    }

    static func words(_ text: String) -> [Substring] {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
    }

    /// Length of the longest common subsequence of two word lists. Two rows, so memory is O(m).
    static func longestCommonSubsequence(_ a: [Substring], _ b: [Substring]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var previous = [Int](repeating: 0, count: b.count + 1)
        var current = previous
        for word in a {
            for j in 1...b.count {
                current[j] = word == b[j - 1] ? previous[j - 1] + 1 : max(previous[j], current[j - 1])
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }
}

// MARK: - The rate

/// Zero-edit, edited and unmeasured counts over some set of dictations.
public struct EditRate: Hashable, Sendable {
    public var zeroEdit = 0
    public var edited = 0
    public var unmeasured = 0

    public init(zeroEdit: Int = 0, edited: Int = 0, unmeasured: Int = 0) {
        self.zeroEdit = zeroEdit
        self.edited = edited
        self.unmeasured = unmeasured
    }

    /// Dictations with a verdict either way.
    public var measured: Int { zeroEdit + edited }
    public var total: Int { measured + unmeasured }

    /// The share of measured dictations sent without an edit, or `nil` with nothing measured.
    /// Unmeasured dictations are excluded, never counted as successes.
    public var rate: Double? { measured > 0 ? Double(zeroEdit) / Double(measured) : nil }

    /// The share of dictations that could be measured at all. Printed next to the rate, because a
    /// 100 % rate over 2 of 40 dictations is not the same claim as 100 % over 38.
    public var coverage: Double? { total > 0 ? Double(measured) / Double(total) : nil }

    mutating func add(_ check: EditCheck) {
        switch check.outcome {
        case .zeroEdit: zeroEdit += 1
        case .edited: edited += 1
        case .unmeasured: unmeasured += 1
        }
    }
}

/// The rate overall, per app and per language, for dictations since a date.
public struct EditRateReport: Hashable, Sendable {
    public var overall = EditRate()
    /// Sorted by number of dictations, most first.
    public var byApp: [(name: String, rate: EditRate)] = []
    public var byLanguage: [(identifier: String, rate: EditRate)] = []

    public static func == (l: Self, r: Self) -> Bool {
        l.overall == r.overall
            && l.byApp.map(\.name) == r.byApp.map(\.name) && l.byApp.map(\.rate) == r.byApp.map(\.rate)
            && l.byLanguage.map(\.identifier) == r.byLanguage.map(\.identifier)
            && l.byLanguage.map(\.rate) == r.byLanguage.map(\.rate)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(overall)
        for entry in byApp { hasher.combine(entry.name); hasher.combine(entry.rate) }
        for entry in byLanguage { hasher.combine(entry.identifier); hasher.combine(entry.rate) }
    }

    /// Only dictations that carry a check count: imports, recordings from Edict's own window and
    /// anything from before the feature existed have nothing to say about editing.
    public static func summarise(_ transcripts: [Transcript], since: Date) -> EditRateReport {
        var report = EditRateReport()
        var apps: [String: EditRate] = [:]
        var languages: [String: EditRate] = [:]
        for t in transcripts where t.createdAt >= since {
            guard let check = t.editCheck else { continue }
            report.overall.add(check)
            apps[t.targetAppName ?? t.targetBundleID ?? "Unknown app", default: EditRate()].add(check)
            languages[t.localeIdentifier, default: EditRate()].add(check)
        }
        report.byApp = apps.map { (name: $0.key, rate: $0.value) }
            .sorted { ($0.rate.total, $1.name) > ($1.rate.total, $0.name) }
        report.byLanguage = languages.map { (identifier: $0.key, rate: $0.value) }
            .sorted { ($0.rate.total, $1.identifier) > ($1.rate.total, $0.identifier) }
        return report
    }
}
