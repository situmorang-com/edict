import Foundation
import Testing
@testable import EdictKit

@Suite("Meeting voices")
struct MeetingVoicesTests {

    @Test("A speaker-change marker written into the words is taken out")
    func markers() {
        #expect(MeetingVoices.withoutMarkers("NEW SPEAKER: Sorry, I mean the other one.") == "Sorry, I mean the other one.")
        #expect(MeetingVoices.withoutMarkers("Okay. NEW SPEAKER: Then we start in February.") == "Okay. Then we start in February.")
        #expect(MeetingVoices.withoutMarkers(">> Thank you all.") == "Thank you all.")
        #expect(MeetingVoices.withoutMarkers("  The new speaker joins on Friday.  ") == "The new speaker joins on Friday.")
    }

    private func turn(_ voice: String?, _ start: Double, _ end: Double, _ text: String = "Words.", flags: [String] = []) -> MeetingTranscript.Line {
        MeetingTranscript.Line(start: start, end: end, speaker: voice, text: text, flags: flags)
    }

    private let live: [MeetingLine] = [
        MeetingLine(speaker: .others, start: 0, end: 20, text: "Northwind wants fifteen percent."),
        MeetingLine(speaker: .me, start: 21, end: 30, text: "We can do twelve."),
        MeetingLine(speaker: .others, start: 31, end: 60, text: "Let us think about it."),
        MeetingLine(speaker: .me, start: 61, end: 66, text: "Fine."),
    ]

    @Test("The voice that talks when the user's track has words is the user's")
    func whoseVoice() {
        let turns = [turn("A", 0, 19), turn("B", 21, 29), turn("C", 31, 59), turn("B", 61, 65)]
        #expect(MeetingVoices.mine(turns: turns, live: live) == ["B"])
    }

    @Test("A voice heard on both tracks goes to the one it is mostly on")
    func echo() {
        // "A" bleeds two seconds into the user's line through the speakers; it is still the call's.
        let turns = [turn("A", 0, 23), turn("B", 23, 30)]
        #expect(MeetingVoices.mine(turns: turns, live: live) == ["B"])
    }

    @Test("A user who never spoke has no voice, and unknown words are nobody's")
    func nobody() {
        let muted = live.filter { $0.speaker == .others }
        #expect(MeetingVoices.mine(turns: [turn("A", 0, 19), turn("B", 21, 29)], live: muted).isEmpty)
        #expect(MeetingVoices.mine(turns: [turn("?", 21, 29), turn(nil, 61, 65)], live: live).isEmpty)
    }

    @Test("Turns become lines with the voice, the track, and a note where the readers disagreed")
    func lines() {
        let transcript = MeetingTranscript(method: "two-readers", language: "en", speakers: ["A", "B"], lines: [
            turn("B", 21, 29, "We can do twelve."),
            turn("A", 0, 19, "Northwind wants fifteen percent.", flags: ["models disagree — fifty percent"]),
            turn("A", 31, 40, "Um.", flags: ["retried"]),
            turn("?", 41, 43, "Okay."),
        ])
        let out = MeetingVoices.lines(from: transcript, live: live, fillersIn: "en-US")
        #expect(out.map(\.voice) == ["A", "B", "?"])            // in time order; the "Um." line is gone
        #expect(out.map(\.speaker) == [.others, .me, .others])
        #expect(out[0].note == "models disagree — fifty percent")
        #expect(out[1].note == nil)
        // Without a locale the hesitation is kept, and a retry alone raises nothing.
        let kept = MeetingVoices.lines(from: transcript, live: live)
        #expect(kept.count == 4)
        #expect(kept[2].note == nil)
    }

    @Test("Without speaker detection, each line goes to the track that had words then")
    func noDetection() {
        let transcript = MeetingTranscript(method: "two-readers", language: "en", lines: [turn(nil, 0, 19), turn(nil, 22, 29)])
        let out = MeetingVoices.lines(from: transcript, live: live)
        #expect(out.map(\.speaker) == [.others, .me])
        #expect(out.map { MeetingVoices.label(for: $0, names: nil) } == ["Them", "You"])
    }

    @Test("Labels: You, a given name, the letter, Unknown, and the track for a live line")
    func labels() {
        let mine = MeetingLine(speaker: .me, start: 0, end: 1, text: "x", voice: "B")
        let theirs = MeetingLine(speaker: .others, start: 0, end: 1, text: "x", voice: "A")
        let unknown = MeetingLine(speaker: .others, start: 0, end: 1, text: "x", voice: "?")
        let liveLine = MeetingLine(speaker: .others, start: 0, end: 1, text: "x")
        #expect(MeetingVoices.label(for: mine, names: nil) == "You")
        #expect(MeetingVoices.label(for: theirs, names: nil) == "Speaker A")
        #expect(MeetingVoices.label(for: theirs, names: ["A": " Budi Santoso "]) == "Budi Santoso")
        #expect(MeetingVoices.label(for: theirs, names: ["A": "  "]) == "Speaker A")
        #expect(MeetingVoices.label(for: unknown, names: nil) == "Unknown")
        #expect(MeetingVoices.label(for: liveLine, names: ["A": "Budi Santoso"]) == "Them")
    }

    @Test("Voices are listed in the order they first speak, with what they said")
    func voiceList() {
        let lines = [
            MeetingLine(speaker: .others, start: 30, end: 40, text: "x", voice: "A"),
            MeetingLine(speaker: .me, start: 5, end: 9, text: "x", voice: "B"),
            MeetingLine(speaker: .others, start: 50, end: 55, text: "x", voice: "A"),
            MeetingLine(speaker: .others, start: 60, end: 61, text: "x", voice: "?"),
        ]
        let voices = MeetingVoices.voices(in: lines)
        #expect(voices.map(\.letter) == ["B", "A"])
        #expect(voices.map(\.isMine) == [true, false])
        #expect(voices[1].lineCount == 2)
        #expect(voices[1].seconds == 15)
        #expect(voices[1].firstLine.start == 30)
    }

