import Foundation
import Testing
@testable import EdictKit

/// Saved meetings, in a temporary directory only: nothing here goes near the support directory.
@Suite("MeetingStore")
@MainActor
struct MeetingStoreTests {

    private func makeDirectory() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("edict-meetings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func record(title: String = "Contoso weekly", startedAt: TimeInterval = 1_800_000_000) -> MeetingRecord {
        let start = Date(timeIntervalSince1970: startedAt)
        return MeetingRecord(
            title: title, app: .zoom, startedAt: start, endedAt: start.addingTimeInterval(2_520),
            localeIdentifier: "en-US",
            lines: [
                MeetingLine(speaker: .others, start: 20, end: 30, text: "Northwind wants fifteen percent."),
                MeetingLine(speaker: .me, start: 5, end: 9, text: "Morning, everyone."),
            ],
            cards: [
                MeetingCard(
                    from: 0, to: 120, points: ["Northwind wants 15% off"], decisions: ["Offer 12%"],
                    actions: [MeetingAction(text: "Send the quote", owner: "Budi"), MeetingAction(text: "Book the room")],
                    // Whole seconds: `meeting.json` stores ISO 8601 dates, which keep no fraction.
                    createdAt: start.addingTimeInterval(125)
                ),
                MeetingCard(from: 120, to: 240, createdAt: start.addingTimeInterval(245)),
            ],
            summary: "Northwind asked for a discount and the team agreed to offer 12%.",
            summaryUpdatedAt: start.addingTimeInterval(130),
            audioFiles: [.me: "me.m4a", .others: "others.m4a"],
            accuratePass: .done(file: "transcript.json")
        )
    }

    @Test("A saved meeting loads back identical, in a folder named by date and id")
    func roundTrip() throws {
        let dir = try makeDirectory()
        let store = MeetingStore(directory: dir)
        let original = record()
        try store.save(original)
        #expect(store.meetings == [original])

        let folder = store.folder(for: original.id)
        #expect(folder.lastPathComponent == MeetingStore.folderName(for: original))
        #expect(folder.lastPathComponent.hasSuffix(" " + MeetingStore.idPrefix(original.id)))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("meeting.json").path))

        let fresh = MeetingStore(directory: dir)
        fresh.load()
        #expect(fresh.meetings == [original])
        #expect(fresh.folder(for: original.id) == folder)
        #expect(fresh.lastLoadSkipped == 0)
    }

    @Test("The folder name is local date to the minute, then eight hex digits of the id")
    func folderName() throws {
        var r = record()
        r.id = try #require(UUID(uuidString: "3F2A9C1B-0000-4000-8000-000000000000"))
        r.startedAt = Date(timeIntervalSince1970: 1_796_047_500) // 2026-11-30 14:05 UTC
        #expect(MeetingStore.folderName(for: r, timeZone: TimeZone(identifier: "UTC")!) == "2026-11-30 1405 3f2a9c1b")
    }

