import AppKit
import Foundation
import SwiftUI
import Testing
@testable import EdictKit

/// The meeting board's arithmetic, and its proof sheets.
@Suite("Meeting board")
struct MeetingBoardTests {

    // MARK: - Aggregation

    @Test("decisions are aggregated oldest first, each exact text once")
    func decisionsDeduplicate() {
        let cards = [
            MeetingCard(from: 120, to: 240, decisions: ["B", "A"]),
            MeetingCard(from: 0, to: 120, decisions: ["A"]),
            MeetingCard(from: 240, to: 360, decisions: ["a", "B"]),
        ]
        // Card order is by time, not by array position; "a" is not "A" — exact text only.
        #expect(MeetingDigest.decisions(cards) == ["A", "B", "a"])
    }

    @Test("a repeated to-do is listed once and keeps an owner named later")
    func actionsDeduplicateAndKeepOwner() {
        let cards = [
            MeetingCard(from: 0, to: 60, actions: [MeetingAction(text: "Send the quote")]),
            MeetingCard(from: 60, to: 120, actions: [
                MeetingAction(text: "Send the quote", owner: "Budi Santoso"),
                MeetingAction(text: "Book the room"),
            ]),
            MeetingCard(from: 120, to: 180, actions: [MeetingAction(text: "Send the quote", owner: "Someone else")]),
        ]
        let actions = MeetingDigest.actions(cards)
        #expect(actions.map(\.text) == ["Send the quote", "Book the room"])
        // The first owner named wins; a later, different one does not overwrite it.
        #expect(actions[0].owner == "Budi Santoso")
        #expect(actions[1].owner == nil)
    }

    @Test("the fixture's five cards aggregate to their distinct decisions and to-dos")
    @MainActor
    func fixtureAggregate() {
        let cards = MeetingFixtures.liveEnglish().record.cards
        let decisions = MeetingDigest.decisions(cards)
        let actions = MeetingDigest.actions(cards)
        #expect(decisions.count == Set(cards.flatMap(\.decisions)).count)
        #expect(actions.count == Set(cards.flatMap(\.actions).map(\.text)).count)
        #expect(actions.first { $0.text.hasPrefix("Run a trial") }?.owner == "Contoso team")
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
            + MeetingFixtures.englishSummary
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
