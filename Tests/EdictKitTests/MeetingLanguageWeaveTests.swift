import Foundation
import Testing
@testable import EdictKit

@Suite("Meeting language — each stretch kept in the language it was spoken in")
struct MeetingLanguageWeaveTests {

    // What each model writes for each language, in kind: its own language as speech, the other as
    // a few stray words (RECON, "The language of a meeting").
    private static let english = "We have already discussed the schedule with their finance team, but there is no decision for next month."
    private static let englishReadAsIndonesian = "Skedul finans tim, nekst man."
    private static let indonesian = "Kami sudah membahas jadwal itu dengan tim keuangan, tetapi belum ada keputusan untuk bulan depan."
    private static let indonesianReadAsEnglish = "Come is a jet wall tea, cup two sun bull."

    /// A stretch of speech in one language as both readings wrote it down: a line every five
    /// seconds from each. `false` marks the first reading (English), `true` the second.
    private func speech(
        _ language: String, from: Double, to: Double, speaker: MeetingSpeaker = .others,
        text: String? = nil
    ) -> [(line: MeetingLine, second: Bool)] {
        var out: [(MeetingLine, Bool)] = []
        for start in stride(from: from, to: to, by: 5) {
            let isEnglish = language == "en"
            out.append((MeetingLine(speaker: speaker, start: start, end: start + 4, text: text ?? (isEnglish ? Self.english : Self.indonesianReadAsEnglish)), false))
            out.append((MeetingLine(speaker: speaker, start: start, end: start + 4, text: text ?? (isEnglish ? Self.englishReadAsIndonesian : Self.indonesian)), true))
        }
        return out
    }

    /// A transcript as the controller keeps one: drops out, keeps in.
    private struct Transcript {
        var lines: [UUID: MeetingLine] = [:]
        var droppedAfterSettling = 0

        mutating func apply(_ change: MeetingLanguageWeave.Change, settled: TimeInterval) {
            for id in change.drop {
                if let line = lines[id], line.end <= settled, !change.keep.contains(where: { $0.id == id }) { droppedAfterSettling += 1 }
                lines[id] = nil
            }
            for line in change.keep { lines[line.id] = line }
        }

        var ordered: [MeetingLine] { lines.values.sorted { $0.start < $1.start } }
    }

    private func run(
        _ fed: [(line: MeetingLine, second: Bool)], readTwice: Set<MeetingSpeaker> = [.others]
    ) -> (transcript: Transcript, weave: MeetingLanguageWeave) {
        var weave = MeetingLanguageWeave(first: "en-US", second: "id-ID", readTwice: readTwice)
        var transcript = Transcript()
        for (line, second) in fed.sorted(by: { $0.line.end < $1.line.end }) {
            let before = weave.settledThrough
            transcript.apply(weave.add(line, second: second), settled: before)
        }
        transcript.apply(weave.finish(), settled: weave.settledThrough == .infinity ? 0 : weave.settledThrough)
        return (transcript, weave)
    }

    @Test("One odd bin does not change the language, and a change that lasts does")
    func path() {
        let cost = MeetingLanguageWeave.switchCost
        // English throughout, with one bin where the other reading found more.
        let odd: [[Double]] = [[12, 0], [10, 0], [2, 2 + cost], [11, 0], [9, 1]]
        #expect(MeetingLanguageWeave.path(through: odd, from: false) == [false, false, false, false, false])
        // English, then Indonesian for good.
        let moved: [[Double]] = [[12, 0], [10, 1], [3, 14], [4, 12], [2, 15]]
        #expect(MeetingLanguageWeave.path(through: moved, from: false) == [false, false, true, true, true])
        // Nothing said: it stays where it was.
        #expect(MeetingLanguageWeave.path(through: [[0, 0], [0, 0]], from: true) == [true, true])
        #expect(MeetingLanguageWeave.path(through: [], from: false).isEmpty)
    }

    @Test("A meeting that moves from English to Indonesian and back is kept in both")
    func mixed() {
        let fed = speech("en", from: 0, to: 120) + speech("id", from: 120, to: 300) + speech("en", from: 300, to: 420)
        let (transcript, weave) = run(fed)
        let kept = transcript.ordered
        // Away from the two changes every line is the right reading, and none is missing.
        func language(at time: Double) -> String { time < 120 || time >= 300 ? "en-US" : "id-ID" }
        let clear = kept.filter { line in [120.0, 300].allSatisfy { abs(line.start - $0) > MeetingLanguageWeave.bin } }
        #expect(clear.allSatisfy { $0.language == language(at: $0.start) })
        #expect(clear.filter { $0.language == "id-ID" }.count == 29)
        #expect(clear.filter { $0.language == "en-US" }.count == 41)
        #expect(kept.filter { $0.language == "id-ID" }.allSatisfy { $0.text == Self.indonesian })
        #expect(weave.changes == 2)
        #expect(MeetingLanguageWeave.languages(of: kept, fallback: "en-US") == ["en-US", "id-ID"])
        #expect(MeetingLanguageWeave.label(of: kept, fallback: "en-US") == "English + Indonesian")
        // The Indonesian stretch is what the after-call pass is told to read in Indonesian.
        let stretches = MeetingLanguageWeave.stretches(of: kept, notIn: "en-US")
        #expect(stretches.count == 1)
        #expect(abs((stretches.first?.lowerBound ?? 0) - 120) <= MeetingLanguageWeave.bin + 2)
        #expect(abs((stretches.first?.upperBound ?? 0) - 300) <= MeetingLanguageWeave.bin + 2)
    }

