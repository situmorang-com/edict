import AVFoundation
import Darwin
import Foundation
import Speech
import Testing
@testable import EdictKit

// The two unknowns the meeting recorder rests on, measured with synthetic speech fed from files
// through the recorder's own `MeetingTrack` — never a microphone and never a process tap:
//
//   (a) Can two `SpeechAnalyzer`s with the same locale run at once in one process, and a third — a
//       dictation started mid-call through `SpeechEngine`'s own slot?
//   (b) Does one analyzer stay healthy over a ten-minute stream: finals keep arriving, their times
//       stay right, accuracy does not decay and memory does not climb?
//
// Gated: these reserve locales, load speech models and take minutes. Numbers are printed so they can
// be copied into RECON.md with their conditions.

// MARK: - Fixtures

private enum Script {
    static let english = [
        """
        Good morning everyone, thanks for joining. Today we will go through the Contoso rollout plan, \
        the budget for the next quarter, and the open questions from last week before we decide anything.
        """,
        """
        The first item is the migration schedule. Northwind asked us to move the cut over to the second \
        week of March, because their finance team closes the books at the end of February.
        """,
        """
        On the budget, we are about eight percent under plan for the quarter. Most of that is travel, \
        which we did not spend, and two contractor roles that were filled later than expected.
        """,
        """
        Budi Santoso will own the vendor review. He needs the signed contracts by Friday, and he will \
        send a short summary to the whole group once the legal team has looked at them.
        """,
        """
        For the support process, we agreed to keep the current escalation path for now. If the ticket \
        volume doubles after the launch, we will revisit staffing in the April planning meeting.
        """,
        """
        Before we close, does anyone have a risk we have not discussed? If not, I will send the notes \
        this afternoon, and we will meet again next Tuesday at the same time.
        """,
    ]

    static let indonesian = [
        """
        Selamat pagi semuanya, terima kasih sudah bergabung. Hari ini kita akan membahas rencana \
        peluncuran Contoso, anggaran untuk kuartal berikutnya, dan beberapa pertanyaan dari minggu lalu.
        """,
        """
        Hal pertama adalah jadwal migrasi. Northwind meminta kita untuk memindahkan jadwalnya ke minggu \
        kedua bulan Maret, karena tim keuangan mereka menutup buku pada akhir bulan Februari.
        """,
        """
        Untuk anggaran, kita sekitar delapan persen di bawah rencana. Sebagian besar dari perjalanan dinas \
        yang tidak jadi, dan dua posisi kontraktor yang terisi lebih lambat dari perkiraan.
        """,
        """
        Budi Santoso akan bertanggung jawab atas tinjauan vendor. Dia membutuhkan kontrak yang sudah \
        ditandatangani paling lambat hari Jumat, lalu dia akan mengirim ringkasan kepada semua orang.
        """,
        """
        Untuk proses dukungan, kita sepakat untuk mempertahankan jalur eskalasi yang sekarang. Kalau \
        jumlah tiket naik dua kali lipat setelah peluncuran, kita akan membahas lagi jumlah staf.
        """,
        """
        Sebelum kita tutup, apakah ada risiko yang belum kita bahas? Kalau tidak ada, saya akan mengirim \
        catatan rapat sore ini, dan kita bertemu lagi hari Selasa depan pada jam yang sama.
        """,
    ]

    static func paragraphs(for locale: String) -> [String] { locale.hasPrefix("id") ? indonesian : english }
    static func voice(for locale: String) -> String { locale.hasPrefix("id") ? "Damayanti" : "Samantha" }
}

private struct Rendered {
    var url: URL
    var text: String
    var seconds: Double
}

private func scratch() throws -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("edict-meeting-speech-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func synthesise(_ locale: String, into directory: URL) throws -> [Rendered] {
    try Script.paragraphs(for: locale).enumerated().map { index, text in
        let url = directory.appendingPathComponent("\(locale)-\(index).aiff")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-v", Script.voice(for: locale), "-r", "175", "-o", url.path, text]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw AudioImportError.unreadable(filename: url.lastPathComponent, reason: "say failed")
        }
        let file = try AVAudioFile(forReading: url)
        return Rendered(url: url, text: text, seconds: Double(file.length) / file.processingFormat.sampleRate)
    }
}

/// Whether `identifier` can be resolved and dictated without starting a model download, asked
/// *before* `resolveImportPass`. The dictation model is the one that matters: `resolveImportPass`
/// only takes the general module when its assets are already on disk and falls back to dictation
/// otherwise, and `engine.prepare` needs the dictation model for the third analyzer.
private func modelsInstalled(_ identifier: String) async -> Bool {
    guard let dictation = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: identifier)) else {
        return false
    }
    return await SpeechEngine.assetsInstalled(module: .dictation, locale: dictation)
}

