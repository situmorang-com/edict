import AppKit
import AVFoundation
import Foundation
import SwiftUI
import Testing

@testable import EdictKit

// Tests for the Whisper two-reader route (`MeetingMethod.swift` and its branch in `ImportQueue`).
//
// Nothing here runs Whisper. The tool is replaced by a shell script that prints what the real one
// prints and writes the JSON the real one writes, so what is being tested is everything on Edict's
// side of that line: reading the result, labelling speakers, what is said about disputed lines,
// what a failure and a cancel look like, and that a file falls through to Apple's model only when
// the method was never available — not when it broke.
//
// What this cannot prove: that the real `transcribe-meeting` still writes this layout, or that a
// real recording comes back right. Both need the tool and its models on the machine.

// MARK: - Fixtures

/// The tool's `transcript.json` for a two-voice recording. Placeholder names only.
private let twoVoices = """
{
  "version": 1,
  "duration": 30.0,
  "method": "large-v3 + large-v2",
  "language": "en",
  "pieces": 1,
  "seconds": {"base large-v3": 17.6, "base large-v2": 18.9, "speakers": 0.6},
  "two_readers": {"agree": 4, "disagree": 2, "filled": 1, "filled_s": 0.84},
  "invented": 1,
  "speakers": ["A", "B"],
  "coverage": {"speech_seconds": 24.0, "covered_pct": 87.5, "skipped": [[10.0, 13.5], [20.0, 22.0]], "thin": 0},
  "lines": [
    {"start": 0.0, "end": 2.0, "speaker": "?", "text": "Right.", "flags": [],
     "words": [[0.0, 2.0, "Right."]]},
    {"start": 2.0, "end": 6.0, "speaker": "A", "text": "Contoso signed on Monday.", "flags": ["retried"],
     "words": [[2.0, 3.0, "Contoso"], [3.0, 4.0, "signed"], [4.0, 5.0, "on"], [5.0, 6.0, "Monday."]]},
    {"start": 6.5, "end": 9.0, "speaker": "B", "text": "Northwind is next.", "flags": [],
     "words": [[6.5, 7.5, "Northwind"], [7.5, 8.0, "is"], [8.0, 9.0, "next."]]}
  ]
}
"""

/// The same shape as the tool writes when speaker detection did not run and one model read alone.
private let oneVoice = """
{
  "version": 1, "duration": 8.0, "method": "large-v3-turbo", "language": "id", "pieces": 1,
  "seconds": {}, "two_readers": null, "invented": 0, "speakers": [], "coverage": null,
  "lines": [
    {"start": 0.0, "end": 3.0, "speaker": null, "text": "Selamat pagi.", "flags": [],
     "words": [[0.0, 1.5, "Selamat"], [1.5, 3.0, "pagi."]]},
    {"start": 5.0, "end": 8.0, "speaker": null, "text": "Budi Santoso hadir.", "flags": [],
     "words": [[5.0, 6.0, "Budi"], [6.0, 7.0, "Santoso"], [7.0, 8.0, "hadir."]]}
  ]
}
"""

private func decode(_ json: String) throws -> MeetingTranscript {
    try JSONDecoder().decode(MeetingTranscript.self, from: Data(json.utf8))
}

