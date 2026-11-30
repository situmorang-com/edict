import Foundation
import Testing
@testable import EdictKit

// MARK: - Matching one reading

@Suite("Edit check — one reading")
struct EditMatchTests {

    @Test("Text present word for word is verbatim, wherever it sits in the field")
    func verbatim() {
        #expect(EditCheck.match(inserted: "See you at nine.", in: "Hi Rina. See you at nine. Thanks") == .verbatim)
        #expect(EditCheck.match(inserted: "  See you at nine.  ", in: "See you at nine.") == .verbatim)
    }

    @Test("A changed word is an edit, and the count is the number of words that changed")
    func oneWordChanged() {
        let m = EditCheck.match(inserted: "the meeting is on tuesday at nine", in: "the meeting is on Wednesday at nine")
        #expect(m == .edited(changedWords: 1))
    }

    @Test("A capital letter fixed by hand counts as an edit")
    func capitalisationIsAnEdit() {
        #expect(EditCheck.match(inserted: "meet adaro tomorrow", in: "meet Adaro tomorrow") == .edited(changedWords: 1))
    }

    @Test("Words deleted from the dictation count as changed")
    func deletion() {
        #expect(EditCheck.match(inserted: "one two three four", in: "one two four") == .edited(changedWords: 1))
    }

    @Test("Under half the words surviving reads as different text, not an edit")
    func absentWhenMostlyGone() {
        #expect(EditCheck.match(inserted: "one two three four five six", in: "seven two eight") == .absent)
    }

    @Test("An empty field, or an empty dictation, is absent")
    func emptyIsAbsent() {
        #expect(EditCheck.match(inserted: "hello there", in: "") == .absent)
        #expect(EditCheck.match(inserted: "   ", in: "anything") == .absent)
    }

    @Test("Indonesian dictation matches the same way")
    func indonesian() {
        #expect(EditCheck.match(inserted: "Saya akan kirim proposalnya besok.",
                                in: "Pak, saya akan kirim proposalnya besok.") == .edited(changedWords: 1))
        #expect(EditCheck.match(inserted: "kirim besok", in: "Oke, kirim besok ya") == .verbatim)
    }
}

// MARK: - Combining readings

@Suite("Edit check — a series of readings")
struct EditClassifyTests {

    @Test("Seen verbatim, then gone — a chat message sent as inserted — is zero-edit")
    func sentAsInserted() {
        let check = EditCheck.classify(inserted: "on my way", readings: [(1, "on my way"), (3, ""), (6, "")])
        #expect(check.outcome == .zeroEdit)
        #expect(check.observedFor == 1)
    }

    @Test("The verdict rests on the last reading where the text was recognisable")
    func lastRecognisableWins() {
        let check = EditCheck.classify(
            inserted: "send the deck to sompo",
            readings: [(1, "send the deck to sompo"), (3, "send the deck to Sompo"), (6, "")]
        )
        #expect(check.outcome == .edited)
        #expect(check.changedWords == 1)
        #expect(check.observedFor == 3)
    }

    @Test("A field that could never be read is unmeasured, never zero-edit")
    func unreadable() {
        let check = EditCheck.classify(inserted: "hello", readings: [(1, nil), (3, nil)])
        #expect(check.outcome == .unmeasured)
        #expect(check.reason != nil)
    }

    @Test("Text never found in the field is unmeasured")
    func neverFound() {
        let check = EditCheck.classify(inserted: "hello there friend", readings: [(1, "something else entirely")])
        #expect(check.outcome == .unmeasured)
    }

    @Test("Unreadable readings in the middle are skipped, not treated as absence")
    func gapsAreSkipped() {
        let check = EditCheck.classify(inserted: "hello there", readings: [(1, "hello there"), (3, nil), (6, "hello there")])
        #expect(check.outcome == .zeroEdit)
        #expect(check.observedFor == 6)
    }
}

// MARK: - The watcher's schedule

/// A field whose value changes on a script, keyed by reading number.
private final class ScriptedField: FieldProbe, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String?]
    private var index = 0
    private(set) var reads = 0

    init(_ values: [String?]) { self.values = values }

    func read() async -> String? {
        lock.withLock {
            reads += 1
            defer { index += 1 }
            return index < values.count ? values[index] : values.last ?? nil
        }
    }
}

private struct ScriptedProber: FieldProbing {
    let field: ScriptedField?
    func captureFocused() async -> (any FieldProbe)? { field }
}

@Suite("Edit watcher")
struct EditWatcherTests {

    private let noSleep: @Sendable (TimeInterval) async throws -> Void = { _ in }

    @Test("No readable field means unmeasured, without reading anything")
    func noField() async {
        let check = await EditWatcher.observe(inserted: "hi", prober: ScriptedProber(field: nil), sleep: noSleep)
        #expect(check?.outcome == .unmeasured)
    }

    @Test("Stops reading once the text has been gone twice in a row after being seen")
    func stopsAfterSent() async {
        let field = ScriptedField(["on my way", "", "", "on my way again"])
        let check = await EditWatcher.observe(inserted: "on my way", prober: ScriptedProber(field: field), sleep: noSleep)
        #expect(check?.outcome == .zeroEdit)
        #expect(field.reads == 3)   // never reached the fourth reading
    }

