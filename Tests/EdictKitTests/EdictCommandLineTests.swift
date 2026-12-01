import Foundation
import Testing
@testable import EdictKit

@Suite("The edict command and the history reader")
struct EdictCommandLineTests {

    private let utc = TimeZone(identifier: "UTC")!

    /// A support folder with three transcripts and one meeting, written the way the app writes them.
    private func makeStore() throws -> (directory: URL, transcripts: [Transcript], meeting: MeetingRecord) {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("edict-cli-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        func transcript(_ text: String, at seconds: TimeInterval, raw: String? = nil, imported: String? = nil, app: String? = nil) -> Transcript {
            var t = Transcript(
                rawText: raw ?? text, text: text, corrections: [], audioDuration: 3, transcribeDuration: 0.2,
                localeIdentifier: "en-US", engine: "apple.dictationtranscriber", injection: .paste,
                source: imported.map { .imported(filename: $0) } ?? .dictated
            )
            t.createdAt = Date(timeIntervalSince1970: 1_796_047_500 + seconds)   // 2026-11-30 14:05 UTC
            t.targetAppName = app
            return t
        }
        var cleaned = transcript("so um send the quote to Northwind", at: 120, app: "Slack")
        cleaned.refinement = RefinementRecord(action: .cleanUp, text: "Send the quote to Northwind.")
        let transcripts = [
            transcript("Contoso wants the pilot extended.", at: 0, raw: "contoso wants the pilot extended", app: "Mail"),
            transcript("A long recording about the Surabaya rollout.", at: 60, imported: "rollout.m4a"),
            cleaned,
        ]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(transcripts).write(to: AppPaths.historyFile(in: directory))

        var meeting = MeetingRecord(
            title: "Contoso weekly", app: .zoom, startedAt: Date(timeIntervalSince1970: 1_796_047_500),
            endedAt: Date(timeIntervalSince1970: 1_796_047_500 + 600), localeIdentifier: "en-US",
            lines: [MeetingLine(speaker: .me, start: 5, end: 9, text: "Morning, everyone.")]
        )
        meeting.id = try #require(UUID(uuidString: "3F2A9C1B-0000-4000-8000-000000000000"))
        let folder = directory.appendingPathComponent("meetings/\(MeetingStore.folderName(for: meeting, timeZone: utc))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try MeetingStore.makeEncoder().encode(meeting).write(to: folder.appendingPathComponent(MeetingStore.recordFileName))
        return (directory, transcripts, meeting)
    }

    private func run(_ arguments: [String], in directory: URL) -> (status: Int32, out: String, err: String) {
        var out = "", err = ""
        let status = EdictCommandLine.run(arguments, directory: directory, timeZone: utc, out: { out += $0 }, err: { err += $0 })
        return (status, out, err)
    }

    @Test("last prints the newest dictation as it was inserted, and skips files unless asked")
    func last() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        #expect(run(["last"], in: store.directory).out == "Send the quote to Northwind.\n")
        // With the dictation gone from consideration, --imports still finds the newest of all.
        #expect(run(["last", "--imports"], in: store.directory).out == "Send the quote to Northwind.\n")
        #expect(HistoryReader.last(in: Array(store.transcripts.prefix(2)), dictatedOnly: true)?.text == "Contoso wants the pilot extended.")
        #expect(HistoryReader.last(in: Array(store.transcripts.prefix(2)), dictatedOnly: false)?.isImported == true)
    }