/// A stand-in for `transcribe-meeting`: an executable script in its own temporary folder.
private func fakeTool(_ body: String) throws -> MeetingTool {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("edict-meeting-tool-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let script = folder.appendingPathComponent(MeetingTool.commandName)
    try ("#!/bin/sh\n" + body + "\n").write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    return MeetingTool(executable: script)
}

/// A script that behaves like a successful run: steps on stdout, the JSON in the `--out` folder.
private func succeedingTool(json: String, recordArgumentsAt log: URL? = nil) throws -> MeetingTool {
    try fakeTool("""
        \(log.map { "printf '%s\\n' \"$@\" > '\($0.path)'" } ?? ":")
        echo "[transcribe-meeting] sample.m4a: 0:00:30 long, created unknown"
        echo "[transcribe-meeting] pass 1/3 — base: 1 pieces"
        echo "[transcribe-meeting] reading: large-v3 (1 of 2)"
        echo "[transcribe-meeting] reading: large-v2 (2 of 2)"
        echo "[transcribe-meeting] pass 2/3 — speakers"
        cat > "$3/transcript.json" <<'JSON'
        \(json)
        JSON
        """)
}

private func writeWave(seconds: Double, to url: URL) throws {
    let rate = 16_000.0
    guard let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false
    ) else { throw CocoaError(.fileWriteUnknown) }
    let file = try AVAudioFile(
        forWriting: url,
        settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
        ]
    )
    let frames = AVAudioFrameCount(seconds * rate)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
        throw CocoaError(.fileWriteUnknown)
    }
    buffer.frameLength = frames
    if let channel = buffer.floatChannelData?[0] {
        for frame in 0..<Int(frames) {
            channel[frame] = Float(0.1 * sin(2 * .pi * 440 * Double(frame) / rate))
        }
    }
    try file.write(from: buffer)
}

private enum Fixture {
    /// One real two-second WAV, written once: the queue inspects a file before it offers it to the
    /// method, and a path with nothing behind it is declined before the closure is ever asked.
    static let wave: URL = {
        let url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("edict-meeting-fixture.wav")
        try? writeWave(seconds: 2, to: url)
        return url
    }()
}

private final class Shared<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    func mutate(_ change: (inout Value) -> Void) { lock.withLock { change(&stored) } }
}

// MARK: - Reading the result

@Suite("Whisper method: reading the tool's result")
struct MeetingTranscriptTests {

    @Test("The tool's JSON decodes, words and all")
    func decodes() throws {
        let transcript = try decode(twoVoices)
        #expect(transcript.method == "large-v3 + large-v2")
        #expect(transcript.language == "en")
        #expect(transcript.speakers == ["A", "B"])
        #expect(transcript.twoReaders == .init(agree: 4, disagree: 2, filled: 1))
        #expect(transcript.invented == 1)
        #expect(transcript.lines.count == 3)
        #expect(transcript.lines[1].words.map(\.text) == ["Contoso", "signed", "on", "Monday."])
        #expect(transcript.lines[1].words[0] == .init(start: 2.0, end: 3.0, text: "Contoso"))
        #expect(transcript.coverage?.skippedSeconds == 5.5)
    }

    @Test("Nulls from a run with one model and no speakers decode too")
    func decodesTheSparseShape() throws {
        let transcript = try decode(oneVoice)
        #expect(transcript.twoReaders == nil)
        #expect(transcript.coverage == nil)
        #expect(transcript.speakers.isEmpty)
        #expect(transcript.lines[0].speaker == nil)
    }