    @Test("The Markdown file is named by local date and title")
    func markdownFilename() {
        let utc = TimeZone(identifier: "UTC")!
        let start = 1_796_047_500.0 // 2026-11-30 14:05 UTC
        #expect(MeetingStore.markdownFilename(for: record(title: "Contoso weekly", startedAt: start), timeZone: utc)
            == "2026-11-30 Contoso weekly.md")
        // Separators become dashes, so the name cannot point into another folder.
        #expect(MeetingStore.markdownFilename(for: record(title: "Q4 / Northwind: pricing", startedAt: start), timeZone: utc)
            == "2026-11-30 Q4 - Northwind- pricing.md")
        // An empty title falls back to the app, as the Markdown's heading does.
        #expect(MeetingStore.markdownFilename(for: record(title: "  ", startedAt: start), timeZone: utc)
            == "2026-11-30 \(MeetingApp.zoom.displayName).md")
        // A leading dot would hide the file.
        #expect(MeetingStore.markdownFilename(for: record(title: ".hidden", startedAt: start), timeZone: utc)
            == "2026-11-30 hidden.md")
    }

    @Test("Saving the Markdown writes exactly the Markdown, and a refused folder reports a fault")
    func markdownWrite() throws {
        let dir = try makeDirectory()
        let r = record()
        let url = dir.appendingPathComponent(MeetingStore.markdownFilename(for: r))
        #expect(MeetingMarkdownFile.write(r, to: url) == .done("Saved"))
        #expect(try String(contentsOf: url, encoding: .utf8) == MeetingStore.markdown(r))

        let missing = dir.appendingPathComponent("not-there/meeting.md")
        #expect(MeetingMarkdownFile.write(r, to: missing).isFault)
    }

    @Test("A folder created before the first save is the one the save uses, and is findable by id")
    func createThenSave() throws {
        let dir = try makeDirectory()
        let store = MeetingStore(directory: dir)
        let r = record()
        let created = try store.createFolder(for: r)
        #expect(try store.createFolder(for: r) == created)
        try store.save(r)
        #expect(store.folder(for: r.id) == created)
        // A different store that has not loaded still finds it by the id suffix.
        #expect(MeetingStore(directory: dir).folder(for: r.id) == created)
    }

    @Test("An unknown id gets a stable path that does not exist")
    func unknownFolder() throws {
        let dir = try makeDirectory()
        let store = MeetingStore(directory: dir)
        let id = UUID()
        #expect(store.folder(for: id) == store.folder(for: id))
        #expect(!FileManager.default.fileExists(atPath: store.folder(for: id).path))
    }

    @Test("Meetings are newest first, and a re-save replaces rather than duplicates")
    func ordering() throws {
        let dir = try makeDirectory()
        let store = MeetingStore(directory: dir)
        let older = record(title: "Older", startedAt: 1_800_000_000)
        var newer = record(title: "Newer", startedAt: 1_800_100_000)
        try store.save(older)
        try store.save(newer)
        newer.summary = "Changed."
        try store.save(newer)
        #expect(store.meetings.map(\.title) == ["Newer", "Older"])
        #expect(store.meetings.first?.summary == "Changed.")

        let fresh = MeetingStore(directory: dir)
        fresh.load()
        #expect(fresh.meetings.map(\.title) == ["Newer", "Older"])
    }

    @Test("A corrupt meeting.json with no backup is skipped and counted; the others load")
    func corrupt() throws {
        let dir = try makeDirectory()
        let store = MeetingStore(directory: dir)
        let good = record(title: "Good")
        try store.save(good)
        let broken = dir.appendingPathComponent("2026-01-01 0900 deadbeef", isDirectory: true)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: broken.appendingPathComponent("meeting.json"))
        // A folder with audio and no record is not a meeting yet, and not an error.
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("2026-01-02 0900 cafef00d"), withIntermediateDirectories: true)

        let fresh = MeetingStore(directory: dir)
        fresh.load()
        #expect(fresh.meetings.map(\.id) == [good.id])
        #expect(fresh.lastLoadSkipped == 1)
        #expect(FileManager.default.fileExists(atPath: broken.appendingPathComponent("meeting.json").path), "left untouched")
    }

    @Test("A corrupt meeting.json falls back to its backup")
    func backup() throws {
        let dir = try makeDirectory()
        let store = MeetingStore(directory: dir)
        var r = record()
        try store.save(r)
        r.summary = "Second version."
        try store.save(r) // keeps the first as meeting.json.bak
        try Data().write(to: store.folder(for: r.id).appendingPathComponent("meeting.json"))

        let fresh = MeetingStore(directory: dir)
        fresh.load()
        #expect(fresh.meetings.count == 1)
        #expect(fresh.meetings.first?.summary == record().summary)
        #expect(fresh.lastLoadSkipped == 0)
    }

    @Test("Delete removes the folder, audio included, and the meeting")
    func delete() throws {
        let dir = try makeDirectory()
        let store = MeetingStore(directory: dir)
        let r = record()
        try store.save(r)
        let folder = store.folder(for: r.id)
        try Data([0, 1, 2]).write(to: folder.appendingPathComponent("me.m4a"))
        try store.delete(r.id)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(store.meetings.isEmpty)
        // Deleting again is harmless.
        try store.delete(r.id)
        let fresh = MeetingStore(directory: dir)
        fresh.load()
        #expect(fresh.meetings.isEmpty)
    }

    @Test("saveSoon updates the list at once and writes after the debounce; flush writes now")
    func debounced() async throws {
        let dir = try makeDirectory()
        let store = MeetingStore(directory: dir)
        store.debounce = 0.1
        var r = record()
        store.saveSoon(r)
        #expect(store.meetings == [r])
        let file = try store.createFolder(for: r).appendingPathComponent("meeting.json")

        // Poll rather than sleep past a deadline (RECON: wall-clock assertions).
        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: file.path), Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(FileManager.default.fileExists(atPath: file.path))

        store.debounce = 60
        r.summary = "Flushed."
        store.saveSoon(r)
        try store.flush()
        let fresh = MeetingStore(directory: dir)
        fresh.load()
        #expect(fresh.meetings.first?.summary == "Flushed.")
    }

    /// Covers a save still waiting out its debounce. The narrower window — a write already handed to
    /// the background when the delete lands — is guarded in `writePending` and is not reached here.
    @Test("Deleting a meeting cancels its pending debounced save")
    func deleteWhilePending() async throws {
        let dir = try makeDirectory()
        let store = MeetingStore(directory: dir)
        store.debounce = 0.05
        let r = record()
        _ = try store.createFolder(for: r)
        store.saveSoon(r)
        try store.delete(r.id)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!FileManager.default.fileExists(atPath: store.folder(for: r.id).path))
    }

    @Test("Markdown has title, date, duration, summary, cards and the transcript in time order")
    func markdown() throws {
        var r = record()
        r.startedAt = Date(timeIntervalSince1970: 1_796_047_500)
        r.endedAt = r.startedAt.addingTimeInterval(3_900)
        let md = MeetingStore.markdown(r, timeZone: TimeZone(identifier: "UTC")!)
        let expected = """
            # Contoso weekly

            - **Date:** Monday 30 November 2026
            - **Time:** 14:05–15:10 (1 h 05 min)
            - **Held on:** Zoom

            ## Summary

            - Northwind asked for a discount and the team agreed to offer 12%.

            ## Decisions

            1. Offer 12%

            ## Action items

            - [ ] Send the quote — Budi
            - [ ] Book the room — Owner not named

            ## Pointers

            ### 00:00–02:00

            - Northwind wants 15% off

            **Decisions**

            - Offer 12%

            **Action items**

            - Send the quote — Budi
            - Book the room — Owner not named

            ## Transcript

            [00:05] You: Morning, everyone.
            [00:20] Them: Northwind wants fifteen percent.

            """
        #expect(md == expected)
    }

    @Test("Markdown is laid out as minutes: header facts, summary, decisions, action items, then the discussion")
    func markdownNotes() throws {
        var r = record()
        r.startedAt = Date(timeIntervalSince1970: 1_796_047_500)
        r.endedAt = r.startedAt.addingTimeInterval(3_900)
        r.cards = []
        r.lines = []
        r.notes = MeetingNotes(
            overview: "Contoso and Northwind settled the discount.\nThe pilot starts in March.",
            topics: [
                MeetingTopic(title: "Discount", from: 0, to: 754, points: ["Northwind asked for 15%.", "12% was agreed."]),
                MeetingTopic(title: "", from: 754, to: 1_500, points: ["The pilot starts in March."]),
            ],
            decisions: ["Offer 12%"],
            followUps: [
                MeetingAction(text: "Send the quote", owner: "Budi", due: "by Thursday"),
                MeetingAction(text: "Confirm the venue", by: .init(side: .me), due: "this week"),
                MeetingAction(text: "Share the price list", askedBy: .init(side: .others)),
            ],
            stage: .closed
        )
        let md = MeetingStore.markdown(r, timeZone: TimeZone(identifier: "UTC")!)
        let expected = """
            # Contoso weekly

            - **Date:** Monday 30 November 2026
            - **Time:** 14:05–15:10 (1 h 05 min)
            - **Held on:** Zoom

            Notes written on this Mac from the live transcript.

            ## Summary

            - Contoso and Northwind settled the discount.
            - The pilot starts in March.

            ## Decisions

            1. Offer 12%

            ## Action items

            - [ ] Send the quote — Budi · due Thu 3 Dec
            - [ ] Confirm the venue — You · due this week
            - [ ] Share the price list — Asked by Them

            ## Discussed

            ### Discount (00:00–12:34)

            - Northwind asked for 15%.
            - 12% was agreed.

            ### 12:34–25:00

            - The pilot starts in March.

            """
        #expect(md == expected)
    }

    @Test("Key points are the overview's lines, or the sentences of an overview written as prose")
    func highlights() {
        let bullets = MeetingNotes(overview: MeetingNotes.overview(from: ["Northwind wants 15% off", " The pilot starts in March. ", ""]))
        #expect(bullets.highlights == ["Northwind wants 15% off", "The pilot starts in March."])
        #expect(bullets.overviewLine == "Northwind wants 15% off. The pilot starts in March.")
        let prose = MeetingNotes(overview: "We agreed on 2.5 million. Budi sends the contract. Start is 1 February.")
        #expect(prose.highlights == ["We agreed on 2.5 million.", "Budi sends the contract.", "Start is 1 February."])
        #expect(prose.overviewLine == prose.overview)
        #expect(MeetingNotes().highlights.isEmpty)
        // A meeting recorded before notes were kept shows its recap the same way.
        var old = record()
        old.notes = nil
        #expect(old.shownNotes.highlights == ["Northwind asked for a discount and the team agreed to offer 12%."])
    }

    @Test("A meeting with the others written down and no line of the user's has its side missing")
    func mySideMissing() {
        func line(_ speaker: MeetingSpeaker, _ index: Int) -> MeetingLine {
            MeetingLine(speaker: speaker, start: Double(index) * 5, end: Double(index) * 5 + 4, text: "Line number \(index).")
        }
        var r = record()
        r.lines = (0..<6).map { line(.others, $0) }
        #expect(r.mySideMissing)
        r.lines.append(line(.me, 6))
        #expect(!r.mySideMissing)
        // Too little said to tell.
        r.lines = (0..<4).map { line(.others, $0) }
        #expect(!r.mySideMissing)
        r.lines = []
        #expect(!r.mySideMissing)
    }

    @Test("An after-call pass waiting its turn survives a save")
    func waitingPass() throws {
        var r = record()
        r.accuratePass = .waiting
        let data = try MeetingStore.makeEncoder().encode(r)
        #expect(try MeetingStore.makeDecoder().decode(MeetingRecord.self, from: data).accuratePass == .waiting)
    }

    @Test("Markdown of a meeting in progress with nothing yet")
    func markdownBare() {
        let r = MeetingRecord(title: "  ", app: .teams, startedAt: Date(timeIntervalSince1970: 1_796_047_500), localeIdentifier: "id-ID")
        let md = MeetingStore.markdown(r, timeZone: TimeZone(identifier: "UTC")!)
        #expect(md == "# Microsoft Teams\n\n- **Date:** Monday 30 November 2026\n- **Time:** 14:05, in progress\n- **Held on:** Microsoft Teams\n")
    }

    @Test("Durations read as minutes, then hours and minutes")
    func durations() {
        #expect(MeetingStore.durationText(20) == "under a minute")
        #expect(MeetingStore.durationText(2_520) == "42 min")
        #expect(MeetingStore.durationText(3_900) == "1 h 05 min")
    }
}