// MARK: - Measuring

/// Physical footprint of this process, the number Activity Monitor calls Memory.
private func footprintMB() -> Double {
    var info = rusage_info_v4()
    let status = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
        }
    }
    return status == 0 ? Double(info.ri_phys_footprint) / 1_048_576 : -1
}

/// The speech models do not run in this process: `SpeechAnalyzer` talks to a
/// `localspeechrecognition` XPC service, and that is where a model's memory lives. Measured while
/// writing this file: this process stayed at 11–15 MB through three analyzers and through ten
/// minutes of audio. The service instance is not reliably a new one per test process (an instance
/// already running was used), so this sums every instance on the machine — another client
/// transcribing at the same time would be counted too.
private enum SpeechService {
    static let path = "localspeechrecognition"

    /// Resident memory of every speech service instance, in MB, and how many there are.
    static func residentMB() -> (mb: Double, instances: Int) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "rss=,comm="]
        let pipe = Pipe()
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return (0, 0) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let rows = String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { row -> Double? in
            let parts = row.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2, parts[1].hasSuffix(path), let rss = Double(parts[0]) else { return nil }
            return rss / 1024
        }
        return (rows.reduce(0, +), rows.count)
    }
}

private func words(_ text: String) -> [String] {
    text.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
}

/// Word error rate by Levenshtein over words.
private func wordError(_ heard: String, against truth: String) -> Double {
    let a = words(truth), b = words(heard)
    guard !a.isEmpty else { return b.isEmpty ? 0 : 1 }
    var previous = Array(0...b.count)
    for i in 1...a.count {
        var current = [i] + Array(repeating: 0, count: b.count)
        for j in stride(from: 1, through: b.count, by: 1) {
            current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
        }
        previous = current
    }
    return Double(previous[b.count]) / Double(a.count)
}

/// Collects a track's events. Lines are kept by id, so a revised final replaces the earlier one —
/// the contract `MeetingTrackEvent.line` documents.
private final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var byID: [UUID: MeetingLine] = [:]
    private var order: [UUID] = []
    private(set) var arrivals: [Double] = []
    private(set) var volatiles = 0
    private var second: [UUID: MeetingLine] = [:]
    private var secondOrder: [UUID] = []
    /// The two readings woven into one transcript, as the meeting controller does it.
    private var weave: MeetingLanguageWeave?
    private var woven: [UUID: MeetingLine] = [:]

    func weave(first: String, second: String, speaker: MeetingSpeaker) {
        lock.withLock { weave = MeetingLanguageWeave(first: first, second: second, readTwice: [speaker]) }
    }

    private func apply(_ change: MeetingLanguageWeave.Change) {
        for id in change.drop { woven[id] = nil }
        for line in change.keep { woven[line.id] = line }
    }

    /// The recording is over: the transcript, each stretch in its language, and how often it changed.
    func finishWeave() -> (lines: [MeetingLine], changes: Int) {
        lock.withLock {
            if weave != nil { apply(weave!.finish()) }
            return (woven.values.sorted { $0.start < $1.start }, weave?.changes ?? 0)
        }
    }

    func take(_ event: MeetingTrackEvent) {
        lock.withLock {
            switch event {
            case .line(let line):
                if byID[line.id] == nil { order.append(line.id) }
                byID[line.id] = line
                arrivals.append(MeetingUptimeClock.uptime())
                if weave != nil { apply(weave!.add(line, second: false)) }
            case .alternateLine(let line):
                if second[line.id] == nil { secondOrder.append(line.id) }
                second[line.id] = line
                if weave != nil { apply(weave!.add(line, second: true)) }
            case .volatile:
                volatiles += 1
            case .live, .problem, .alternateVolatile:
                break
            }
        }
    }

    var lines: [MeetingLine] { lock.withLock { order.compactMap { byID[$0] } } }
    /// What the second reading wrote, in the meeting's other language.
    var alternateLines: [MeetingLine] { lock.withLock { secondOrder.compactMap { second[$0] } } }
    var arrivalTimes: [Double] { lock.withLock { arrivals } }
}

/// Where a fed paragraph landed on the meeting clock.
private struct Span {
    var paragraph: Int
    var start: Double
    var end: Double
}

private enum Piece {
    case audio(Int, URL)
    case gap(Double)
}

