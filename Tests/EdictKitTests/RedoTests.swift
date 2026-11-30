import AppKit
import AVFoundation
import Foundation
import Speech
import SwiftUI
import Testing
@testable import EdictKit

/// The last dictation's audio, held in memory for one possible redo.
@MainActor
@Suite("Utterance audio")
struct UtteranceAudioTests {

    private static let format = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!

    private func input(_ samples: [Int16], format: AVAudioFormat = UtteranceAudioTests.format) -> AnalyzerInput {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            buffer.int16ChannelData![0].update(from: source.baseAddress!, count: samples.count)
        }
        return AnalyzerInput(buffer: buffer)
    }

    @Test("Samples are kept in order, and the duration follows them")
    func appends() {
        let audio = UtteranceAudio()
        #expect(audio.isEmpty)
        #expect(audio.snapshot == nil)
        audio.append(input(Array(repeating: 7, count: 1600)))
        audio.append(input(Array(repeating: -3, count: 3200)))
        #expect(audio.samples.count == 4800)
        #expect(audio.samples.first == 7)
        #expect(audio.samples.last == -3)
        #expect(abs(audio.duration - 0.3) < 0.0001)
        #expect(audio.snapshot?.truncated == false)
    }

    @Test("A buffer in another format makes the whole recording unusable, not gappy")
    func wrongFormat() {
        let audio = UtteranceAudio()
        audio.append(input(Array(repeating: 1, count: 1600)))
        let float = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: float, frameCapacity: 480)!
        buffer.frameLength = 480
        // Through `append(buffer:)`: `AnalyzerInput(buffer:)` traps on a Float32 buffer, which is
        // how this test first crashed the whole run.
        audio.append(buffer: buffer)
        #expect(!audio.usable)
        #expect(audio.snapshot == nil)
        // And it stays that way: a later good buffer cannot paper over the hole.
        audio.append(input(Array(repeating: 1, count: 1600)))
        #expect(audio.snapshot == nil)
    }

    @Test("A recording played back as a stream delivers every sample, in one-second buffers")
    func stream() async throws {
        let audio = UtteranceAudio()
        let samples = (0..<40_000).map { Int16(truncatingIfNeeded: $0) }
        audio.append(input(samples))
        let recording = try #require(audio.snapshot)
        let stream = try #require(recording.stream(format: Self.format))

        var replayed: [Int16] = []
        var buffers = 0
        for await item in stream {
            let buffer = item.buffer
            replayed.append(contentsOf: UnsafeBufferPointer(
                start: buffer.int16ChannelData![0], count: Int(buffer.frameLength)))
            buffers += 1
        }
        #expect(replayed == samples)
        #expect(buffers == 3, "40,000 samples at 16 kHz is two full seconds and a remainder")
    }

    @Test("A stream is refused in a format the samples are not in")
    func streamFormatMismatch() {
        let audio = UtteranceAudio()
        audio.append(input(Array(repeating: 1, count: 1600)))
        let other = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 8_000, channels: 1, interleaved: true)!
        #expect(audio.snapshot?.stream(format: other) == nil)
    }

    @Test("The ceiling is the longest a locked recording can run")
    func ceiling() {
        #expect(UtteranceAudio.maxSeconds == 600)
    }
}

/// The pieces of a redo that are arithmetic.
@Suite("Redo — the checks before anything is replaced")
struct RedoArithmeticTests {

    @Test("The inserted text is the units that end at the caret")
    func range() {
        let range = SelectionBridge.rangeOfInserted(caret: CFRange(location: 40, length: 0), insertedUTF16: 12)
        #expect(range?.location == 28)
        #expect(range?.length == 12)
    }

    @Test("A selection the user has made since is theirs, and is never replaced")
    func existingSelection() {
        #expect(SelectionBridge.rangeOfInserted(caret: CFRange(location: 40, length: 5), insertedUTF16: 12) == nil)
    }