    @Test("Reads the whole schedule when the text stays in the field")
    func readsWholeSchedule() async {
        let field = ScriptedField(["draft text here"])
        let check = await EditWatcher.observe(inserted: "draft text here", prober: ScriptedProber(field: field), sleep: noSleep)
        #expect(check?.outcome == .zeroEdit)
        #expect(field.reads == EditWatcher.schedule.count)
    }

    @Test("A cancelled sleep ends the watch with no verdict")
    func cancelled() async {
        let field = ScriptedField(["x"])
        let check = await EditWatcher.observe(
            inserted: "x", prober: ScriptedProber(field: field), sleep: { _ in throw CancellationError() }
        )
        #expect(check == nil)
        #expect(field.reads == 0)
    }

    @Test("Overlapping watches are capped; the oldest is cancelled")
    @MainActor
    func capped() async {
        let watcher = EditWatcher(
            prober: ScriptedProber(field: ScriptedField(["x"])),
            sleep: { _ in try await Task.sleep(for: .seconds(60)) }
        )
        for _ in 0..<(EditWatcher.maxConcurrent + 2) {
            watcher.watch(id: UUID(), inserted: "x") { _ in }
        }
        #expect(watcher.activeCount == EditWatcher.maxConcurrent)
        watcher.cancelAll()
        #expect(watcher.activeCount == 0)
    }
}

// MARK: - The rate

@Suite("Edit rate")
struct EditRateReportTests {

    private func t(_ app: String, _ outcome: EditCheck.Outcome?, daysAgo: Double = 1, locale: String = "en-US") -> Transcript {
        Transcript(
            createdAt: Date().addingTimeInterval(-daysAgo * 86_400),
            rawText: "x", text: "x",
            localeIdentifier: locale,
            targetAppName: app,
            injection: .accessibility,
            editCheck: outcome.map { EditCheck(outcome: $0) }
        )
    }

    @Test("Unmeasured dictations are excluded from the rate, and reported as coverage")
    func unmeasuredExcluded() {
        let report = EditRateReport.summarise(
            [t("Mail", .zeroEdit), t("Mail", .zeroEdit), t("Mail", .edited), t("Slack", .unmeasured)],
            since: .distantPast
        )
        #expect(report.overall.rate == 2.0 / 3.0)
        #expect(report.overall.coverage == 3.0 / 4.0)
    }

    @Test("Dictations without a check, and older than the window, are not counted")
    func filtering() {
        let report = EditRateReport.summarise(
            [t("Mail", nil), t("Mail", .edited, daysAgo: 40), t("Mail", .zeroEdit)],
            since: Date().addingTimeInterval(-30 * 86_400)
        )
        #expect(report.overall.total == 1)
        #expect(report.overall.rate == 1)
    }

    @Test("Per-app and per-language breakdowns are sorted by volume")
    func breakdowns() {
        let report = EditRateReport.summarise(
            [t("Slack", .zeroEdit), t("Mail", .edited, locale: "id-ID"), t("Mail", .zeroEdit, locale: "id-ID")],
            since: .distantPast
        )
        #expect(report.byApp.map(\.name) == ["Mail", "Slack"])
        #expect(report.byLanguage.first?.identifier == "id-ID")
    }

    @Test("With nothing measured there is no rate, not a zero")
    func noRate() {
        #expect(EditRate(unmeasured: 3).rate == nil)
        #expect(EditRate().coverage == nil)
    }
}

// MARK: - Storage

@Suite("Edit check storage")
@MainActor
struct EditCheckStorageTests {

    @Test("A history file written before edit checks existed still loads")
    func oldFilesLoad() throws {
        let json = #"[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","rawText":"hi","text":"hi"}]"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let loaded = try decoder.decode([Transcript].self, from: Data(json.utf8))
        #expect(loaded.count == 1)
        #expect(loaded[0].editCheck == nil)
    }

    @Test("A malformed edit check costs the check, never the transcript")
    func malformedCheck() throws {
        let json = #"[{"rawText":"hi","text":"hi","editCheck":{"outcome":"nonsense"}}]"#
        let loaded = try JSONDecoder().decode([Transcript].self, from: Data(json.utf8))
        #expect(loaded.count == 1)
        #expect(loaded[0].editCheck == nil)
    }

    @Test("A recorded check round-trips, and stores no text")
    func roundTrip() throws {
        let check = EditCheck(outcome: .edited, changedWords: 2, observedFor: 3)
        let data = try JSONEncoder().encode(Transcript(rawText: "a", text: "a", editCheck: check))
        let decoded = try JSONDecoder().decode(Transcript.self, from: data)
        #expect(decoded.editCheck == check)
        let stored = String(decoding: try JSONEncoder().encode(check), as: UTF8.self)
        #expect(!stored.contains("text"))
    }

    @Test("recordEditCheck attaches to the right row and ignores a deleted one")
    func record() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("edict-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HistoryStore(fileURL: dir.appendingPathComponent("history.json"), limit: { 100 })
        let kept = Transcript(rawText: "one", text: "one")
        store.append(kept)
        store.recordEditCheck(EditCheck(outcome: .zeroEdit), for: kept.id)
        store.recordEditCheck(EditCheck(outcome: .edited), for: UUID())
        #expect(store.transcripts.first?.editCheck?.outcome == .zeroEdit)
        #expect(store.totalWords == 1)
    }
}