    @Test("A meeting started in the wrong language loses the wrong reading's lines from the first second")
    func startedWrong() {
        var weave = MeetingLanguageWeave(first: "en-US", second: "id-ID", readTwice: [.others])
        var transcript = Transcript()
        var dropped = 0
        for (line, second) in speech("id", from: 0, to: 180).sorted(by: { $0.line.end < $1.line.end }) {
            let change = weave.add(line, second: second)
            dropped += change.drop.count
            transcript.apply(change, settled: weave.settledThrough)
        }
        transcript.apply(weave.finish(), settled: 0)
        // The first line was shown in English until the evidence said otherwise, then taken out.
        #expect(dropped >= 1)
        #expect(transcript.ordered.count == 36)
        #expect(transcript.ordered.allSatisfy { $0.language == "id-ID" && $0.text == Self.indonesian })
        #expect(MeetingLanguageWeave.languages(of: transcript.ordered, fallback: "en-US") == ["id-ID"])
    }

    @Test("A meeting in the language it started in never shows the other reading")
    func keptAsStarted() {
        var weave = MeetingLanguageWeave(first: "en-US", second: "id-ID", readTwice: [.others])
        var changes: [MeetingLanguageWeave.Change] = []
        for (line, second) in speech("en", from: 0, to: 300).sorted(by: { $0.line.end < $1.line.end }) {
            changes.append(weave.add(line, second: second))
        }
        changes.append(weave.finish())
        #expect(changes.allSatisfy { $0.drop.isEmpty })
        #expect(changes.flatMap(\.keep).allSatisfy { $0.language == "en-US" })
        #expect(changes.flatMap(\.keep).count == 60)
        #expect(weave.changes == 0)
    }

    @Test("Lines older than the settled mark are never taken back, and the mark trails the newest speech")
    func settling() {
        var weave = MeetingLanguageWeave(first: "en-US", second: "id-ID", readTwice: [.others])
        var transcript = Transcript()
        let fed = speech("en", from: 0, to: 90) + speech("id", from: 90, to: 240) + speech("en", from: 240, to: 330)
        for (line, second) in fed.sorted(by: { $0.line.end < $1.line.end }) {
            let before = weave.settledThrough
            transcript.apply(weave.add(line, second: second), settled: before)
            #expect(weave.settledThrough <= max(0, line.end - MeetingLanguageWeave.settleAfter))
            #expect(weave.settledThrough >= line.end - MeetingLanguageWeave.settleAfter - MeetingLanguageWeave.bin)
        }
        #expect(transcript.droppedAfterSettling == 0)
        _ = weave.finish()
        #expect(weave.settledThrough == .infinity)
    }

    @Test("A track with one reading passes straight through")
    func oneReading() {
        var weave = MeetingLanguageWeave(first: "en-US", second: "id-ID", readTwice: [.others])
        let mine = MeetingLine(speaker: .me, start: 3, end: 6, text: Self.english)
        #expect(weave.add(mine, second: false).keep.map(\.id) == [mine.id])
        #expect(weave.add(MeetingLine(speaker: .me, start: 3, end: 6, text: Self.englishReadAsIndonesian), second: true).isEmpty)
        #expect(!weave.readingSecond(.me))
    }

    @Test("A side that only answers briefly follows the language it is spoken to in")
    func shortAnswers() {
        // The others talk Indonesian; the user says "Oke." now and then, which is no evidence.
        var fed = speech("id", from: 0, to: 240)
        for start in stride(from: 12.0, to: 240, by: 30) {
            fed.append((MeetingLine(speaker: .me, start: start, end: start + 1, text: "Okay."), false))
            fed.append((MeetingLine(speaker: .me, start: start, end: start + 1, text: "Oke."), true))
        }
        let (transcript, _) = run(fed, readTwice: [.me, .others])
        let mine = transcript.ordered.filter { $0.speaker == .me }
        #expect(mine.count == 8)
        #expect(mine.allSatisfy { $0.text == "Oke." && $0.language == "id-ID" })
    }