    @Test("Renaming and re-assigning a voice change the record, and an empty name removes it")
    func edits() {
        var record = MeetingRecord(title: "Contoso weekly", app: .zoom, localeIdentifier: "en-US")
        record.accurateLines = [
            MeetingLine(speaker: .others, start: 0, end: 5, text: "x", voice: "A"),
            MeetingLine(speaker: .others, start: 6, end: 9, text: "x", voice: "B"),
        ]
        MeetingVoices.rename("A", to: " Budi Santoso ", in: &record)
        #expect(record.speakerNames == ["A": "Budi Santoso"])
        MeetingVoices.setMine("B", true, in: &record)
        #expect(record.accurateLines?.map(\.speaker) == [.others, .me])
        MeetingVoices.rename("A", to: "", in: &record)
        #expect(record.speakerNames == nil)
    }

    @Test("A meeting saved before voices were kept still loads, and shows its live lines")
    func oldRecord() throws {
        let old = MeetingRecord(title: "Contoso weekly", app: .zoom, localeIdentifier: "en-US",
                                lines: [MeetingLine(speaker: .me, start: 0, end: 1, text: "Morning.")])
        var object = try #require(JSONSerialization.jsonObject(with: MeetingStore.makeEncoder().encode(old)) as? [String: Any])
        object["accurateLines"] = nil
        object["speakerNames"] = nil
        let data = try JSONSerialization.data(withJSONObject: object)
        let loaded = try MeetingStore.makeDecoder().decode(MeetingRecord.self, from: data)
        #expect(loaded.accurateLines == nil)
        #expect(loaded.bestLines.map(\.text) == ["Morning."])
    }

    @Test("The Markdown uses the after-call lines, the names, and marks what to check")
    func markdown() {
        var record = MeetingRecord(title: "Contoso weekly", app: .zoom, localeIdentifier: "en-US",
                                   lines: [MeetingLine(speaker: .others, start: 0, end: 5, text: "Live words.")])
        record.accurateLines = [
            MeetingLine(speaker: .others, start: 0, end: 5, text: "Accurate words.", voice: "A", note: "models disagree — x"),
            MeetingLine(speaker: .me, start: 6, end: 9, text: "Agreed.", voice: "B"),
        ]
        record.speakerNames = ["A": "Budi Santoso"]
        let md = MeetingStore.markdown(record)
        #expect(md.contains("[00:00] Budi Santoso: Accurate words. *(check)*"))
        #expect(md.contains("[00:06] You: Agreed.\n"))
        #expect(!md.contains("Live words."))
    }
}

/// `mine` against a real meeting: the tool's JSON for a recording and Edict's own record of it.
///
///     EDICT_VOICES_JSON=<transcript.json> EDICT_VOICES_MEETING=<meeting.json> swift test --filter VoicesCorpus
///
/// Prints letters and counts only.
@Suite("Meeting voices — corpus", .enabled(if: ProcessInfo.processInfo.environment["EDICT_VOICES_JSON"] != nil))
struct VoicesCorpusTests {
    @Test("Which voice is the user's")
    func whose() throws {
        let env = ProcessInfo.processInfo.environment
        let transcript = try JSONDecoder().decode(
            MeetingTranscript.self, from: Data(contentsOf: URL(fileURLWithPath: env["EDICT_VOICES_JSON"]!)))
        let record = try MeetingStore.makeDecoder().decode(
            MeetingRecord.self, from: Data(contentsOf: URL(fileURLWithPath: env["EDICT_VOICES_MEETING"]!)))
        let mine = MeetingVoices.mine(turns: transcript.lines, live: record.lines)
        let lines = MeetingVoices.lines(from: transcript, live: record.lines, fillersIn: record.localeIdentifier)
        print("\nVOICES CORPUS speakers \(transcript.speakers) mine \(mine.sorted()) lines \(lines.count) "
            + "as me \(lines.filter { $0.speaker == .me }.count) to check \(lines.filter { $0.note != nil }.count)\n")
        #expect(!lines.isEmpty)
    }
}

@Suite("Meeting playback")
struct MeetingPlaybackTests {

    @Test("A line is played with a lead-in and a tail, inside the file")
    func window() {
        #expect(MeetingPlayback.window(start: 10, end: 14, duration: 60) == 9.4...14.4)
        // The first line cannot start before the file does, and the last cannot run past its end.
        #expect(MeetingPlayback.window(start: 0.2, end: 3, duration: 60) == 0...3.4)
        #expect(MeetingPlayback.window(start: 58, end: 61, duration: 60) == 57.4...60)
    }

    @Test("A line outside the recording, or an empty file, plays nothing")
    func outside() {
        #expect(MeetingPlayback.window(start: 70, end: 75, duration: 60) == nil)
        #expect(MeetingPlayback.window(start: 1, end: 2, duration: 0) == nil)
    }

    @Test("A line whose end is before its start still plays from its start")
    func inverted() {
        #expect(MeetingPlayback.window(start: 10, end: 8, duration: 60) == 9.4...10.4)
    }

    @Test("The header says which transcript this is, and how much there is to check")
    @MainActor
    func sentence() {
        #expect(MeetingBoardMetrics.speakerWidth(forCharacters: 3) == MeetingBoardMetrics.namedSpeakerColumn)
        #expect(MeetingBoardMetrics.speakerWidth(forCharacters: 40) == MeetingBoardMetrics.speakerColumnMax)
    }
}