    @Test("More than one voice: every turn is labelled, and an undetected one is Unknown")
    func labelsSpeakers() throws {
        let transcript = try decode(twoVoices)
        #expect(transcript.text == """
            Unknown: Right.

            Speaker A: Contoso signed on Monday.

            Speaker B: Northwind is next.
            """)
    }

    @Test("One voice, or none detected: no labels at all")
    func leavesOneVoiceUnlabelled() throws {
        let transcript = try decode(oneVoice)
        #expect(transcript.text == "Selamat pagi.\n\nBudi Santoso hadir.")
        #expect(transcript.text == transcript.plainText)
    }

    @Test("The counted text never includes the labels")
    func plainTextHasNoLabels() throws {
        let transcript = try decode(twoVoices)
        #expect(!transcript.plainText.contains("Speaker"))
        #expect(ImportQueue.wordCount(transcript.plainText) == 8)
    }

    @Test("Segments are one per word, with the tool's times and no confidence")
    func segmentsArePerWord() throws {
        let segments = try decode(twoVoices).segments
        #expect(segments.count == 8)
        #expect(segments[1].text == "Contoso")
        #expect(segments[1].start == 2.0)
        #expect(segments[1].end == 3.0)
        #expect(segments.allSatisfy { $0.confidence == nil })
    }

    @Test("The engine written to history names the models that ran")
    func engineIdentifier() throws {
        #expect(try decode(twoVoices).engineIdentifier == "whisperkit.large-v3+large-v2")
        #expect(try decode(oneVoice).engineIdentifier == "whisperkit.large-v3-turbo")
    }

    @Test("The caution is counts — disputed lines, dropped lines, speech with no text")
    func cautionCounts() throws {
        let caution = try #require(try decode(twoVoices).caution)
        #expect(caution.contains("2 of 6 lines differently"))
        #expect(caution.contains("1 line was left out"))
        #expect(caution.contains("2 stretches of speech, 6 s in all, have no text"))
        // Counts only: nothing the speakers said may be quoted in a row's warning.
        #expect(!caution.contains("Contoso"))
    }

    @Test("A clean run says nothing")
    func cleanRunHasNoCaution() throws {
        #expect(try decode(oneVoice).caution == nil)
    }
}

// MARK: - Finding and running the tool

// Serialized, and the quit test lives here, because `stopAllRuns` stops every run in the process:
// in a suite of its own it ran in parallel with `runsAndReads` and killed that test's tool.
@Suite("Whisper method: finding and running the tool", .serialized)
struct MeetingToolTests {

    @Test("The override names the tool outright, and a wrong override means none")
    func overrideWins() {
        let found = MeetingTool.locate(
            environment: [MeetingTool.overrideVariable: "/somewhere/tool"],
            home: URL(fileURLWithPath: "/Users/nobody"),
            isExecutable: { $0 == "/somewhere/tool" || $0 == "/opt/homebrew/bin/transcribe-meeting" }
        )
        #expect(found?.executable.path == "/somewhere/tool")

        let missing = MeetingTool.locate(
            environment: [MeetingTool.overrideVariable: "/not/there"],
            home: URL(fileURLWithPath: "/Users/nobody"),
            isExecutable: { $0 == "/opt/homebrew/bin/transcribe-meeting" }
        )
        #expect(missing == nil, "a set-but-wrong override must not fall back to the search path")
    }

    @Test("Without an override the user's own bin folder is searched first")
    func searchOrder() {
        let both: Set<String> = [
            "/Users/nobody/.local/bin/transcribe-meeting", "/opt/homebrew/bin/transcribe-meeting",
        ]
        let found = MeetingTool.locate(
            environment: [:], home: URL(fileURLWithPath: "/Users/nobody"), isExecutable: { both.contains($0) }
        )
        #expect(found?.executable.path == "/Users/nobody/.local/bin/transcribe-meeting")
        #expect(MeetingTool.locate(
            environment: [:], home: URL(fileURLWithPath: "/Users/nobody"), isExecutable: { _ in false }
        ) == nil)
    }

    @Test("A locale becomes Whisper's language code")
    func languageCodes() {
        #expect(MeetingTool.languageCode(forLocale: "en-US") == "en")
        #expect(MeetingTool.languageCode(forLocale: "id-ID") == "id")
        #expect(MeetingTool.languageCode(forLocale: "id_ID") == "id")
        #expect(MeetingTool.languageCode(forLocale: "en") == "en")
    }

    @Test("Only step lines become steps — the line naming the file never does")
    func stepsDoNotLeakTheFilename() {
        #expect(MeetingTool.step(fromLine: "[transcribe-meeting] reading: large-v2 (2 of 2)") == "Whisper large-v2 (2 of 2)")
        #expect(MeetingTool.step(fromLine: "[transcribe-meeting] pass 2/3 — speakers: SpeakerKit") == "Finding who spoke when")
        #expect(MeetingTool.step(fromLine: "[transcribe-meeting] Contoso board call.m4a: 1:02:00 long") == nil)
        #expect(MeetingTool.step(fromLine: "[transcribe-meeting] done → /Users/someone/out") == nil)
        #expect(MeetingTool.step(fromLine: "anything else") == nil)
    }

    @Test("The child is given a PATH that reaches Homebrew and the user's bin folder")
    func childPath() {
        let environment = MeetingTool.childEnvironment(
            base: ["PATH": "/usr/bin:/bin", "HOME": "/Users/nobody"],
            home: URL(fileURLWithPath: "/Users/nobody")
        )
        #expect(environment["PATH"] == "/Users/nobody/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")
        #expect(environment["HOME"] == "/Users/nobody")
    }

    @Test("A run passes the file, an output folder and the language, and reads the result back")
    func runsAndReads() async throws {
        let argumentLog = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("edict-meeting-args-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: argumentLog) }
        let tool = try succeedingTool(json: twoVoices, recordArgumentsAt: argumentLog)
        defer { try? FileManager.default.removeItem(at: tool.executable.deletingLastPathComponent()) }

        let steps = Shared<[String]>([])
        let transcript = try await tool.run(
            audio: URL(fileURLWithPath: "/tmp/sample.m4a"),
            language: "id",
            onStep: { step in steps.mutate { $0.append(step) } }
        )

        #expect(transcript.lines.count == 3)
        #expect(steps.value == [
            "Cutting the recording into pieces", "Whisper large-v3 (1 of 2)",
            "Whisper large-v2 (2 of 2)", "Finding who spoke when",
        ])
        let arguments = try String(contentsOf: argumentLog, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(arguments.count == 5)
        #expect(arguments[0] == "/tmp/sample.m4a")
        #expect(arguments[1] == "--out")
        #expect(arguments[3] == "--language")
        #expect(arguments[4] == "id")
        // The tool's folder holds the transcript several times over. It must not outlive the run.
        #expect(!FileManager.default.fileExists(atPath: arguments[2]))
    }

    @Test("A failing tool is reported with the tool's own sentence")
    func reportsTheToolsReason() async throws {
        let tool = try fakeTool("""
            echo "[transcribe-meeting] sample.m4a: 0:00:30 long"
            echo "[transcribe-meeting] error: large-v2 isn't downloaded yet" >&2
            exit 1
            """)
        defer { try? FileManager.default.removeItem(at: tool.executable.deletingLastPathComponent()) }

        await #expect(throws: MeetingToolError.failed("large-v2 isn't downloaded yet")) {
            _ = try await tool.run(audio: URL(fileURLWithPath: "/tmp/sample.m4a"), language: "en")
        }
    }

    @Test("A tool that crashes without its error line is reported with the crash and the exit code")
    func reportsACrash() async throws {
        let tool = try fakeTool("""
            echo "[transcribe-meeting] sample.m4a: 0:00:30 long"
            echo "Traceback (most recent call last):" >&2
            echo "AttributeError: 'float' object has no attribute 'language'" >&2
            exit 1
            """)
        defer { try? FileManager.default.removeItem(at: tool.executable.deletingLastPathComponent()) }

        await #expect(throws: MeetingToolError.failed(
            "the tool crashed (exit code 1) — AttributeError: 'float' object has no attribute 'language'"
        )) {
            _ = try await tool.run(audio: URL(fileURLWithPath: "/tmp/sample.m4a"), language: "en")
        }
    }

    @Test("A failure that prints nothing but progress says so, and never repeats a line naming the file")
    func silentFailure() {
        let output = "[transcribe-meeting] Contoso call.m4a: 0:00:30 long\n\n"
        #expect(MeetingTool.failureMessage(fromOutput: output, status: 9)
            == "the tool quit (exit code 9) without saying why")
    }

    @Test("A tool that exits cleanly without a result is an error, not an empty transcript")
    func missingResultIsAnError() async throws {
        let tool = try fakeTool("exit 0")
        defer { try? FileManager.default.removeItem(at: tool.executable.deletingLastPathComponent()) }

        do {
            _ = try await tool.run(audio: URL(fileURLWithPath: "/tmp/sample.m4a"), language: "en")
            Issue.record("a run with no transcript.json returned a transcript")
        } catch let error as MeetingToolError {
            guard case .unreadableResult = error else {
                Issue.record("expected unreadableResult, got \(error)")
                return
            }
        }
    }

    @Test("A result in a layout this build does not know is refused")
    func refusesAnUnknownLayout() async throws {
        let tool = try succeedingTool(json: twoVoices.replacingOccurrences(of: "\"version\": 1", with: "\"version\": 2"))
        defer { try? FileManager.default.removeItem(at: tool.executable.deletingLastPathComponent()) }

        do {
            _ = try await tool.run(audio: URL(fileURLWithPath: "/tmp/sample.m4a"), language: "en")
            Issue.record("a version 2 result was read as version 1")
        } catch let error as MeetingToolError {
            guard case .unreadableResult = error else {
                Issue.record("expected unreadableResult, got \(error)")
                return
            }
        }
    }

    @Test("Quitting stops a running tool and deletes its folder")
    func quitStopsTheRun() async throws {
        let tool = try fakeTool("""
            echo "[transcribe-meeting] pass 1/3 — base"
            touch "$3/partial.md"
            sleep 30
            """)
        defer { try? FileManager.default.removeItem(at: tool.executable.deletingLastPathComponent()) }

        let temp = FileManager.default.temporaryDirectory.path
        // Folders already there belong to something else — an earlier run, or the app itself —
        // and are not this run's to judge.
        let existing = Set(try FileManager.default.contentsOfDirectory(atPath: temp))
        let started = Shared(false)
        let task = Task {
            try await tool.run(
                audio: URL(fileURLWithPath: "/tmp/sample.m4a"),
                language: "en",
                onStep: { _ in started.value = true }
            )
        }
        let deadline = ContinuousClock.now + .seconds(10)
        while !started.value, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(started.value)
        let before = try FileManager.default.contentsOfDirectory(atPath: temp)
            .filter { $0.hasPrefix(MeetingTool.folderPrefix) && !existing.contains($0) }
        #expect(!before.isEmpty, "the run's folder should exist while it runs")

        let stoppedAt = ContinuousClock.now
        MeetingTool.stopAllRuns()
        // The folder goes synchronously, inside the call: there is no later at quit.
        let after = try FileManager.default.contentsOfDirectory(atPath: temp)
            .filter { before.contains($0) }
        #expect(after.isEmpty, "stopAllRuns left \(after)")
        _ = await task.result
        #expect(ContinuousClock.now - stoppedAt < .seconds(5), "the tool kept running after stopAllRuns")
    }

    @Test("Cancelling the task terminates the tool instead of waiting for it")
    func cancelTerminatesTheTool() async throws {
        let tool = try fakeTool("""
            echo "[transcribe-meeting] pass 1/3 — base"
            sleep 30
            """)
        defer { try? FileManager.default.removeItem(at: tool.executable.deletingLastPathComponent()) }

        let started = Shared(false)
        let task = Task {
            try await tool.run(
                audio: URL(fileURLWithPath: "/tmp/sample.m4a"),
                language: "en",
                onStep: { _ in started.value = true }
            )
        }
        let deadline = ContinuousClock.now + .seconds(10)
        while !started.value, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(started.value, "the tool never reported its first step")

        let cancelledAt = ContinuousClock.now
        task.cancel()
        let result = await task.result
        #expect(ContinuousClock.now - cancelledAt < .seconds(5), "cancel waited for the tool's sleep")
        #expect(throws: CancellationError.self) { try result.get() }
    }
}

// MARK: - The queue's route

@Suite("Whisper method: the import queue's route", .serialized)
@MainActor
struct MeetingRouteTests {

    /// An environment whose Apple route records that it ran and returns a marker transcript.
    private func environment(
        appleRan: Shared<Int>,
        meeting: @escaping @Sendable (URL, String, ImportQueue.MeetingReporting) async throws -> ImportQueue.MeetingJob?
    ) -> ImportQueue.Environment {
        var environment = ImportQueue.Environment(
            analyzerFormat: { nil },
            transcribe: { stream, _ in
                for await _ in stream {}
                appleRan.mutate { $0 += 1 }
                return TranscriptionOutcome(text: "from apple", confidence: nil, latency: 0, audioDuration: 2)
            }
        )
        environment.meeting = meeting
        return environment
    }

    private func drain(_ queue: ImportQueue, timeout: Duration = .seconds(20)) async throws {
        let deadline = ContinuousClock.now + timeout
        while queue.pendingCount > 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(queue.pendingCount == 0, "the queue did not finish inside \(timeout)")
    }

    @Test("A file the method takes becomes a Whisper transcript, and Apple's model never runs")
    func methodProducesTheTranscript() async throws {
        let appleRan = Shared(0)
        let offered = Shared<[String]>([])
        let transcript = try decode(twoVoices)
        let queue = ImportQueue(environment: environment(appleRan: appleRan) { _, locale, reporting in
            offered.mutate { $0.append(locale) }
            reporting.onStep("Starting Whisper")
            return ImportQueue.MeetingJob(transcript: transcript)
        })
        let results = Shared<[ImportQueue.Result]>([])
        queue.onFinish = { result in
            results.mutate { $0.append(result) }
            return UUID()
        }

        queue.enqueue([Fixture.wave], localeIdentifier: "id-ID")
        try await drain(queue)

        #expect(queue.items[0].state == .done)
        #expect(appleRan.value == 0)
        #expect(offered.value == ["id-ID"], "the method is offered the row's own language")
        let result = try #require(results.value.first)
        #expect(result.engineIdentifier == "whisperkit.large-v3+large-v2")
        #expect(result.outcome.text == transcript.text)
        #expect(result.segments.count == 8)
        #expect(result.localeIdentifier == "id-ID")
        #expect(result.info.duration > 1.5, "the row's length comes from the file, read before the job")
        #expect(result.incompleteReason == transcript.caution)
        #expect(queue.items[0].warning == transcript.caution)
    }

    @Test("When the method declines, the file goes to Apple's model as before")
    func declinedFallsThrough() async throws {
        let appleRan = Shared(0)
        let queue = ImportQueue(environment: environment(appleRan: appleRan) { _, _, _ in nil })
        let results = Shared<[ImportQueue.Result]>([])
        queue.onFinish = { result in
            results.mutate { $0.append(result) }
            return UUID()
        }

        queue.enqueue([Fixture.wave])
        try await drain(queue)

        #expect(queue.items[0].state == .done)
        #expect(appleRan.value == 1)
        #expect(results.value.first?.outcome.text == "from apple")
        #expect(results.value.first?.engineIdentifier == nil)
    }

    @Test("When the method fails after starting, the row fails — it does not quietly use another model")
    func failureDoesNotFallThrough() async throws {
        let appleRan = Shared(0)
        let queue = ImportQueue(environment: environment(appleRan: appleRan) { _, _, reporting in
            reporting.onStep("Starting Whisper")
            throw MeetingToolError.failed("large-v2 isn't downloaded yet")
        })
        let finished = Shared(0)
        queue.onFinish = { _ in
            finished.mutate { $0 += 1 }
            return UUID()
        }

        queue.enqueue([Fixture.wave])
        try await drain(queue)

        guard case .failed(let reason) = queue.items[0].state else {
            Issue.record("expected a failed row, got \(queue.items[0].state)")
            return
        }
        #expect(reason.contains("large-v2 isn't downloaded yet"))
        #expect(reason.contains("Settings"), "the sentence says where the switch is")
        #expect(appleRan.value == 0)
        #expect(finished.value == 0)
    }

    @Test("Cancelling a running Whisper job cancels the row and leaves the speech engine alone")
    func cancelStopsTheJob() async throws {
        let appleRan = Shared(0)
        let engineAborted = Shared(0)
        var environment = environment(appleRan: appleRan) { _, _, reporting in
            reporting.onStep("Starting Whisper")
            try await Task.sleep(for: .seconds(30))
            return nil
        }
        environment.cancelActive = { engineAborted.mutate { $0 += 1 } }
        let queue = ImportQueue(environment: environment)

        let ids = queue.enqueue([Fixture.wave])
        let deadline = ContinuousClock.now + .seconds(10)
        while queue.runningPhase != .meeting(step: "Starting Whisper"), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(queue.runningPhase == .meeting(step: "Starting Whisper"))

        queue.cancel(ids[0])
        try await drain(queue, timeout: .seconds(5))
        // The abort hop is asynchronous; give it the chance to (wrongly) fire before checking.
        try await Task.sleep(for: .milliseconds(100))

        #expect(queue.items[0].state == .cancelled)
        #expect(appleRan.value == 0)
        #expect(engineAborted.value == 0, "a live dictation may own the engine; this job never did")
    }

    @Test("The setting defaults to on and survives a reset")
    func settingDefault() {
        let settings = Settings(defaults: EphemeralDefaults())
        #expect(settings.importUsesMeetingMethod)
        settings.importUsesMeetingMethod = false
        #expect(!settings.importUsesMeetingMethod)
        settings.resetToDefaults()
        #expect(settings.importUsesMeetingMethod)
    }
}

// MARK: - Live: the real tool, the real models

/// The whole route against the installed `transcribe-meeting`, on speech synthesised by `say`.
///
/// Gated behind `EDICT_MEETING_TESTS=1`: it needs the tool, whisperkit-cli and both Whisper models
/// on the machine, and takes most of a minute to load 6 GB of models for twenty seconds of audio.
///
///     EDICT_MEETING_TESTS=1 swift test --filter MeetingLive
///
/// `say` audio is one clean voice at close range, which is the opposite of the far-field meeting the
/// method exists for. Passing proves the plumbing end to end — Edict starts the tool from a bare
/// environment, the tool finds its own dependencies, and its result becomes a queue result. It says
/// nothing about accuracy on a real recording.
@Suite("Whisper method: live",
       .enabled(if: ProcessInfo.processInfo.environment["EDICT_MEETING_TESTS"] == "1"),
       .serialized)
@MainActor
struct MeetingLiveTests {

    private static let script = """
        The quarterly review is on Thursday at ten. Contoso has signed the renewal, and Northwind \
        asked for a second demonstration before they decide. Please send the revised proposal to \
        the team by Friday, and book the large meeting room for the workshop next week.
        """

    private func speak(_ text: String) throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("edict-meeting-live-\(UUID().uuidString).aiff")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-o", url.path, text]
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        return url
    }

    @Test("A spoken paragraph goes through the installed tool and comes back as a queue result")
    func endToEnd() async throws {
        let tool = try #require(MeetingTool.locate(), "transcribe-meeting is not installed")
        let audio = try speak(Self.script)
        defer { try? FileManager.default.removeItem(at: audio) }

        let steps = Shared<[String]>([])
        var environment = ImportQueue.Environment(
            analyzerFormat: { nil },
            transcribe: { stream, _ in
                for await _ in stream {}
                return TranscriptionOutcome(text: "from apple", confidence: nil, latency: 0, audioDuration: 0)
            }
        )
        environment.meeting = { url, locale, reporting in
            reporting.onStep("Starting Whisper")
            let transcript = try await tool.run(
                audio: url,
                language: MeetingTool.languageCode(forLocale: locale),
                onStep: { step in
                    steps.mutate { $0.append(step) }
                    reporting.onStep(step)
                }
            )
            return ImportQueue.MeetingJob(transcript: transcript)
        }
        let queue = ImportQueue(environment: environment)
        let results = Shared<[ImportQueue.Result]>([])
        queue.onFinish = { result in
            results.mutate { $0.append(result) }
            return UUID()
        }

        queue.enqueue([audio], localeIdentifier: "en-US")
        let deadline = ContinuousClock.now + .seconds(300)
        while queue.pendingCount > 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }

        #expect(queue.items[0].state == .done, "row ended as \(queue.items[0].state)")
        let result = try #require(results.value.first)
        #expect(result.engineIdentifier == "whisperkit.large-v3+large-v2")
        let said = result.outcome.text.lowercased()
        // Not "Contoso": both models heard the synthetic voice say "Contazo", which is the voice, not
        // the route.
        for word in ["thursday", "northwind", "proposal", "friday", "workshop"] {
            #expect(said.contains(word), "the transcript is missing \"\(word)\"")
        }
        #expect(!said.contains("from apple"))
        #expect(steps.value.contains("Whisper large-v3 (1 of 2)"))
        #expect(steps.value.contains("Whisper large-v2 (2 of 2)"))
        #expect(!result.segments.isEmpty)
        // The measurement, for RECON: fixture text, never a user's.
        print("""
            MEETING-LIVE audio=\(String(format: "%.1f", result.info.duration))s \
            wall=\(String(format: "%.1f", result.wallSeconds))s \
            words=\(ImportQueue.wordCount(result.outcome.text)) segments=\(result.segments.count) \
            quality=\(result.quality.verdict.rawValue) warning=\(result.incompleteReason ?? "none")
            """)
        print("MEETING-LIVE text: \(result.outcome.text)")
    }
}

// MARK: - Proof sheets

/// Writes the two surfaces this route changed, for a human to look at.
///
///     EDICT_RENDER_MEETING=1 EDICT_RENDER_DIR=<dir> swift test --filter MeetingSheets
@Suite("Whisper method: proof sheets",
       .enabled(if: ProcessInfo.processInfo.environment["EDICT_RENDER_MEETING"] == "1"))
@MainActor
struct MeetingSheetsTests {

    @Test("Render the Import pane and the Import settings with the Whisper method on")
    func renderWhisperSheets() throws {
        let directory = URL(
            fileURLWithPath: ProcessInfo.processInfo.environment["EDICT_RENDER_DIR"] ?? NSTemporaryDirectory(),
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let pane = try #require(ImportPreviewFixtures.renderSheets().first { $0.id == "pane-import-whisper" })
        let settings = Settings(defaults: EphemeralDefaults())
        let views: [(String, AnyView)] = [
            ("pane-import-whisper", AnyView(pane.view)),
            ("settings-import-whisper", AnyView(
                ImportSection(settings: settings)
                    .frame(width: 560)
                    .padding(D.space.lg)
                    .background(D.surface.deckPaint)
            )),
        ]
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            guard let nsAppearance = NSAppearance(named: appearance) else { continue }
            for (id, view) in views {
                var image: NSImage?
                nsAppearance.performAsCurrentDrawingAppearance {
                    let renderer = ImageRenderer(
                        content: view.environment(\.colorScheme, name == "dark" ? .dark : .light)
                    )
                    renderer.scale = 2
                    image = renderer.nsImage
                }
                guard let image,
                      let tiff = image.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:])
                else {
                    Issue.record("could not rasterise \(id) \(name)")
                    continue
                }
                #expect(image.size.width > 100, "\(id) \(name) rasterised empty")
                try png.write(to: directory.appendingPathComponent("\(id)-\(name).png"))
            }
        }
    }
}


// MARK: - Quit and abandoned folders

@Suite("Whisper method: leftover folders")
struct MeetingLeftoverTests {

    @Test("Only folders older than a day are swept")
    func sweepIsAgeGated() throws {
        let fm = FileManager.default
        let old = fm.temporaryDirectory.appendingPathComponent(MeetingTool.folderPrefix + "old-\(UUID().uuidString)")
        let fresh = fm.temporaryDirectory.appendingPathComponent(MeetingTool.folderPrefix + "new-\(UUID().uuidString)")
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        try fm.createDirectory(at: fresh, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: fresh) }
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -2 * 24 * 3600)], ofItemAtPath: old.path)

        MeetingTool.sweepAbandonedFolders()

        #expect(!fm.fileExists(atPath: old.path))
        #expect(fm.fileExists(atPath: fresh.path))
    }
}