/// Feed a plan of paragraphs and gaps into `sink` at `speed` times realtime, starting at meeting
/// second `startAt`. Buffers are 100 ms of the file's own format (22.05 kHz Float32 mono from `say`),
/// so the recorder's chunker does the same rate and depth conversion a microphone needs.
private func feed(
    _ plan: [Piece], startAt: Double, speed: Double,
    sink: (AVAudioPCMBuffer, Double) -> Void
) async throws -> [Span] {
    // Suspending, not continuous: measured, a Mac that slept mid-run made a continuous clock jump
    // ahead, and the pacing then fed the rest of ten minutes at once — the uptime-based audio clock
    // the recorder uses does not advance in sleep either, so this keeps the two in step.
    let clock = SuspendingClock()
    let began = clock.now
    var position = startAt
    var spans: [Span] = []
    func pace() async throws {
        let due = Duration.seconds((position - startAt) / speed)
        let elapsed = clock.now - began
        if elapsed < due { try await Task.sleep(for: due - elapsed) }
    }
    for piece in plan {
        switch piece {
        case .audio(let index, let url):
            let file = try AVAudioFile(forReading: url)
            let format = file.processingFormat
            let step = AVAudioFrameCount(format.sampleRate / 10)
            let start = position
            while file.framePosition < file.length {
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: step)!
                try file.read(into: buffer, frameCount: step)
                guard buffer.frameLength > 0 else { break }
                sink(buffer, position)
                position += Double(buffer.frameLength) / format.sampleRate
                try await pace()
            }
            spans.append(Span(paragraph: index, start: start, end: position))
        case .gap(let seconds):
            let format = AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1)!
            // Counted in frames: a float countdown leaves a residue that rounds to a zero-frame buffer.
            var left = Int(seconds * 22_050)
            while left > 0 {
                let frames = min(left, 2_205)
                let buffer = MeetingChunker.silence(format: format, frames: AVAudioFrameCount(frames))!
                sink(buffer, position)
                position += Double(frames) / 22_050
                left -= frames
                try await pace()
            }
        }
    }
    return spans
}

private func text(of lines: [MeetingLine], in span: Span) -> String {
    lines.filter { line in
        let middle = (line.start + line.end) / 2
        return middle >= span.start - 0.5 && middle <= span.end + 1.0
    }.map(\.text).joined(separator: " ")
}

private func f(_ value: Double, _ places: Int = 2) -> String { String(format: "%.\(places)f", value) }

// MARK: - The measurements

@Suite("Meeting tracks — live analyzers, measured with synthetic speech",
       .enabled(if: ProcessInfo.processInfo.environment["EDICT_SPEECH_TESTS"] == "1"),
       .serialized)
struct MeetingSpeechTests {

    /// Open a track the way `MeetingRecorder.start` does, from the engine's resolved import pass.
    private func openTrack(
        _ speaker: MeetingSpeaker, engine: SpeechEngine, locale identifier: String, file: URL? = nil,
        collector: Collector
    ) async throws -> (MeetingTrack, SpeechEngine.ImportPass) {
        let resolution = await engine.resolveImportPass(preferGeneral: true, localeIdentifier: identifier)
        let pass = try #require(resolution.pass, "\(resolution.reason ?? "")")
        let format = try #require(await engine.bestAudioFormat(for: pass))
        let track = try await MeetingTrack.open(
            speaker: speaker, module: pass.module, locale: Locale(identifier: pass.canonicalIdentifier),
            analyzerFormat: format, fileURL: file, onEvent: { collector.take($0) }
        )
        return (track, pass)
    }