    @Test("Two sides each talking their own language are each kept in it")
    func eachSideItsOwn() {
        let fed = speech("en", from: 0, to: 240, speaker: .me) + speech("id", from: 2, to: 240, speaker: .others)
        let (transcript, _) = run(fed, readTwice: [.me, .others])
        let kept = transcript.ordered.filter { $0.start > 30 }
        #expect(kept.filter { $0.speaker == .me }.allSatisfy { $0.language == "en-US" })
        #expect(kept.filter { $0.speaker == .others }.allSatisfy { $0.language == "id-ID" })
    }

    @Test("A final the analyzer revises replaces the line, in either reading")
    func revised() {
        var weave = MeetingLanguageWeave(first: "en-US", second: "id-ID", readTwice: [.others])
        var transcript = Transcript()
        let first = MeetingLine(speaker: .others, start: 0, end: 4, text: "We have already discussed the")
        var again = first
        again.text = Self.english
        transcript.apply(weave.add(first, second: false), settled: 0)
        transcript.apply(weave.add(again, second: false), settled: 0)
        #expect(transcript.ordered.map(\.text) == [Self.english])
    }

    @Test("A language that holds a sliver of the words is not one of the meeting's languages")
    func countedLanguages() {
        var lines = (0..<40).map { MeetingLine(speaker: .others, start: Double($0) * 5, end: Double($0) * 5 + 4, text: Self.english, language: "en-US") }
        lines.append(MeetingLine(speaker: .others, start: 300, end: 304, text: "Oke, terima kasih.", language: "id-ID"))
        #expect(MeetingLanguageWeave.languages(of: lines, fallback: "en-US") == ["en-US"])
        #expect(MeetingLanguageWeave.label(of: lines, fallback: "en-US") == "English")
        // Too short to give the after-call pass a clip of.
        #expect(MeetingLanguageWeave.stretches(of: lines, notIn: "en-US").isEmpty)
        // Lines that name no language are in the record's.
        let old = [MeetingLine(speaker: .me, start: 0, end: 2, text: "Selamat pagi semuanya.")]
        #expect(MeetingLanguageWeave.languages(of: old, fallback: "id-ID") == ["id-ID"])
        #expect(MeetingLanguageWeave.stretches(of: old, notIn: "en-US").isEmpty)
        #expect(MeetingLanguageWeave.language(of: lines, from: 295, to: 310, fallback: "en-US") == "id-ID")
    }

    @Test("The after-call tool is given the other language's stretches, and its turns come back with their language")
    func afterTheCall() throws {
        #expect(MeetingTool.stretchArguments([118...302.5, 400...460], otherLanguage: "id", mainLanguage: "en")
            == ["--other-language", "id", "--other", "118.0-302.5,400.0-460.0"])
        #expect(MeetingTool.stretchArguments([], otherLanguage: "id", mainLanguage: "en").isEmpty)
        #expect(MeetingTool.stretchArguments([1...2], otherLanguage: "en", mainLanguage: "en").isEmpty)
        #expect(MeetingTool.stretchArguments([1...2], otherLanguage: nil, mainLanguage: "en").isEmpty)

        let turns = try JSONDecoder().decode([MeetingTranscript.Line].self, from: Data(#"""
            [{"start": 0, "end": 4, "speaker": "A", "text": "Good morning everyone.", "flags": [], "words": [], "language": "en"},
             {"start": 120, "end": 126, "speaker": "B", "text": "Selamat pagi semuanya.", "flags": [], "words": [], "language": "id"},
             {"start": 130, "end": 133, "speaker": "B", "text": "Terima kasih.", "flags": [], "words": []}]
            """#.utf8))
        #expect(turns.map(\.language) == ["en", "id", nil])

        // Each turn becomes a line in the locale its code stands for; one that names no language
        // is in the record's.
        let read = MeetingTranscript(method: "two-readers", language: "en", lines: turns)
        let lines = MeetingVoices.lines(from: read, live: [], languages: ["en": "en-US", "id": "id-ID"])
        #expect(lines.map(\.language) == ["en-US", "id-ID", nil])
    }

    @Test("A meeting saved before lines carried a language still opens")
    func olderRecords() throws {
        let saved = #"{"id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "speaker": "others", "start": 1, "end": 2, "text": "Selamat pagi."}"#
        let line = try JSONDecoder().decode(MeetingLine.self, from: Data(saved.utf8))
        #expect(line.language == nil)
        let woven = MeetingLine(speaker: .me, start: 0, end: 1, text: "Baik.", language: "id-ID")
        #expect(try JSONDecoder().decode(MeetingLine.self, from: JSONEncoder().encode(woven)).language == "id-ID")
    }
}
