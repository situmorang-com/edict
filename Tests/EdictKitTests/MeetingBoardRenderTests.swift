import AppKit
import Foundation
import SwiftUI
import Testing
@testable import EdictKit

/// The meeting board's arithmetic, and its proof sheets.
@Suite("Meeting board")
struct MeetingBoardTests {

    // MARK: - The notes' caption

    @Test("the line over the notes says how fresh they are, then what they were written from")
    @MainActor
    func notesCaption() {
        let now = Date()
        var record = MeetingFixtures.liveEnglish(now: now).record
        record.notes?.updatedAt = now.addingTimeInterval(-82)
        #expect(MeetingDigest.notesCaption(record, finished: false, now: now) == "Updated 1:22 ago")
        record.notes?.stage = .closed
        #expect(MeetingDigest.notesCaption(record, finished: true, now: now) == "Final notes")
        record.notes?.stage = .accurate
        #expect(MeetingDigest.notesCaption(record, finished: true, now: now) == "Final notes · from the after-call transcript")
        // Recorded before notes were kept: the recap is all there is, and is called what it is.
        record.notes = nil
        #expect(MeetingDigest.notesCaption(record, finished: true, now: now) == "Notes as recorded")
        record.summaryUpdatedAt = nil
        #expect(MeetingDigest.notesCaption(record, finished: true, now: now) == nil)
    }

    @Test("the fixture's notes cover its cards, topic by topic, with the lists merged")
    @MainActor
    func fixtureNotes() throws {
        let record = MeetingFixtures.liveEnglish().record
        let notes = try #require(record.notes)
        #expect(notes.topics.first?.from == record.cards.first?.from)
        #expect(notes.topics.last?.to == record.cards.last?.to)
        for (a, b) in zip(notes.topics, notes.topics.dropFirst()) { #expect(a.to == b.from) }
        #expect(notes.topics.allSatisfy { !$0.points.isEmpty && $0.points.count <= MeetingNotesWriter.topicPoints })
        // The trial migration is on two cards — offered on one, asked for on the other: one line,
        // holding both.
        let trial = notes.followUps.filter { $0.text.hasPrefix("Run a trial") }
        #expect(trial.map(\.by?.side) == [.others])
        #expect(trial.map(\.askedBy?.side) == [.others])
        #expect(notes.followUps.count < record.cards.flatMap(\.actions).count)
    }

    // MARK: - Formatting

    @Test("first sentence of a summary")
    func firstSentence() {
        #expect(MeetingDigest.firstSentence("One thing happened. Then another.") == "One thing happened.")
        #expect(MeetingDigest.firstSentence("  No terminator here  ") == "No terminator here")
        #expect(MeetingDigest.firstSentence("") == "")
        #expect(MeetingDigest.firstSentence("Uji coba berjalan. Gelombang diundur.") == "Uji coba berjalan.")
    }

    @Test("clocks are mm:ss with minutes unbounded")
    func clock() {
        #expect(MeetingDigest.clock(0) == "00:00")
        #expect(MeetingDigest.clock(842) == "14:02")
        #expect(MeetingDigest.clock(4_000) == "66:40")
        #expect(MeetingDigest.clock(-5) == "00:00")
    }

    @Test("updated-ago reads 'just now' for ten seconds, then minutes and seconds")
    func updatedAgo() {
        let now = Date()
        #expect(MeetingDigest.updatedAgo(nil, now: now) == nil)
        #expect(MeetingDigest.updatedAgo(now.addingTimeInterval(-4), now: now) == "Updated just now")
        #expect(MeetingDigest.updatedAgo(now.addingTimeInterval(-82), now: now) == "Updated 1:22 ago")
    }

    @Test("the fixtures use placeholder names only")
    @MainActor
    func placeholderNames() {
        let text = (MeetingFixtures.englishLines + MeetingFixtures.indonesianLines).map(\.text).joined(separator: " ")
            + MeetingFixtures.englishOverview
        #expect(text.contains("Northwind"))
        #expect(text.contains("Budi Santoso"))
    }

    // MARK: - Proof sheets

    /// Rasterises every meeting surface in both appearances. Off by default: it writes files and
    /// needs a window server.
    ///
    /// `EDICT_RENDER_MEETINGBOARD=1 EDICT_RENDER_DIR=<dir> swift test --filter renderMeetingSheets`
    @Test("Meeting proof sheets render",
          .enabled(if: ProcessInfo.processInfo.environment["EDICT_RENDER_MEETINGBOARD"] == "1"))
    @MainActor
    func renderMeetingSheets() throws {
        let directory = URL(
            fileURLWithPath: ProcessInfo.processInfo.environment["EDICT_RENDER_DIR"]
                ?? NSTemporaryDirectory(),
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let sheets = MeetingFixtures.renderSheets()
        #expect(!sheets.isEmpty)

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            guard let nsAppearance = NSAppearance(named: appearance) else { continue }
            for sheet in sheets {
                // The tokens resolve through `NSColor(name:dynamicProvider:)`, which reads the
                // current drawing appearance rather than SwiftUI's `colorScheme`, so both are set.
                var image: NSImage?
                nsAppearance.performAsCurrentDrawingAppearance {
                    let renderer = ImageRenderer(
                        content: sheet.view.environment(\.colorScheme, name == "dark" ? .dark : .light)
                    )
                    renderer.scale = 2
                    image = renderer.nsImage
                }
                guard let image,
                      let tiff = image.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:])
                else {
                    Issue.record("could not rasterise \(sheet.id) \(name)")
                    continue
                }
                try png.write(to: directory.appendingPathComponent("\(sheet.id)-\(name).png"))
            }
        }
    }
}