    @Test("Not enough text before the caret means the inserted text is not there")
    func tooLittleBefore() {
        #expect(SelectionBridge.rangeOfInserted(caret: CFRange(location: 5, length: 0), insertedUTF16: 12) == nil)
        #expect(SelectionBridge.rangeOfInserted(caret: CFRange(location: 12, length: 0), insertedUTF16: 12) != nil)
        #expect(SelectionBridge.rangeOfInserted(caret: CFRange(location: 12, length: 0), insertedUTF16: 0) == nil)
    }

    @Test("The second reading takes the same place as the first: same space, same lowercase")
    func reapply() {
        var change = CaretFit.Change()
        #expect(CaretFit.reapply(change, to: "Dan mereka setuju.") == "Dan mereka setuju.")
        change.addedLeadingSpace = true
        change.loweredFirstLetter = true
        #expect(CaretFit.reapply(change, to: "Dan mereka setuju.") == " dan mereka setuju.")
        change.addedTrailingSpace = true
        #expect(CaretFit.reapply(change, to: "Dan mereka setuju.") == " dan mereka setuju. ")
        // Never a doubled space.
        #expect(CaretFit.reapply(change, to: " sudah ") == " sudah ")
    }

    @Test("The not-found error says nothing was changed")
    func errorSentence() {
        let sentence = SelectionError.insertedTextNotFound.errorDescription ?? ""
        #expect(sentence.contains("left that text alone"))
    }
}

/// A stored transcript changed in place.
@MainActor
@Suite("History — updating a row")
struct HistoryUpdateTests {

    @Test("An update keeps the row's identity and the word total right")
    func update() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("edict-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(fileURL: directory.appendingPathComponent("history.json"))

        let first = Transcript(rawText: "one two three", text: "one two three")
        let second = Transcript(rawText: "four five", text: "four five", localeIdentifier: "en-US")
        store.append(first)
        store.append(second)
        #expect(store.totalWords == 5)

        let changed = store.update(id: second.id) { transcript in
            transcript.text = "empat lima enam tujuh"
            transcript.rawText = "empat lima enam tujuh"
            transcript.localeIdentifier = "id-ID"
            transcript.id = UUID()          // must not be able to move the row
        }
        #expect(changed)
        #expect(store.totalWords == 7)
        let row = try #require(store.transcripts.first { $0.id == second.id })
        #expect(row.localeIdentifier == "id-ID")
        #expect(row.text == "empat lima enam tujuh")
        #expect(store.transcripts.count == 2)

        #expect(store.update(id: UUID()) { $0.text = "nothing" } == false)
        #expect(store.totalWords == 7)
    }
}

/// The redo, against the real engine: Indonesian speech first read by the English model, then read
/// again from the samples kept in memory.
///
///     EDICT_SPEECH_TESTS=1 swift test --filter RedoEngine
@MainActor
@Suite("Redo — engine end to end",
       .enabled(if: ProcessInfo.processInfo.environment["EDICT_SPEECH_TESTS"] == "1"),
       .serialized)
struct RedoEngineTests {