    /// (a) Two meeting tracks in one locale and a dictation through the engine's slot, all at once.
    @Test("Two meeting analyzers and a dictation run at the same time", arguments: ["en-US", "id-ID"])
    func threeAtOnce(locale identifier: String) async throws {
        guard await modelsInstalled(identifier) else {
            print("[meeting a] \(identifier): models not installed, skipped")
            return
        }
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let rendered = try synthesise(identifier, into: directory)

        let engine = SpeechEngine()
        try await engine.prepare(localeIdentifier: identifier)
        let me = Collector(), others = Collector()
        let (meTrack, pass) = try await openTrack(.me, engine: engine, locale: identifier, collector: me)
        let (othersTrack, _) = try await openTrack(.others, engine: engine, locale: identifier, collector: others)
        let dictationFormat = try #require(await engine.bestAudioFormat())

        let speed = 4.0
        let before = footprintMB()
        let started = ContinuousClock.now

        async let meSpans = feed([.audio(0, rendered[0].url), .gap(1), .audio(1, rendered[1].url)], startAt: 0, speed: speed) {
            meTrack.append($0, meetingSeconds: $1)
        }
        async let othersSpans = feed([.audio(2, rendered[2].url), .gap(1), .audio(3, rendered[3].url)], startAt: 0, speed: speed) {
            othersTrack.append($0, meetingSeconds: $1)
        }
        // The dictation starts a second into the call, the way a user would press the key mid-meeting.
        async let dictated: TranscriptionOutcome = {
            try await Task.sleep(for: .seconds(1))
            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .unbounded)
            let chunker = MeetingChunker(target: dictationFormat)
            let feeding = Task {
                _ = try await feed([.audio(4, rendered[4].url)], startAt: 0, speed: speed) { buffer, _ in
                    for chunk in chunker.convert(buffer) { continuation.yield(AnalyzerInput(buffer: chunk)) }
                }
                if let tail = chunker.flush() { continuation.yield(AnalyzerInput(buffer: tail)) }
                continuation.finish()
            }
            defer { feeding.cancel() }
            return try await engine.transcribe(input: stream, onUpdate: { _ in })
        }()

        let spansMe = try await meSpans
        let spansOthers = try await othersSpans
        let outcome = try await dictated
        let finishing = ContinuousClock.now
        async let meStats = meTrack.finish()
        async let othersStats = othersTrack.finish()
        let (statsMe, statsOthers) = await (meStats, othersStats)
        let finalize = ContinuousClock.now - finishing
        let wall = ContinuousClock.now - started
        let after = footprintMB()

        let meError = wordError(me.lines.map(\.text).joined(separator: " "), against: rendered[0].text + " " + rendered[1].text)
        let othersError = wordError(others.lines.map(\.text).joined(separator: " "), against: rendered[2].text + " " + rendered[3].text)
        let dictationError = wordError(outcome.text, against: rendered[4].text)
        let audio = (spansMe.last?.end ?? 0, spansOthers.last?.end ?? 0)

        print("""
            [meeting a] \(identifier) module=\(pass.module.rawValue) speed=\(f(speed, 0))x \
            audio me=\(f(audio.0, 1))s others=\(f(audio.1, 1))s dictation=\(f(outcome.audioDuration, 1))s | \
            WER me=\(f(meError, 3)) others=\(f(othersError, 3)) dictation=\(f(dictationError, 3)) | \
            finals me=\(statsMe.finals) others=\(statsOthers.finals) | \
            maxLag me=\(f(statsMe.maxFinalLag))s others=\(f(statsOthers.maxFinalLag))s | \
            dictation latency=\(f(outcome.latency, 3))s | finalize=\(finalize) wall=\(wall) | \
            footprint \(f(before, 0))→\(f(after, 0)) MB, speech service rss \(f(SpeechService.residentMB().mb, 0)) MB
            """)

