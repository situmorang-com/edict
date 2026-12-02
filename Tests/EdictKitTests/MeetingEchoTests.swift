import Foundation
import Testing
@testable import EdictKit

@Suite("Meeting echo — the microphone hearing the call")
struct MeetingEchoTests {

    private func me(_ start: Double, _ end: Double, _ text: String) -> MeetingLine {
        MeetingLine(speaker: .me, start: start, end: end, text: text)
    }
    private func them(_ start: Double, _ end: Double, _ text: String) -> MeetingLine {
        MeetingLine(speaker: .others, start: start, end: end, text: text)
    }

    @Test("A microphone line that repeats the call at the same moment is echo")
    func repeated() {
        let call = them(6, 11, "So next year it will be Budi and Sari, and we take him under Contoso together.")
        let mic = me(5.9, 11, "So, next year it will be Budi and Sari and we take him under contoso together")
        #expect(MeetingEcho.isEcho(mic, in: [call]))
    }

    @Test("Words the room garbled still count: most of the line is the call's")
    func misheard() {
        let call = them(20, 26, "Overall, Asia, modern work, questions and then Northwind.")
        let mic = me(20, 26, "Overall azure modern work questions and then north wind")
        #expect(MeetingEcho.covered(MeetingEcho.words(mic.text), by: MeetingEcho.words(call.text)) >= 0.6)
        #expect(MeetingEcho.isEcho(mic, in: [call]))
    }

    @Test("What the user said themselves is kept")
    func own() {
        let call = them(6, 11, "So next year it will be Budi and Sari.")
        #expect(!MeetingEcho.isEcho(me(7, 9, "Can you share the slides first?"), in: [call]))
    }

    @Test("A reply that repeats the words, said after the other line ended, is kept")
    func reply() {
        let call = them(10, 12, "So, Thursday then?")
        #expect(!MeetingEcho.isEcho(me(13, 14, "Thursday then."), in: [call]))
        // The same words while the call is still saying them are the speakers.
        #expect(MeetingEcho.isEcho(me(10.1, 12, "So Thursday then"), in: [call]))
    }

    @Test("One microphone line can be two call lines run together")
    func merged() {
        let lines = [them(20, 22, "Okay, so we just, like this."), them(22.5, 26, "Overall, Asia, modern work.")]
        #expect(MeetingEcho.isEcho(me(20, 26, "Okay so we just like this overall Asia modern work"), in: lines))
    }

    @Test("A call line is never echo, and a line with no words is not judged")
    func neverTheCall() {
        let call = them(1, 2, "Okay.")
        #expect(!MeetingEcho.isEcho(them(1, 2, "Okay."), in: [call]))
        #expect(!MeetingEcho.isEcho(me(1, 2, "."), in: [call]))
    }

    @Test("A call line that arrives second shows the microphone line kept before it to be echo")
    func revealed() {
        let echoed = me(3, 5, "That's why I still do it.")
        let mine = me(3.5, 5, "Wait, which customer?")
        let earlier = me(0, 1, "Morning.")
        let call = them(3, 5, "That's why I still do it.")
        let found = MeetingEcho.echoes(revealedBy: call, in: [earlier, echoed, mine])
        #expect(found == [echoed.id])
        #expect(MeetingEcho.echoes(revealedBy: echoed, in: [call]).isEmpty)
    }

    @Test("The line still forming is hidden while it only repeats the call")
    func volatile() {
        let lines = [them(100, 104, "Okay, so we just, like this.")]
        #expect(MeetingEcho.isEcho(volatile: "okay so we just like this overall", lines: lines,
                                   callVolatile: "Overall, Asia", now: 106))
        #expect(!MeetingEcho.isEcho(volatile: "can I ask something", lines: lines, callVolatile: "Overall", now: 106))
        // Too long ago to be the room.
        #expect(!MeetingEcho.isEcho(volatile: "okay so we just like this", lines: lines, callVolatile: "", now: 200))
        #expect(!MeetingEcho.isEcho(volatile: "", lines: lines, callVolatile: "", now: 106))
    }

    @Test("Words lose their punctuation and case, and keep their apostrophes")
    func words() {
        #expect(MeetingEcho.words("That\u{2019}s why — MCI, still!") == ["that's", "why", "mci", "still"])
        #expect(MeetingEcho.words("  ...  ").isEmpty)
        #expect(MeetingEcho.covered(["a", "b", "c", "d"], by: ["a", "x", "c", "d"]) == 0.75)
        #expect(MeetingEcho.covered([], by: ["a"]) == 0)
        #expect(MeetingEcho.covered(["b", "a"], by: ["a", "b"]) == 0.5)
    }

    @Test("A lone full stop is not a line")
    func empty() {
        #expect(MeetingEcho.isEmpty("."))
        #expect(MeetingEcho.isEmpty(" … "))
        #expect(!MeetingEcho.isEmpty("Ok."))
        #expect(!MeetingEcho.isEmpty("42"))
    }
}

/// Runs the guard over a real meeting file and prints counts, never words:
///
///     EDICT_ECHO_MEETING=<meeting.json> swift test --filter MeetingEchoCorpus
@Suite("Meeting echo — a real meeting",
       .enabled(if: ProcessInfo.processInfo.environment["EDICT_ECHO_MEETING"] != nil))
struct MeetingEchoCorpusTests {

    @Test("Counts of microphone lines the guard would drop")
    func counts() throws {
        let path = try #require(ProcessInfo.processInfo.environment["EDICT_ECHO_MEETING"])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let record = try decoder.decode(MeetingRecord.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let mic = record.lines.filter { $0.speaker == .me }
        let call = record.lines.filter { $0.speaker == .others }
        let empty = mic.filter { MeetingEcho.isEmpty($0.text) }.count
        let echo = mic.filter { MeetingEcho.isEcho($0, in: record.lines) }
        let kept = mic.count - empty - echo.count
        let shares = mic.filter { !MeetingEcho.isEmpty($0.text) }.map { line -> Double in
            let around = call.filter { $0.start - MeetingEcho.leadPad <= line.end && $0.end + MeetingEcho.tailPad >= line.start }
            return MeetingEcho.covered(MeetingEcho.words(line.text), by: around.flatMap { MeetingEcho.words($0.text) })
        }
        let echoShares = shares.filter { $0 >= MeetingEcho.coverage }
        let keptShares = shares.filter { $0 < MeetingEcho.coverage }
        print("ECHO call lines \(call.count), microphone lines \(mic.count): echo \(echo.count), empty \(empty), kept \(kept)")
        print("ECHO coverage of echo lines min \(echoShares.min() ?? -1) max \(echoShares.max() ?? -1); of kept lines min \(keptShares.min() ?? -1) max \(keptShares.max() ?? -1)")
        print("ECHO words in echo lines \(echo.reduce(0) { $0 + $1.wordCount }), in kept lines \(mic.filter { l in !echo.contains(where: { $0.id == l.id }) }.reduce(0) { $0 + $1.wordCount })")
    }
}