    private static func synthesise(_ text: String, voice: String, into directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("\(UUID().uuidString).aiff")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-v", voice, "-r", "170", "-o", url.path, text]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw AudioImportError.unreadable(filename: url.lastPathComponent, reason: "say failed")
        }
        return url
    }

    @Test("The samples kept in memory, read again in Indonesian, are Indonesian")
    func redoRecoversTheSentence() async throws {
        let scratch = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("edict-redo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let engine = SpeechEngine()
        try await engine.prepare(localeIdentifier: "en-US")
        try await engine.prepareSecondary(localeIdentifier: "id-ID")
        let format = try #require(await engine.bestAudioFormat())
        let secondaryFormat = try #require(await engine.bestAudioFormat(secondary: true))

        let spoken = "Tolong kirim laporan keuangan kepada Budi sebelum hari Jumat, karena kita harus membahasnya minggu depan."
        let audio = try Self.synthesise(spoken, voice: "Damayanti", into: scratch)
        let importer = AudioFileImporter(url: audio, analyzerFormat: format)
        let source = try await importer.start(onProgress: { _ in })

        // The first reading, in the wrong language, with the tee in the feed loop exactly as
        // `DictationController.run` has it.
        let kept = UtteranceAudio()
        let session = try await engine.begin(locale: .primary, onUpdate: { _ in })
        for await input in source {
            kept.append(input)
            session.feed(input)
        }
        let wrong = try await session.finishAndCommit()

        // The redo.
        let recording = try #require(kept.snapshot)
        let stream = try #require(recording.stream(format: secondaryFormat))
        let began = ContinuousClock.now
        let right = try await engine.transcribe(
            input: stream, module: .dictation, locale: .secondary, biasing: [], onUpdate: { _ in })
        let took = began.duration(to: ContinuousClock.now)

        print("""

            REDO IN THE OTHER LANGUAGE
              kept in memory   \(String(format: "%.2f", recording.duration)) s, \
            \(recording.samples.count * 2 / 1024) KB
              first reading    en-US: \(wrong.text)
              low confidence   \(wrong.lowConfidenceWords.count) of \(wrong.text.split(separator: " ").count)
              redo             id-ID: \(right.text)
              low confidence   \(right.lowConfidenceWords.count) of \(right.text.split(separator: " ").count)
              redo took        \(took)

            """)

        let text = right.text.lowercased()
        #expect(text.contains("laporan") || text.contains("kirim") || text.contains("keuangan"))
        #expect(abs(right.audioDuration - recording.duration) < 0.1, "every kept sample reached the engine")
    }
}

/// Two languages in one dictation, against the real engine.
///
/// Synthetic voices and clean audio, joined with a pause — the easiest case there is. It shows
/// whether the machinery works on a dictation-length recording held in memory, and what it costs;
/// it says nothing about a real voice switching language mid-sentence into a laptop microphone.
///
///     EDICT_SPEECH_TESTS=1 swift test --filter MixedDictationEngine
@MainActor
@Suite("Two languages in one dictation — engine end to end",
       .enabled(if: ProcessInfo.processInfo.environment["EDICT_SPEECH_TESTS"] == "1"),
       .serialized)
struct MixedDictationEngineTests {