        #expect(statsMe.finals > 0 && statsOthers.finals > 0)
        #expect(!outcome.text.isEmpty)
        #expect(meError < 0.3, "me: \(meError)")
        #expect(othersError < 0.3, "others: \(othersError)")
        #expect(dictationError < 0.3, "dictation: \(dictationError)")
        // Lines land where their audio was.
        for (collector, spans) in [(me, spansMe), (others, spansOthers)] {
            for line in collector.lines {
                #expect(line.start >= 0 && line.end <= (spans.last?.end ?? 0) + 1.5)
            }
        }
    }

    /// (b) One analyzer over ten minutes of speech, fed at ten times realtime.
    @Test("One analyzer stays healthy over ten minutes", arguments: ["en-US", "id-ID"])
    func longStream(locale identifier: String) async throws {
        guard await modelsInstalled(identifier) else {
            print("[meeting b] \(identifier): models not installed, skipped")
            return
        }
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let rendered = try synthesise(identifier, into: directory)

        var plan: [Piece] = []
        var planned = 0.0
        var index = 0
        while planned < 600 {
            let paragraph = index % rendered.count
            plan.append(.audio(paragraph, rendered[paragraph].url))
            plan.append(.gap(1.5))
            planned += rendered[paragraph].seconds + 1.5
            index += 1
        }

        let engine = SpeechEngine()
        let collector = Collector()
        let (track, pass) = try await openTrack(.others, engine: engine, locale: identifier,
                                                file: directory.appendingPathComponent("others.m4a"),
                                                collector: collector)
        let speed = 10.0
        let before = footprintMB()
        let serviceBefore = SpeechService.residentMB()
        let peak = Peak(), servicePeak = Peak()
        let sampler = Task {
            while !Task.isCancelled {
                peak.note(footprintMB())
                servicePeak.note(SpeechService.residentMB().mb)
                try? await Task.sleep(for: .seconds(2))
            }
        }
        let feedStart = MeetingUptimeClock.uptime()
        let spans = try await feed(plan, startAt: 0, speed: speed) { track.append($0, meetingSeconds: $1) }
        let feedEnd = MeetingUptimeClock.uptime()
        let finalsDuringFeed = collector.arrivalTimes.count
        let stats = await track.finish()
        let finalizeSeconds = MeetingUptimeClock.uptime() - feedEnd
        sampler.cancel()
        let after = footprintMB()
        let serviceAfter = SpeechService.residentMB()

        let lines = collector.lines
        let total = spans.last?.end ?? 0
        let minutes = Int(total / 60)
        let perMinute = (0..<minutes).map { minute in
            lines.filter { $0.start >= Double(minute) * 60 && $0.start < Double(minute + 1) * 60 }.count
        }
        func error(in window: ClosedRange<Double>) -> Double {
            let chosen = spans.filter { window.contains($0.start) }
            let heard = chosen.map { text(of: lines, in: $0) }.joined(separator: " ")
            let truth = chosen.map { rendered[$0.paragraph].text }.joined(separator: " ")
            return wordError(heard, against: truth)
        }
        let early = error(in: 0...120)
        let late = error(in: (total - 120)...total)
        let overall = error(in: 0...total)
        let ordered = zip(lines, lines.dropFirst()).allSatisfy { $0.start <= $1.start + 0.01 }
        let lastArrivalShare = collector.arrivalTimes.last.map { ($0 - feedStart) / (feedEnd - feedStart) } ?? 0
        let fileSeconds = try { () throws -> Double in
            let file = try AVAudioFile(forReading: directory.appendingPathComponent("others.m4a"))
            return Double(file.length) / file.processingFormat.sampleRate
        }()

        print("""
            [meeting b] \(identifier) module=\(pass.module.rawValue) audio=\(f(total, 1))s speed=\(f(speed, 0))x \
            feed=\(f(feedEnd - feedStart, 1))s finalize=\(f(finalizeSeconds, 2))s | \
            finals=\(stats.finals) revised=\(stats.revisedFinals) empty=\(stats.emptyFinals) volatiles=\(stats.volatiles) \
            finalsBeforeEnd=\(finalsDuringFeed) lastFinalAt=\(f(lastArrivalShare * 100, 0))% of feed | \
            perMinute=\(perMinute) | WER first2min=\(f(early, 3)) last2min=\(f(late, 3)) all=\(f(overall, 3)) | \
            lag max=\(f(stats.maxFinalLag))s mean=\(f(stats.totalFinalLag / Double(max(1, stats.finals))))s | \
            ordered=\(ordered) file=\(f(fileSeconds, 1))s convFail=\(stats.conversionFailures) | \
            footprint start=\(f(before, 0)) peak=\(f(peak.value, 0)) end=\(f(after, 0)) MB | \
            speech service rss start=\(f(serviceBefore.mb, 0)) peak=\(f(servicePeak.value, 0)) end=\(f(serviceAfter.mb, 0)) MB in \(serviceAfter.instances) instance(s)
            """)

        #expect(perMinute.allSatisfy { $0 > 0 }, "a minute with no final: \(perMinute)")
        #expect(ordered)
        #expect(lines.allSatisfy { $0.start >= 0 && $0.end <= total + 2 })
        #expect(overall < 0.3, "overall \(overall)")
        #expect(late < early + 0.15, "accuracy decayed: \(early) → \(late)")
        #expect(stats.conversionFailures == 0)
        // The plan ends on a gap, which the file holds and the spans do not.
        #expect(abs(fileSeconds - planned) < 1, "file \(fileSeconds) s vs fed \(planned) s")
    }

    /// How long after a sentence ends its line appears, at realtime — the delay the board shows.
    /// The faster-than-realtime runs above report lag in seconds of *audio*, which overstates it.
    @Test("Line delay at realtime", arguments: ["en-US", "id-ID"])
    func realtimeLag(locale identifier: String) async throws {
        guard await modelsInstalled(identifier) else { return }
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let rendered = try synthesise(identifier, into: directory)
        let engine = SpeechEngine()
        let collector = Collector()
        let (track, pass) = try await openTrack(.me, engine: engine, locale: identifier, collector: collector)
        let clock = MeetingUptimeClock(startedAt: Date())
        // Wall time at which each line arrived, against the meeting second its words ended.
        _ = try await feed([.audio(0, rendered[0].url), .gap(2), .audio(1, rendered[1].url), .gap(3)],
                           startAt: 0, speed: 1) { track.append($0, meetingSeconds: $1) }
        let arrivals = collector.arrivalTimes.map { $0 - clock.startUptime }
        let stats = await track.finish()
        let delays = zip(collector.lines, arrivals).map { $1 - $0.end }
        let mean = delays.reduce(0, +) / Double(max(1, delays.count))
        print("""
            [meeting realtime] \(identifier) module=\(pass.module.rawValue) lines=\(delays.count)             delay after last word: mean=\(f(mean))s max=\(f(delays.max() ?? 0))s min=\(f(delays.min() ?? 0))s             volatiles=\(stats.volatiles)
            """)
        #expect(!delays.isEmpty)
        #expect((delays.max() ?? 99) < 6)
    }

    /// A pause in the middle: lines after it carry their wall-clock time, and the file holds the
    /// paused stretch as silence so it stays aligned with the other track.
    @Test("A pause keeps line times and the file on the meeting clock")
    func pauseKeepsTime() async throws {
        guard await modelsInstalled("en-US") else { return }
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let rendered = try synthesise("en-US", into: directory)
        let engine = SpeechEngine()
        let collector = Collector()
        let url = directory.appendingPathComponent("me.m4a")
        let (track, _) = try await openTrack(.me, engine: engine, locale: "en-US", file: url, collector: collector)

        let first = try await feed([.audio(0, rendered[0].url)], startAt: 0, speed: 8) { track.append($0, meetingSeconds: $1) }
        track.pause()
        // Fed while paused: must be dropped.
        _ = try await feed([.audio(5, rendered[5].url)], startAt: first[0].end, speed: 50) { track.append($0, meetingSeconds: $1) }
        // Give the analyzer a moment on the pause silence, then count what reached the board
        // before anyone spoke again.
        try await Task.sleep(for: .seconds(2))
        let linesDuringPause = collector.lines.count
        track.resume()
        let resumeAt = 60.0
        let second = try await feed([.audio(1, rendered[1].url)], startAt: resumeAt, speed: 8) { track.append($0, meetingSeconds: $1) }
        let stats = await track.finish()

        let lines = collector.lines
        let before = lines.filter { $0.start < resumeAt - 1 }
        let after = lines.filter { $0.start >= resumeAt - 0.5 }
        let fileSeconds = Double(try AVAudioFile(forReading: url).length) / 16_000
        print("""
            [meeting pause] lines before=\(before.count) after=\(after.count) \
            firstAfter=\(f(after.first?.start ?? -1))s (resume at \(f(resumeAt, 0))s) \
            lastBefore end=\(f(before.last?.end ?? -1))s (audio ended \(f(first[0].end))s) \
            linesDuringPause=\(linesDuringPause) droppedWhilePaused=\(stats.droppedWhilePaused) file=\(f(fileSeconds, 1))s expected=\(f(second[0].end, 1))s
            """)
        #expect(!before.isEmpty && !after.isEmpty)
        #expect(before.allSatisfy { $0.end <= first[0].end + 1.5 })
        #expect(after.allSatisfy { $0.start >= resumeAt - 0.5 && $0.end <= second[0].end + 1.5 })
        #expect(lines.count == before.count + after.count, "a line fell in the pause")
        #expect(stats.droppedWhilePaused > 0)
        #expect(wordError(after.map(\.text).joined(separator: " "), against: rendered[1].text) < 0.3)
        #expect(abs(fileSeconds - second[0].end) < 0.5)
    }
}

