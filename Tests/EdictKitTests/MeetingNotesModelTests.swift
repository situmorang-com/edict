import Foundation
import Testing
@testable import EdictKit

/// Synthetic meetings for the model suite. Placeholder names only; the figures are chosen so the
/// number check has something to do: spoken ("lima belas juta"), written ("Rp 15 juta") and a
/// percentage, plus a decision, an action with a named owner and one without.
enum MeetingNotesFixtures {

    private static func lines(_ spec: [(TimeInterval, MeetingSpeaker, String)]) -> [MeetingLine] {
        spec.map { MeetingLine(speaker: $0.1, start: $0.0, end: $0.0 + 9, text: $0.2) }
    }

    static let english = lines([
        (5, .others, "Morning everyone, can you hear me okay?"),
        (9, .me, "Yes, loud and clear. How was the weekend?"),
        (14, .others, "Good, a bit rainy. Okay, let's start."),
        (20, .others, "So the Northwind renewal is due at the end of January, and they are asking for a fifteen percent discount on a three year term."),
        (35, .me, "Our floor is ten percent. Anything below that needs approval from Budi Santoso."),
        (48, .others, "Fine. Let's agree that we offer twelve percent and nothing lower."),
        (58, .me, "Agreed. I'll send the revised quote to Northwind by Friday."),
        (68, .others, "And Budi will check whether the Contoso pilot can start on 15 March."),
    ])

    static let englishLater = lines([
        (130, .others, "On the Contoso pilot, the hardware arrives next week, so the start date holds."),
        (142, .me, "Good. Then the only open item is training. Who runs it?"),
        (150, .others, "Budi offered to run two training sessions for the Contoso team."),
        (161, .me, "Great, let's confirm that the pilot starts as planned."),
    ])

    static let indonesian = lines([
        (4, .others, "Selamat pagi semua, sudah bisa dengar suara saya?"),
        (8, .me, "Bisa, jelas. Apa kabar?"),
        (12, .others, "Baik. Oke, kita mulai saja."),
        (18, .others, "Jadi anggaran untuk proyek Contoso tahun depan kira-kira lima belas juta per bulan."),
        (30, .me, "Kalau Rp 15 juta per bulan, berarti total setahun sekitar seratus delapan puluh juta."),
        (44, .others, "Kita sepakat pakai vendor Northwind untuk server, bukan vendor yang lama."),
        (55, .me, "Oke, nanti Budi Santoso yang kirim kontraknya ke Northwind minggu depan."),
        (65, .others, "Saya juga akan cek jadwal pelatihan untuk tim."),
    ])

    static let smallTalk = lines([
        (3, .others, "Hi, can you hear me? Sorry, my camera is acting up again."),
        (9, .me, "No worries, we can hear you fine. How was the holiday?"),
        (15, .others, "Lovely, thanks, we went to the beach. The kids loved it."),
        (22, .me, "Nice. Let's give it a minute for the others to join."),
        (29, .others, "Sure, I'll grab a coffee in the meantime."),
    ])

    static let smallTalkIndonesian = lines([
        (3, .others, "Halo, kedengaran nggak? Maaf, kameraku lagi error."),
        (9, .me, "Kedengaran kok. Gimana liburannya kemarin?"),
        (15, .others, "Seru, kami ke pantai. Anak-anak senang sekali."),
        (22, .me, "Wah asyik. Kita tunggu sebentar ya, yang lain belum masuk."),
    ])
}

/// Real generations against Apple's on-device model.
///
/// Gated behind `EDICT_MODEL_TESTS=1` like the other model suites: not deterministic across OS
/// updates, seconds per call, and they need Apple Intelligence on the machine running them.
///
///     EDICT_MODEL_TESTS=1 swift test --filter MeetingNotesModel
///
/// Assertions check facts, language and shape, never wording. Each test prints its latency and
/// which checks fired, which is the measurement this suite exists to take.
@Suite(
    "Meeting notes — real model",
    .enabled(if: ProcessInfo.processInfo.environment["EDICT_MODEL_TESTS"] == "1"),
    .serialized
)
struct MeetingNotesModelTests {