    private static func synthesise(_ text: String, voice: String, into directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("\(UUID().uuidString).aiff")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-v", voice, "-r", "170", "-o", url.path, text]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw AudioImportError.unreadable(filename: url.lastPathComponent, reason: "say failed")
        }
        return url
    }

    @Test("An English sentence, a pause, an Indonesian sentence: each read in its own language")
    func bothLanguages() async throws {
        let scratch = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("edict-mixed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let engine = SpeechEngine()
        try await engine.prepare(localeIdentifier: "en-US")
        try await engine.prepareSecondary(localeIdentifier: "id-ID")
        let format = try #require(await engine.bestAudioFormat())

        let english = "Please update the financial spreadsheet before the meeting on Wednesday."
        let indonesian = "Setelah itu tolong kirim laporannya kepada Budi, karena kita harus membahasnya minggu depan."
        let kept = UtteranceAudio()
        for (text, voice) in [(english, "Samantha"), (indonesian, "Damayanti")] {
            let url = try Self.synthesise(text, voice: voice, into: scratch)
            // Bound to a name on purpose. As a temporary, the importer is released the moment
            // `start` returns, its reader goes with it, and the stream then never finishes — which
            // is how this test first hung for ten minutes with every thread idle.
            let importer = AudioFileImporter(url: url, analyzerFormat: format)
            let stream = try await importer.start(onProgress: { _ in })
            for await input in stream { kept.append(input) }
            withExtendedLifetime(importer) {}
            // The breath between the two sentences: 0.8 s of real zeros. A fresh buffer's memory is
            // not zeroed, and noise is not a pause.
            let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 12_800)!
            silence.frameLength = 12_800
            silence.int16ChannelData![0].update(repeating: 0, count: 12_800)
            kept.append(buffer: silence)
        }
        let recording = try #require(kept.snapshot)

        // What dictation does today: one continuous reading in the language that was chosen.
        let singleStream = try #require(recording.stream(format: format))
        let single = try await engine.transcribe(
            input: singleStream, module: .dictation, locale: .primary, biasing: [], onUpdate: { _ in })

        // The both-language reading, built the way `DictationController.readInBothLanguages` builds it.
        let first = await engine.resolveImportPass(preferGeneral: false, localeIdentifier: "en-US")
        let second = await engine.resolveImportPass(preferGeneral: false, localeIdentifier: "id-ID")
        let firstPass = try #require(first.pass)
        let secondPass = try #require(second.pass)
        func pass(_ pass: SpeechEngine.ImportPass) -> DualPassImporter.Pass {
            DualPassImporter.Pass(localeIdentifier: pass.requestedIdentifier, module: pass.module) { stream in
                try await engine.transcribeWaitingForSlot(input: stream, pass: pass, biasing: [], onUpdate: { _ in })
            }
        }
        var stats = ImportStats()
        stats.frames = recording.samples.count
        stats.sampleRate = recording.sampleRate
        let decoded = DecodedAudio(samples: recording.samples, sampleRate: recording.sampleRate, stats: stats)
        let began = ContinuousClock.now
        let mixed = try await DualPassImporter(segmenter: SpeechSegmenter(options: .standard))
            .run(decoded: decoded, format: format, passes: [pass(firstPass), pass(secondPass)])
        let took = began.duration(to: ContinuousClock.now)

        print("""

            TWO LANGUAGES IN ONE DICTATION
              recording        \(String(format: "%.2f", recording.duration)) s
              one reading      en-US: \(single.text)
              low confidence   \(single.lowConfidenceWords.count) of \(single.text.split(separator: " ").count)
              both languages   \(mixed.localeIdentifiers.joined(separator: " + ")), \(mixed.sections.count) sections
              text             \(mixed.text)
              low confidence   \(mixed.lowConfidenceWords.count) of \(mixed.text.split(separator: " ").count)
              took             \(took)

            """)

        #expect(mixed.failure == nil)
        #expect(mixed.isMixed, "two clean sentences in two languages should not both be read as one")
        let text = mixed.text.lowercased()
        #expect(text.contains("spreadsheet") || text.contains("financial"))
        #expect(text.contains("laporan") || text.contains("kirim") || text.contains("minggu"))
    }
}

// MARK: - Proof sheets for the new settings panels

/// `EDICT_RENDER_SETTINGS=1 EDICT_RENDER_DIR=<dir> swift test --filter renderNewSettingsSheets`
@Suite("New settings panels")
struct NewSettingsSheetTests {

    @Test("Proof sheets render",
          .enabled(if: ProcessInfo.processInfo.environment["EDICT_RENDER_SETTINGS"] == "1"))
    @MainActor
    func renderNewSettingsSheets() throws {
        let directory = URL(
            fileURLWithPath: ProcessInfo.processInfo.environment["EDICT_RENDER_DIR"] ?? NSTemporaryDirectory(),
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let sheets = DualLocaleFixtures.renderSheets().filter { $0.id.hasPrefix("settings-new") }
        #expect(sheets.count == 3)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            guard let nsAppearance = NSAppearance(named: appearance) else { continue }
            for sheet in sheets {
                var image: NSImage?
                nsAppearance.performAsCurrentDrawingAppearance {
                    let renderer = ImageRenderer(
                        content: sheet.view.environment(\.colorScheme, name == "dark" ? .dark : .light)
                    )
                    renderer.scale = 2
                    image = renderer.nsImage
                }
                guard let image, let tiff = image.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]) else {
                    Issue.record("could not rasterise \(sheet.id) \(name)")
                    continue
                }
                try png.write(to: directory.appendingPathComponent("\(sheet.id)-\(name).png"))
            }
        }
    }
}