// MARK: - The language of a meeting

@Suite("Meeting language — a meeting read in two languages",
       .enabled(if: ProcessInfo.processInfo.environment["EDICT_SPEECH_TESTS"] == "1"),
       .serialized)
struct MeetingLanguageSpeechTests {

    private func evidence(_ lines: [MeetingLine], as locale: String) -> MeetingLanguageWatch.Evidence {
        MeetingLanguageWatch.evidence(of: lines.map(\.text), as: locale)
    }

    /// A track opened in `started` and read in `other` as well, fed a meeting that opens in
    /// `opens`, moves to the other language, and moves back and forth once more.
    @Test("A meeting that moves between two languages is written in both", arguments: [
        ["en-US", "id-ID", "en-US"], ["en-US", "id-ID", "id-ID"], ["id-ID", "en-US", "en-US"], ["id-ID", "en-US", "id-ID"],
    ])
    func mixedMeeting(_ languages: [String]) async throws {
        let (started, other, opens) = (languages[0], languages[1], languages[2])
        guard await modelsInstalled(started), await modelsInstalled(other) else {
            print("[meeting language] \(started)/\(other): models not installed, skipped")
            return
        }
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let then = opens == started ? other : started
        let a = try synthesise(opens, into: directory), b = try synthesise(then, into: directory)

        let engine = SpeechEngine()
        try await engine.prepare(localeIdentifier: started)
        let collector = Collector()
        collector.weave(first: started, second: other, speaker: .others)
        let resolution = await engine.resolveImportPass(preferGeneral: true, localeIdentifier: started)
        let pass = try #require(resolution.pass, "\(resolution.reason ?? "")")
        let format = try #require(await engine.bestAudioFormat(for: pass))
        let track = try await MeetingTrack.open(
            speaker: .others, module: pass.module, locale: Locale(identifier: pass.canonicalIdentifier),
            analyzerFormat: format, fileURL: nil, onEvent: { collector.take($0) }
        )
        let second = try #require(await engine.resolveImportPass(preferGeneral: true, localeIdentifier: other).pass)
        let secondFormat = try #require(await engine.bestAudioFormat(for: second))
        #expect(secondFormat == format, "the two languages' models want different audio formats")
        try await track.openAlternate(module: second.module, locale: Locale(identifier: second.canonicalIdentifier))
        #expect(track.reading == .both)

        // Four stretches: every paragraph of the first language, every one of the second, then
        // three of each again.
        let stretches: [(language: String, said: [Rendered])] = [
            (opens, a), (then, b), (opens, Array(a.prefix(3))), (then, Array(b.prefix(3))),
        ]
        var plan: [Piece] = []
        var owner: [Int: Int] = [:]
        var texts: [String] = []
        for (index, stretch) in stretches.enumerated() {
            for rendered in stretch.said {
                owner[texts.count] = index
                plan += [.audio(texts.count, rendered.url), .gap(1)]
                texts.append(rendered.text)
            }
        }
        let spans = try await feed(plan, startAt: 0, speed: 4) { track.append($0, meetingSeconds: $1) }
        _ = await track.finish()
        let (woven, changes) = collector.finishWeave()

        let truth = texts.joined(separator: " ")
        let wovenError = wordError(woven.map(\.text).joined(separator: " "), against: truth)
        let oneError = wordError(collector.lines.map(\.text).joined(separator: " "), against: truth)
        var rows: [String] = []
        for (index, stretch) in stretches.enumerated() {
            let own = spans.filter { owner[$0.paragraph] == index }
            guard let from = own.first?.start, let to = own.last?.end else { continue }
            let inside = woven.filter { ($0.start + $0.end) / 2 >= from && ($0.start + $0.end) / 2 < to }
            let right = inside.filter { $0.language == stretch.language }.reduce(0) { $0 + $1.wordCount }
            let all = inside.reduce(0) { $0 + $1.wordCount }
            rows.append("\(f(from, 0))–\(f(to, 0)) s \(stretch.language): \(right) of \(all) words kept in it")
            // Most of every stretch is in the language it was spoken in.
            #expect(Double(right) >= 0.7 * Double(max(all, 1)), "\(stretch.language) stretch \(index)")
        }
        print("""
            [meeting language] started \(started), opens in \(opens): \(changes) changes; word error woven \(f(wovenError)), \
            one reading \(f(oneError)) | \(rows.joined(separator: " | "))
            """)
        // Measured 2026-12-03: 0.14–0.20 woven against 0.29–0.40 for the one reading.
        #expect(wovenError < 0.25)
        #expect(wovenError < oneError - 0.05)
    }