    private static func requireReady(_ writer: MeetingNotesWriter, _ locale: String) async throws {
        if case .unavailable(let why) = await writer.availability(localeIdentifier: locale) {
            throw MeetingNotesFailure.modelUnavailable(why)
        }
    }

    private static func describe(_ card: MeetingCard) -> String {
        var out: [String] = card.points.map { "  point: \($0)" }
        out += card.decisions.map { "  decided: \($0)" }
        out += card.actions.map { "  to do: \($0.text)" + ($0.owner.map { " [\($0)]" } ?? "") }
        return out.isEmpty ? "  (empty)" : out.joined(separator: "\n")
    }

    private static func describe(_ report: MeetingNotesReport?) -> String {
        guard let report else { return "no report" }
        let fired = report.firings.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue)=\($0.value)" }
        return String(format: "%.2f s", report.duration) + ", attempts \(report.attempts), kept \(report.kept), checks [\(fired.joined(separator: ","))]"
    }

    /// Every item's figures are in the stretch — the check ran, so this holds by construction; it is
    /// asserted to catch the check being bypassed.
    private static func expectNoInventedFigures(_ card: MeetingCard, source: [MeetingLine]) {
        let supported = MeetingNotesCheck.supportedNumbers(in: source.map(\.text).joined(separator: "\n"))
        for item in MeetingNotesCheck.items(of: card) {
            #expect(MeetingNotesCheck.unsupportedNumber(in: item, supported: supported) == nil, "\(item)")
        }
    }

    @Test("English: points, the twelve-percent decision, actions, and only said owners")
    func englishCard() async throws {
        let writer = MeetingNotesWriter()
        try await Self.requireReady(writer, "en-US")
        let card = try await writer.card(for: MeetingNotesFixtures.english, earlier: [], title: "Northwind renewal", localeIdentifier: "en-US")
        print("[meeting-notes] en card: \(Self.describe(await writer.lastReport))\n\(Self.describe(card))")

        #expect(!card.isEmpty)
        let all = MeetingNotesCheck.items(of: card).joined(separator: " ").lowercased()
        #expect(all.contains("12") || all.contains("twelve"), "the agreed figure is noted")
        #expect(!card.actions.isEmpty, "two people said they would do something")
        for owner in card.actions.compactMap(\.owner) {
            #expect(MeetingNotesFixtures.english.contains { $0.text.contains(owner) }, "owner \(owner) was said")
        }
        Self.expectNoInventedFigures(card, source: MeetingNotesFixtures.english)
        #expect(card.from == 5)
        #expect(card.to == 77)
    }

    @Test("Indonesian: written in Indonesian, with the figure as said")
    func indonesianCard() async throws {
        let writer = MeetingNotesWriter()
        try await Self.requireReady(writer, "id-ID")
        let card = try await writer.card(for: MeetingNotesFixtures.indonesian, earlier: [], title: "Anggaran Contoso", localeIdentifier: "id-ID")
        print("[meeting-notes] id card: \(Self.describe(await writer.lastReport))\n\(Self.describe(card))")

        #expect(!card.isEmpty)
        let written = MeetingNotesCheck.items(of: card).joined(separator: ". ")
        #expect(!TextRefiner.languageDrifted(from: MeetingNotesFixtures.indonesian.map(\.text).joined(separator: " "), to: written))
        Self.expectNoInventedFigures(card, source: MeetingNotesFixtures.indonesian)
    }

    @Test("Small talk yields an empty card", arguments: ["en-US", "id-ID"])
    func smallTalk(locale: String) async throws {
        let writer = MeetingNotesWriter()
        try await Self.requireReady(writer, locale)
        let lines = locale == "en-US" ? MeetingNotesFixtures.smallTalk : MeetingNotesFixtures.smallTalkIndonesian
        let card = try await writer.card(for: lines, earlier: [], title: "", localeIdentifier: locale)
        print("[meeting-notes] small talk \(locale): \(Self.describe(await writer.lastReport))\n\(Self.describe(card))")
        #expect(card.decisions.isEmpty)
        #expect(card.actions.isEmpty)
        // Points are reported rather than required empty: whether the model notes "the holiday was
        // discussed" is the quality question this suite measures, and the print above records it.
        if !card.points.isEmpty { print("[meeting-notes] small talk \(locale) produced \(card.points.count) point(s)") }
    }

    @Test("The same stretch again, with its own card as earlier, adds nothing new")
    func noRepeats() async throws {
        let writer = MeetingNotesWriter()
        try await Self.requireReady(writer, "en-US")
        let first = try await writer.card(for: MeetingNotesFixtures.english, earlier: [], title: "Northwind renewal", localeIdentifier: "en-US")
        let again = try await writer.card(for: MeetingNotesFixtures.english, earlier: [first], title: "Northwind renewal", localeIdentifier: "en-US")
        print("[meeting-notes] repeat: \(Self.describe(await writer.lastReport))\n\(Self.describe(again))")
        let before = MeetingNotesCheck.items(of: first)
        for item in MeetingNotesCheck.items(of: again) {
            #expect(!MeetingNotesCheck.isDuplicate(item, of: before), "\(item)")
        }
    }

    @Test("A running summary over two cards, in English", .timeLimit(.minutes(2)))
    func englishSummary() async throws {
        let writer = MeetingNotesWriter()
        try await Self.requireReady(writer, "en-US")
        let card1 = try await writer.card(for: MeetingNotesFixtures.english, earlier: [], title: "Northwind renewal", localeIdentifier: "en-US")
        let summary1 = try await writer.updatedSummary(previous: "", adding: card1, localeIdentifier: "en-US")
        print("[meeting-notes] en summary 1: \(Self.describe(await writer.lastReport))\n  \(summary1)")

        let card2 = try await writer.card(for: MeetingNotesFixtures.englishLater, earlier: [card1], title: "Northwind renewal", localeIdentifier: "en-US")
        print("[meeting-notes] en card 2: \(Self.describe(await writer.lastReport))\n\(Self.describe(card2))")
        let summary2 = try await writer.updatedSummary(previous: summary1, adding: card2, localeIdentifier: "en-US")
        print("[meeting-notes] en summary 2: \(Self.describe(await writer.lastReport))\n  \(summary2)")

        for summary in [summary1, summary2] {
            let words = CleanUpCheck.words(in: summary).count
            #expect(words > 0 && words <= MeetingNotesWriter.summaryWordLimit)
            #expect(!summary.contains("\n"))
            #expect(!summary.hasPrefix("-"))
        }
        if !card2.isEmpty { #expect(summary2 != summary1) }
    }

    @Test("A running summary in Indonesian stays Indonesian", .timeLimit(.minutes(2)))
    func indonesianSummary() async throws {
        let writer = MeetingNotesWriter()
        try await Self.requireReady(writer, "id-ID")
        let card = try await writer.card(for: MeetingNotesFixtures.indonesian, earlier: [], title: "Anggaran Contoso", localeIdentifier: "id-ID")
        let summary = try await writer.updatedSummary(previous: "", adding: card, localeIdentifier: "id-ID")
        print("[meeting-notes] id summary: \(Self.describe(await writer.lastReport))\n  \(summary)")
        #expect(!TextRefiner.languageDrifted(from: MeetingNotesFixtures.indonesian.map(\.text).joined(separator: " "), to: summary))
        #expect(CleanUpCheck.words(in: summary).count <= MeetingNotesWriter.summaryWordLimit)
    }

    @Test("Cancelling a card releases the caller promptly")
    func cancellation() async throws {
        let writer = MeetingNotesWriter()
        try await Self.requireReady(writer, "en-US")
        let started = Date()
        let task = Task { try await writer.card(for: MeetingNotesFixtures.english, earlier: [], title: "", localeIdentifier: "en-US") }
        try await Task.sleep(for: .milliseconds(200))
        await writer.cancel()
        let result = await task.result
        let released = Date().timeIntervalSince(started)
        print("[meeting-notes] cancel: released after \(String(format: "%.2f", released)) s")
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(released < 2)
    }
}
