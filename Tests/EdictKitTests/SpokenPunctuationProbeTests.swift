import AVFoundation
import Foundation
import Speech
import Testing
@testable import EdictKit

/// What `DictationTranscriber` already does with spoken punctuation, spoken line breaks and
/// fillers, before Edict adds a table of its own.
///
/// A measurement, not a regression test: it prints what the engine returned and asserts only that
/// something came back. It exists because a spoken-punctuation feature built on a guess would
/// either double the engine's own work ("Hello,, world") or miss what the engine leaves literal.
/// The findings are written up in RECON, "Spoken punctuation — what the engine does by itself".
///
/// Synthetic voices, so this says what the model does with a *clearly spoken* command word. A
/// human's hesitant "um" is a different sound and is measured from history instead.
///
///     EDICT_SPEECH_TESTS=1 swift test --filter SpokenPunctuationProbe
@Suite("Spoken punctuation — what the engine does by itself",
       .enabled(if: ProcessInfo.processInfo.environment["EDICT_SPEECH_TESTS"] == "1"),
       .serialized)
struct SpokenPunctuationProbeTests {

    private static func synthesise(_ text: String, voice: String, into directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("\(UUID().uuidString).aiff")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-v", voice, "-r", "165", "-o", url.path, text]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw AudioImportError.unreadable(filename: url.lastPathComponent, reason: "say failed")
        }
        return url
    }

    private static func transcribe(
        _ spoken: String,
        voice: String,
        engine: SpeechEngine,
        locale: SpeechEngine.UtteranceLocale,
        scratch: URL
    ) async throws -> String {
        let format = try #require(await engine.bestAudioFormat(secondary: locale == .secondary))
        let audio = try synthesise(spoken, voice: voice, into: scratch)
        let importer = AudioFileImporter(url: audio, analyzerFormat: format)
        let input = try await importer.start(onProgress: { _ in })
        let outcome = try await engine.transcribe(
            input: input, module: .dictation, locale: locale, biasing: [], onUpdate: { _ in })
        return outcome.text
    }

    @Test("English and Indonesian command words, as the engine returns them")
    func whatComesBack() async throws {
        let scratch = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("edict-punct-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let engine = SpeechEngine()
        try await engine.prepare(localeIdentifier: "en-US")
        try await engine.prepareSecondary(localeIdentifier: "id-ID")

        let english: [String] = [
            "Hello comma world period",
            "Is this working question mark",
            "First line new line second line",
            "First paragraph new paragraph second paragraph",
            "Send it to Budi exclamation mark",
            "He said open quote yes close quote",
            "The total is five colon ten semicolon done",
            "Um I think uh we should go hmm maybe tomorrow",
            "Remind me to call Budi tomorrow send it",
        ]
        let indonesian: [String] = [
            "Halo koma dunia titik",
            "Apakah ini berfungsi tanda tanya",
            "Baris pertama baris baru baris kedua",
            "Paragraf pertama paragraf baru paragraf kedua",
            "Kirim ke Budi tanda seru",
            "Eh jadi anu kita harus pergi emm mungkin besok",
            "Tolong ingatkan saya besok kirim",
        ]

        var report = "\n\nSPOKEN PUNCTUATION PROBE\n"
        var any = false
        for spoken in english {
            let heard = try await Self.transcribe(
                spoken, voice: "Samantha", engine: engine, locale: .primary, scratch: scratch)
            any = any || !heard.isEmpty
            report += "  en-US  said: \(spoken)\n         got : \(heard.debugDescription)\n"
        }
        for spoken in indonesian {
            let heard = try await Self.transcribe(
                spoken, voice: "Damayanti", engine: engine, locale: .secondary, scratch: scratch)
            any = any || !heard.isEmpty
            report += "  id-ID  said: \(spoken)\n         got : \(heard.debugDescription)\n"
        }
        print(report)
        #expect(any)
    }

    /// The second round: the commands the first round did not cover, to find what the engine leaves
    /// as plain words — which is the only part a table of Edict's own would have to handle.
    @Test("Less common command words, and attempts to say a command word literally")
    func theLongTail() async throws {
        let scratch = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("edict-punct-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let engine = SpeechEngine()
        try await engine.prepare(localeIdentifier: "en-US")
        try await engine.prepareSecondary(localeIdentifier: "id-ID")

        let fixedEnglish: [String] = [
            "Call me open parenthesis after lunch close parenthesis tomorrow",
            "The range is ten dash twenty",
            "It is a well hyphen known fact",
            "And then dot dot dot nothing",
            "And then ellipsis nothing",
            "Bullet point buy milk new line bullet point call Budi",
            "Email me at budi at sign contoso dot com",
            "Use hashtag launch and slash help",
            "Indent with tab key then type",
            "Type the word comma here",
            "Put a literal comma in the sentence",
            "I said the word period out loud",
            "This is the end of the line new line",
            "All caps urgent then normal words",
            "Fifty percent sign and ten dollars",
            "Press return to continue",
        ]
        let fixedIndonesian: [String] = [
            "Paragraf pertama. Paragraf baru. Paragraf kedua",
            "Ini bagian satu paragraf baru ini bagian dua",
            "Harganya lima titik dua sepuluh",
            "Pertama titik koma kedua",
            "Hubungi saya buka kurung setelah makan siang tutup kurung besok",
            "Dia bilang tanda kutip ya tanda kutip",
            "Dia bilang buka kutip ya tutup kutip",
            "Sepuluh tanda hubung dua puluh",
            "Lalu titik titik titik kosong",
            "Tulis kata koma di sini",
            "Ini akhir baris baris baru",
            "Poin satu baris baru poin dua baris baru poin tiga",
            "Ganti baris lalu lanjut",
            "Enter lalu lanjut",
        ]

        var english = fixedEnglish
        var indonesian = fixedIndonesian
        // A further round without editing the lists: EDICT_PROBE_EN / EDICT_PROBE_ID, sentences
        // separated by "|".
        if let extra = ProcessInfo.processInfo.environment["EDICT_PROBE_EN"] {
            english = extra.split(separator: "|").map(String.init)
            indonesian = []
        }
        if let extra = ProcessInfo.processInfo.environment["EDICT_PROBE_ID"] {
            indonesian = extra.split(separator: "|").map(String.init)
        }

        var report = "\n\nSPOKEN PUNCTUATION PROBE, LONG TAIL\n"
        var any = false
        for spoken in english {
            let heard = try await Self.transcribe(
                spoken, voice: "Samantha", engine: engine, locale: .primary, scratch: scratch)
            any = any || !heard.isEmpty
            report += "  en-US  said: \(spoken)\n         got : \(heard.debugDescription)\n"
        }
        for spoken in indonesian {
            let heard = try await Self.transcribe(
                spoken, voice: "Damayanti", engine: engine, locale: .secondary, scratch: scratch)
            any = any || !heard.isEmpty
            report += "  id-ID  said: \(spoken)\n         got : \(heard.debugDescription)\n"
        }
        print(report)
        #expect(any)
    }
}