    @Test("list is newest first, one line each, with the id, time, language and where it went")
    func list() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let result = run(["list", "-n", "2"], in: store.directory)
        let lines = result.out.split(separator: "\n").map(String.init)
        #expect(result.status == 0)
        #expect(lines.count == 2)
        #expect(lines[0].hasSuffix("2026-11-30 14:07  en-US  Slack  Send the quote to Northwind."))
        #expect(lines[1].contains("rollout.m4a"))
        #expect(lines[0].hasPrefix(String(store.transcripts[2].id.uuidString.lowercased().prefix(8))))
    }

    @Test("search needs every word, ignores case, and looks at what was heard and the file name")
    func search() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        #expect(run(["search", "PILOT", "contoso"], in: store.directory).out.contains("Contoso wants the pilot extended."))
        #expect(run(["search", "rollout.m4a"], in: store.directory).out.contains("Surabaya"))
        // "um" is only in what was heard, not in what was inserted.
        #expect(run(["search", "um", "quote"], in: store.directory).status == 0)
        let none = run(["search", "pilot", "Surabaya"], in: store.directory)
        #expect(none.status == 1)
        #expect(none.out.isEmpty)
    }

    @Test("show takes the start of an id, and says when it matches nothing or too much")
    func show() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let id = store.transcripts[0].id.uuidString.lowercased()
        #expect(run(["show", String(id.prefix(8))], in: store.directory).out == "Contoso wants the pilot extended.\n")
        #expect(run(["show", "zzzz"], in: store.directory).status == 1)
        #expect(run(["show"], in: store.directory).status == 2)
    }

    @Test("--json carries the text as inserted and, where they differ, as heard")
    func json() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let data = Data(run(["list", "--json"], in: store.directory).out.utf8)
        let entries = try #require(JSONSerialization.jsonObject(with: data) as? [[String: String]])
        #expect(entries.count == 3)
        #expect(entries[0]["text"] == "Send the quote to Northwind.")
        #expect(entries[0]["app"] == "Slack")
        #expect(entries[1]["filename"] == "rollout.m4a")
        #expect(entries[2]["asHeard"] == "contoso wants the pilot extended")
    }

    @Test("meetings lists them, and meeting prints one as Markdown")
    func meetings() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        #expect(run(["meetings"], in: store.directory).out == "3f2a9c1b  2026-11-30 14:05  10 min  Contoso weekly\n")
        let markdown = run(["meeting", "3f2a"], in: store.directory)
        #expect(markdown.status == 0)
        #expect(markdown.out.hasPrefix("# Contoso weekly\n"))
        #expect(markdown.out.contains("[00:05] You: Morning, everyone."))
        #expect(run(["meeting", "ffff"], in: store.directory).status == 1)
    }

    @Test("Nothing is written, and nothing is created where there is no store")
    func readOnly() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let before = try Data(contentsOf: AppPaths.historyFile(in: store.directory))
        for arguments in [["last"], ["list"], ["search", "pilot"], ["meetings"], ["meeting", "3f2a"]] {
            _ = run(arguments, in: store.directory)
        }
        #expect(try Data(contentsOf: AppPaths.historyFile(in: store.directory)) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory.path).sorted() == ["history.json", "meetings"])

        let missing = store.directory.appendingPathComponent("not-there", isDirectory: true)
        #expect(run(["last"], in: missing).status == 1)
        #expect(run(["meetings"], in: missing).status == 1)
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }

    @Test("A history file that cannot be read is an error, never an empty answer")
    func unreadable() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        try Data("{ not json".utf8).write(to: AppPaths.historyFile(in: store.directory))
        let result = run(["last"], in: store.directory)
        #expect(result.status == 2)
        #expect(result.err.contains("could not be read"))
        #expect(try String(contentsOf: AppPaths.historyFile(in: store.directory), encoding: .utf8) == "{ not json")
    }

    @Test("Mistakes in the arguments are named")
    func arguments() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        #expect(run([], in: store.directory).out == EdictCommandLine.usage)
        #expect(run(["help"], in: store.directory).status == 0)
        #expect(run(["frobnicate"], in: store.directory).status == 2)
        #expect(run(["list", "-n", "zero"], in: store.directory).err.contains("needs a number"))
        #expect(run(["list", "--wat"], in: store.directory).err.contains("unknown option --wat"))
        #expect(run(["search"], in: store.directory).status == 2)
    }
}