    /// `EDICT_LANGUAGE_AUDIO=<file>:<started>:<other>` reads a private recording both ways and
    /// prints how the evidence grew and which stretches were kept in which language. Nothing of
    /// what was said is printed.
    @Test("Which language each stretch of a real recording is kept in")
    func realRecording() async throws {
        guard let spec = ProcessInfo.processInfo.environment["EDICT_LANGUAGE_AUDIO"] else { return }
        let parts = spec.split(separator: ":").map(String.init)
        let (path, started, other) = (parts[0], parts[1], parts[2])
        let engine = SpeechEngine()
        try await engine.prepare(localeIdentifier: started)
        let collector = Collector()
        collector.weave(first: started, second: other, speaker: .others)
        let pass = try #require(await engine.resolveImportPass(preferGeneral: true, localeIdentifier: started).pass)
        let format = try #require(await engine.bestAudioFormat(for: pass))
        let track = try await MeetingTrack.open(
            speaker: .others, module: pass.module, locale: Locale(identifier: pass.canonicalIdentifier),
            analyzerFormat: format, fileURL: nil, onEvent: { collector.take($0) }
        )
        let second = try #require(await engine.resolveImportPass(preferGeneral: true, localeIdentifier: other).pass)
        try await track.openAlternate(module: second.module, locale: Locale(identifier: second.canonicalIdentifier))
        _ = try await feed([.audio(0, URL(fileURLWithPath: path))], startAt: 0, speed: 6) { track.append($0, meetingSeconds: $1) }
        _ = await track.finish()
        let (woven, changes) = collector.finishWeave()
        var row: [String] = []
        for minute in stride(from: 1.0, through: 10, by: 1) {
            let end = minute * 60
            let current = evidence(collector.lines.filter { $0.end <= end }, as: started)
            let alternate = evidence(collector.alternateLines.filter { $0.end <= end }, as: other)
            row.append("\(f(minute, 0)):\(current.markers)/\(current.words) v \(alternate.markers)/\(alternate.words)")
        }
        // The stretches the woven transcript is made of: times and languages, no words.
        var stretches: [(language: String, from: Double, to: Double, words: Int)] = []
        for line in woven {
            let language = line.language ?? started
            if let last = stretches.last, last.language == language {
                stretches[stretches.count - 1].to = line.end
                stretches[stretches.count - 1].words += line.wordCount
            } else {
                stretches.append((language, line.start, line.end, line.wordCount))
            }
        }
        print("[meeting language] real recording, started \(started), other \(other): \(changes) changes, \(woven.count) lines kept")
        print("[meeting language]   markers/words by minute: " + row.joined(separator: " | "))
        print("[meeting language]   " + stretches.map { "\(f($0.from, 0))–\(f($0.to, 0)) s \($0.language) \($0.words) words" }.joined(separator: " | "))
        // `EDICT_LANGUAGE_TRUTH=0-120:en-US,120-210:id-ID`: which language was really spoken when,
        // for a recording put together from known pieces. Words kept in the right reading,
        // words kept from the wrong one, and words the right reading had that were not kept.
        if let spec = ProcessInfo.processInfo.environment["EDICT_LANGUAGE_TRUTH"] {
            let truth: [(from: Double, to: Double, language: String)] = spec.split(separator: ",").compactMap { part in
                let halves = part.split(separator: ":"), ends = halves.first?.split(separator: "-") ?? []
                guard halves.count == 2, ends.count == 2, let from = Double(ends[0]), let to = Double(ends[1]) else { return nil }
                return (from, to, String(halves[1]))
            }
            func spoken(_ line: MeetingLine) -> String? {
                let middle = (line.start + line.end) / 2
                return truth.first { middle >= $0.from && middle < $0.to }?.language
            }
            let right = woven.filter { spoken($0) == ($0.language ?? started) }.reduce(0) { $0 + $1.wordCount }
            let kept = woven.reduce(0) { $0 + $1.wordCount }
            let there = collector.lines.filter { spoken($0) == started }.reduce(0) { $0 + $1.wordCount }
                + collector.alternateLines.filter { spoken($0) == other }.reduce(0) { $0 + $1.wordCount }
            let oneReading = collector.lines.filter { spoken($0) == started }.reduce(0) { $0 + $1.wordCount }
            let oneWrong = collector.lines.reduce(0) { $0 + $1.wordCount } - oneReading
            print("[meeting language]   against the truth: \(right) words right, \(kept - right) wrong, \(there - right) lost; one reading alone \(oneReading) right, \(oneWrong) wrong, \(there - oneReading) lost")
        }
        // `EDICT_LANGUAGE_DUMP=<file>`: every line of both readings as times and counts, for
        // working out where a recording changes language. No words.
        if let dump = ProcessInfo.processInfo.environment["EDICT_LANGUAGE_DUMP"] {
            func rows(_ lines: [MeetingLine], _ reading: String, _ locale: String) -> [[String: Any]] {
                lines.map { line in
                    let found = evidence([line], as: locale)
                    return ["reading": reading, "start": line.start, "end": line.end, "words": found.words, "markers": found.markers]
                }
            }
            let all = rows(collector.lines, "main", started) + rows(collector.alternateLines, "alternate", other)
            try JSONSerialization.data(withJSONObject: all).write(to: URL(fileURLWithPath: dump))
        }
    }
}

private final class Peak: @unchecked Sendable {
    private let lock = NSLock()
    private var highest = 0.0
    func note(_ value: Double) { lock.withLock { highest = max(highest, value) } }
    var value: Double { lock.withLock { highest } }
}
