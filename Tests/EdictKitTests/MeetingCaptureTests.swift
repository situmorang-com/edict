import AVFoundation
import CoreAudio
import CoreMedia
import Foundation
import Speech
import Testing
@testable import EdictKit

// Everything here is pure or works on synthetic files. No microphone is opened and no process tap is
// created: a tap would record the user's real audio and could put a permission prompt on their
// screen. The device halves of `CallAudioTap` and `MeetingRecorder` are therefore untested — see the
// gated `MeetingSpeechTests` for the analyzer half, fed from files.

private func scratch() throws -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("edict-meeting-capture-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private let analyzerFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!

/// A Float32 sine, in the layout asked for. Written sample by sample: a fresh buffer is not zeroed.
private func sine(
    frames: Int, rate: Double = 48_000, channels: AVAudioChannelCount = 2, interleaved: Bool = false,
    frequency: Double = 440, amplitude: Float = 0.5, startFrame: Int = 0
) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: interleaved)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    let data = buffer.floatChannelData!
    for frame in 0..<frames {
        let value = amplitude * Float(sin(2 * .pi * frequency * Double(frame + startFrame) / rate))
        for channel in 0..<Int(channels) {
            if interleaved { data[0][frame * Int(channels) + channel] = value } else { data[channel][frame] = value }
        }
    }
    return buffer
}

private func int16Peak(_ buffer: AVAudioPCMBuffer) -> Int {
    let data = buffer.int16ChannelData![0]
    var peak = 0
    for index in 0..<Int(buffer.frameLength) { peak = max(peak, abs(Int(data[index]))) }
    return peak
}

/// Mean absolute level of a file between two times, read as Float32 mono-or-first-channel.
private func level(of url: URL, from: Double, to: Double) throws -> Float {
    let file = try AVAudioFile(forReading: url)
    let rate = file.processingFormat.sampleRate
    file.framePosition = AVAudioFramePosition(from * rate)
    let frames = AVAudioFrameCount((to - from) * rate)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)!
    try file.read(into: buffer, frameCount: frames)
    let data = buffer.floatChannelData![0]
    var sum: Float = 0
    for index in 0..<Int(buffer.frameLength) { sum += abs(data[index]) }
    return buffer.frameLength == 0 ? 0 : sum / Float(buffer.frameLength)
}

private func duration(of url: URL) throws -> Double {
    let file = try AVAudioFile(forReading: url)
    return Double(file.length) / file.processingFormat.sampleRate
}

// MARK: - The timeline

@Suite("Meeting timeline — analyzer time to meeting time")
struct MeetingTimelineTests {

    @Test("With nothing recorded, analyzer time is meeting time, never negative")
    func empty() {
        let timeline = MeetingTimeline()
        #expect(timeline.wall(forAnalyzer: 12.5) == 12.5)
        #expect(timeline.wall(forAnalyzer: -1) == 0)
    }

    @Test("Timestamp jitter inside the tolerance keeps one anchor")
    func jitter() {
        var timeline = MeetingTimeline()
        // Source started 0.8 s into the meeting; buffers arrive with ±0.1 s of jitter.
        for step in 0..<100 {
            let analyzer = Double(step) * 0.1
            let jitter = (step % 3 == 0 ? 0.1 : -0.08)
            timeline.record(analyzer: analyzer, wall: 0.8 + analyzer + jitter)
        }
        #expect(timeline.anchors.count == 1)
        #expect(abs(timeline.wall(forAnalyzer: 5) - 5.9) < 1e-9, "anchored on the first buffer's 0.8 + 0.1")
    }

    @Test("A pause keeps the times after it on the wall clock")
    func pause() {
        var timeline = MeetingTimeline()
        timeline.record(analyzer: 0, wall: 2)
        timeline.record(analyzer: 10, wall: 12)
        // One second of silence fed at pause, then 60 s paused.
        timeline.breakContinuity()
        timeline.record(analyzer: 11, wall: 72)
        #expect(timeline.anchors.count == 2)
        #expect(timeline.wall(forAnalyzer: 5) == 7)
        #expect(timeline.wall(forAnalyzer: 10.5) == 12.5, "the pause silence continues the first anchor")
        #expect(timeline.wall(forAnalyzer: 15) == 76)
    }

    @Test("A word stamped just inside the pause silence belongs after the pause")
    func snapsForward() {
        var timeline = MeetingTimeline()
        timeline.record(analyzer: 0, wall: 0)
        timeline.breakContinuity()
        // 10.82 s of speech, 1 s of pause silence, resumed at meeting second 60.
        timeline.record(analyzer: 11.82, wall: 60)
        #expect(timeline.wall(forAnalyzer: 11.76) == 60, "the measured case: 0.06 s early")
        #expect(timeline.wall(forAnalyzer: 10.82) == 10.82, "the last word before the pause stays put")
        #expect(timeline.wall(forAnalyzer: 11.4) == 11.4, "beyond the snap the pause silence is the old anchor's")
    }

    @Test("A break with no real gap still anchors exactly")
    func breakWithoutGap() {
        var timeline = MeetingTimeline()
        timeline.record(analyzer: 0, wall: 0)
        timeline.breakContinuity()
        timeline.record(analyzer: 3, wall: 3.05)
        #expect(timeline.anchors.count == 2)
        #expect(abs(timeline.wall(forAnalyzer: 4) - 4.05) < 1e-9)
        // The break is one-shot: the next record within tolerance does not anchor again.
        timeline.record(analyzer: 5, wall: 5.1)
        #expect(timeline.anchors.count == 2)
    }

    @Test("Clock drift past the tolerance re-anchors without being told")
    func drift() {
        var timeline = MeetingTimeline()
        timeline.record(analyzer: 0, wall: 0)
        timeline.record(analyzer: 600, wall: 600.2)
        #expect(timeline.anchors.count == 1)
        timeline.record(analyzer: 1200, wall: 1200.4)
        #expect(timeline.anchors.count == 2)
        #expect(abs(timeline.wall(forAnalyzer: 1300) - 1300.4) < 1e-9)
    }

    @Test("Before the first anchor the anchor extrapolates back, clamped at zero")
    func beforeFirst() {
        var timeline = MeetingTimeline()
        timeline.record(analyzer: 2, wall: 10)
        #expect(timeline.wall(forAnalyzer: 0) == 8)
        var late = MeetingTimeline()
        late.record(analyzer: 5, wall: 1)
        #expect(late.wall(forAnalyzer: 0) == 0)
    }

    @Test("The meeting clock reads host-time stamps as seconds since the start")
    func clock() {
        let clock = MeetingUptimeClock(startedAt: Date().addingTimeInterval(-5))
        #expect(abs(clock.now() - 5) < 0.05)
        #expect(abs(clock.seconds(hostTime: mach_absolute_time()) - 5) < 0.05)
    }
}

// MARK: - Where a line's words are

@Suite("Meeting line times come from the words")
struct MeetingSpokenSpanTests {

    private func timed(_ word: String, _ start: Double, _ end: Double) -> AttributedString {
        var run = AttributedString(word)
        run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self] = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 1000),
            end: CMTime(seconds: end, preferredTimescale: 1000)
        )
        return run
    }

    @Test("The span runs from the first timed word to the last, ignoring untimed and blank runs")
    func span() throws {
        var text = AttributedString(" ")
        text += timed("The", 11.76, 11.9)
        text += timed(" ", 0, 99)
        text += timed("first", 11.95, 12.3)
        text += AttributedString(" item.")
        let span = try #require(MeetingTrack.spokenSpan(of: text))
        #expect(abs(span.start - 11.76) < 0.001)
        #expect(abs(span.end - 12.3) < 0.001)
    }

    @Test("A result with no timed run has no span, and the result's range is used instead")
    func none() {
        #expect(MeetingTrack.spokenSpan(of: AttributedString(" Hello there.")) == nil)
    }
}

// MARK: - Conversion and chunking

@Suite("Meeting chunker — source buffers into analyzer chunks")
struct MeetingChunkerTests {

    @Test("A 10 ms IOProc stream of 48 kHz stereo becomes 100 ms chunks of 16 kHz mono Int16")
    func ioprocShape() throws {
        let chunker = MeetingChunker(target: analyzerFormat)
        #expect(chunker.chunkFrames == 1600)
        var chunks: [AVAudioPCMBuffer] = []
        var offset = 0
        while offset < 48_000 {
            chunks += chunker.convert(sine(frames: 480, startFrame: offset))
            offset += 480
        }
        let tail = chunker.flush()
        #expect(!chunks.isEmpty)
        for chunk in chunks {
            #expect(chunk.frameLength == 1600)
            #expect(chunk.format == analyzerFormat)
        }
        let total = chunks.reduce(0) { $0 + Int($1.frameLength) } + Int(tail?.frameLength ?? 0)
        #expect(abs(total - 16_000) <= 64, "1 s in, \(total) frames out")
        #expect(Int64(total) == chunker.framesProduced)
        #expect(chunker.conversionFailures == 0)
        // 0.5 amplitude is about 16 384 in Int16; the resampler settles well inside the first chunk.
        #expect(int16Peak(chunks[2]) > 12_000)
        #expect(chunker.flush() == nil, "flush hands the partial chunk over once")
    }

    @Test("A device change mid-stream gets a new converter and the stream continues")
    func formatChange() {
        let chunker = MeetingChunker(target: analyzerFormat)
        var produced: [AVAudioPCMBuffer] = []
        for index in 0..<5 { produced += chunker.convert(sine(frames: 4800, startFrame: index * 4800)) }
        for index in 0..<5 {
            produced += chunker.convert(sine(frames: 2400, rate: 24_000, channels: 1, startFrame: index * 2400))
        }
        #expect(chunker.formatChanges == 2)
        #expect(chunker.conversionFailures == 0)
        // Each converter keeps its resampler's latency, and the old one's is not flushed at the
        // switch. Measured: 155 frames (9.7 ms) short over the two converters — a device change
        // loses that much audio, and the timeline re-anchors on the new device's timestamps anyway.
        let total = Int(chunker.framesProduced)
        #expect(abs(total - 16_000) <= 200, "0.5 s at 48 kHz and 0.5 s at 24 kHz is 1 s, got \(total) frames")
    }

    @Test("Interleaved stereo converts as well as planar")
    func interleaved() {
        let chunker = MeetingChunker(target: analyzerFormat)
        let chunks = chunker.convert(sine(frames: 9600, interleaved: true))
        #expect(chunks.count == 1)
        #expect(int16Peak(chunks[0]) > 12_000)
    }

    @Test("Silence is written as zeros, not left as whatever the allocator returned")
    func silence() throws {
        let buffer = try #require(MeetingChunker.silence(format: analyzerFormat, frames: 16_000))
        #expect(buffer.frameLength == 16_000)
        #expect(int16Peak(buffer) == 0)
        #expect(MeetingChunker.silence(format: analyzerFormat, frames: 0) == nil)
    }
}

// MARK: - The track file

@Suite("Meeting track file — aligned to the meeting clock")
struct MeetingTrackWriterTests {

    @Test("Padding is inserted only for a gap beyond the tolerance")
    func paddingMath() {
        #expect(MeetingTrackWriter.paddingFrames(framesWritten: 0, wall: 0.2, sampleRate: 16_000) == 0)
        #expect(MeetingTrackWriter.paddingFrames(framesWritten: 0, wall: 0.8, sampleRate: 16_000) == 12_800)
        #expect(MeetingTrackWriter.paddingFrames(framesWritten: 160_000, wall: 9.9, sampleRate: 16_000) == 0,
                "ahead of the clock is never padded")
        #expect(MeetingTrackWriter.paddingFrames(framesWritten: 160_000, wall: 70, sampleRate: 16_000) == 960_000)
    }

    @Test("A late start and a pause are written as silence, so file time is meeting time")
    func roundTrip() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("me.m4a")
        let writer = try MeetingTrackWriter(url: url, format: analyzerFormat)
        let chunker = MeetingChunker(target: analyzerFormat)
        // One second of tone captured at meeting second 2, another at meeting second 5.
        for (wall, start) in [(2.0, 0), (5.0, 48_000)] {
            var at = wall
            for chunk in chunker.convert(sine(frames: 48_000, channels: 1, startFrame: start)) {
                writer.write(chunk, wall: at)
                at += Double(chunk.frameLength) / 16_000
            }
        }
        if let tail = chunker.flush() { writer.write(tail, wall: 6.0) }
        writer.close()

        #expect(writer.failures == 0)
        let length = try duration(of: url)
        #expect(abs(length - 6.0) < 0.1, "written \(length) s")
        #expect(try level(of: url, from: 0.2, to: 1.8) < 0.01, "before the source started")
        #expect(try level(of: url, from: 2.2, to: 2.8) > 0.1)
        #expect(try level(of: url, from: 3.3, to: 4.7) < 0.01, "the pause")
        #expect(try level(of: url, from: 5.2, to: 5.8) > 0.1)
    }

    @Test("File settings follow the extension")
    func settings() {
        let aac = MeetingRecorder.fileSettings(for: URL(fileURLWithPath: "/x/me.m4a"), sampleRate: 16_000)
        #expect(aac[AVFormatIDKey] as? AudioFormatID == kAudioFormatMPEG4AAC)
        #expect(aac[AVNumberOfChannelsKey] as? Int == 1)
        let wav = MeetingRecorder.fileSettings(for: URL(fileURLWithPath: "/x/mix.wav"), sampleRate: 48_000)
        #expect(wav[AVFormatIDKey] as? AudioFormatID == kAudioFormatLinearPCM)
        #expect(wav[AVSampleRateKey] as? Double == 48_000)
    }
}

// MARK: - Mixdown

@Suite("Meeting mixdown — both tracks into one mono file")
struct MeetingMixdownTests {

    /// A file of `seconds` length with a tone between `toneFrom` and `toneTo`, at any rate and width.
    private func fixture(
        _ url: URL, seconds: Double, toneFrom: Double, toneTo: Double, rate: Double, channels: AVAudioChannelCount,
        amplitude: Float = 0.4
    ) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
        var settings = MeetingRecorder.fileSettings(for: url, sampleRate: rate)
        settings[AVNumberOfChannelsKey] = Int(channels)
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = Int(seconds * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for channel in 0..<Int(channels) {
            for frame in 0..<frames {
                let t = Double(frame) / rate
                buffer.floatChannelData![channel][frame] = (t >= toneFrom && t < toneTo)
                    ? amplitude * Float(sin(2 * .pi * 300 * t)) : 0
            }
        }
        try file.write(from: buffer)
        file.close()
    }

    @Test("Two tracks of different rates, widths and lengths mix aligned from the start")
    func aligned() async throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let me = directory.appendingPathComponent("me.m4a")
        let others = directory.appendingPathComponent("others.wav")
        try fixture(me, seconds: 3, toneFrom: 1, toneTo: 2, rate: 16_000, channels: 1)
        try fixture(others, seconds: 5, toneFrom: 3, toneTo: 4, rate: 48_000, channels: 2)
        let mixed = directory.appendingPathComponent("mix.m4a")

        try await MeetingRecorder.mixdown([me, others], to: mixed)

        let file = try AVAudioFile(forReading: mixed)
        #expect(file.fileFormat.channelCount == 1)
        #expect(file.fileFormat.sampleRate == 48_000)
        let length = try duration(of: mixed)
        #expect(abs(length - 5) < 0.1, "as long as the longest track, got \(length) s")
        #expect(try level(of: mixed, from: 0.2, to: 0.8) < 0.01)
        #expect(try level(of: mixed, from: 1.2, to: 1.8) > 0.1, "the first track's tone")
        #expect(try level(of: mixed, from: 2.2, to: 2.8) < 0.01)
        #expect(try level(of: mixed, from: 3.2, to: 3.8) > 0.1, "the second track's tone")
    }

    @Test("Overlapping loud tracks are clamped, not wrapped")
    func clamped() async throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = directory.appendingPathComponent("a.wav")
        let b = directory.appendingPathComponent("b.wav")
        try fixture(a, seconds: 1, toneFrom: 0, toneTo: 1, rate: 16_000, channels: 1, amplitude: 0.9)
        try fixture(b, seconds: 1, toneFrom: 0, toneTo: 1, rate: 16_000, channels: 1, amplitude: 0.9)
        let mixed = directory.appendingPathComponent("mix.caf")
        try await MeetingRecorder.mixdown([a, b], to: mixed)

        let file = try AVAudioFile(forReading: mixed)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let data = buffer.floatChannelData![0]
        var peak: Float = 0
        for index in 0..<Int(buffer.frameLength) { peak = max(peak, abs(data[index])) }
        #expect(peak <= 1.0)
        #expect(peak > 0.95, "1.8 summed is clamped to full scale, got \(peak)")
    }
}

// MARK: - The call tap's pure parts

@Suite("Call audio tap — matching, copying, errors (no tap is created)")
struct CallAudioTapTests {

    private let processes: [CallAudioTap.AudioProcess] = [
        .init(objectID: 101, pid: 11, bundleID: "com.microsoft.teams2"),
        .init(objectID: 102, pid: 12, bundleID: "com.microsoft.teams2.helper"),
        .init(objectID: 103, pid: 13, bundleID: "us.zoom.xos"),
        .init(objectID: 104, pid: 14, bundleID: nil),
        .init(objectID: 105, pid: 15, bundleID: "com.google.Chrome.helper"),
        .init(objectID: 106, pid: 16, bundleID: "com.apple.Music"),
    ]

    @Test("Helper processes match by prefix")
    func prefixes() {
        #expect(CallAudioTap.matching(processes, prefixes: MeetingApp.teams.bundleIDPrefixes) == [101, 102])
        #expect(CallAudioTap.matching(processes, prefixes: MeetingApp.zoom.bundleIDPrefixes) == [103])
        #expect(CallAudioTap.matching(processes, prefixes: MeetingApp.browserBundleIDPrefixes) == [105])
    }

    @Test("No bundle id never matches, and an empty prefix is not a wildcard")
    func noWildcard() {
        #expect(CallAudioTap.matching(processes, prefixes: [""]).isEmpty)
        #expect(CallAudioTap.matching(processes, prefixes: []).isEmpty)
        #expect(CallAudioTap.matching(processes, prefixes: ["net.whatsapp."]).isEmpty)
    }

    @Test("An IOProc buffer list is copied into memory the copy owns", arguments: [false, true])
    func copy(interleaved: Bool) throws {
        let source = sine(frames: 512, interleaved: interleaved)
        let copy = try #require(CallAudioTap.copy(source.audioBufferList, format: source.format))
        #expect(copy.frameLength == 512)
        #expect(copy.format == source.format)
        let planes = interleaved ? 1 : 2
        let samplesPerPlane = interleaved ? 1024 : 512
        for plane in 0..<planes {
            #expect(copy.floatChannelData![plane] != source.floatChannelData![plane])
            for index in 0..<samplesPerPlane {
                #expect(copy.floatChannelData![plane][index] == source.floatChannelData![plane][index])
            }
        }
        // The source is gone after the callback returns; the copy must not change with it.
        source.floatChannelData![0][100] = 0.987
        #expect(copy.floatChannelData![0][100] != 0.987)
    }

    @Test("An empty buffer list is not copied")
    func emptyList() {
        let source = sine(frames: 512)
        source.frameLength = 0
        #expect(CallAudioTap.copy(source.audioBufferList, format: source.format) == nil)
    }

    @Test("Status codes read as Core Audio writes them, and permission failures are named")
    func errors() {
        #expect(CallAudioTap.describe(kAudioHardwareIllegalOperationError) == "'nope'")
        #expect(CallAudioTap.describe(-50) == "-50")
        #expect(CallAudioTap.mapped("x", kAudioHardwareIllegalOperationError) == .notPermitted)
        #expect(CallAudioTap.mapped("x", kAudioDevicePermissionsError) == .notPermitted)
        #expect(CallAudioTap.mapped("AudioDeviceStart", -50) == .coreAudio("AudioDeviceStart", -50))
        for error in [CallAudioTap.TapError.noMatchingProcess, .notPermitted, .coreAudio("AudioDeviceStart", -50)] {
            #expect(!(error.errorDescription ?? "").isEmpty)
        }
        #expect(CallAudioTap.TapError.notPermitted.errorDescription!.contains("System Audio Recording Only"))
    }

    /// The one HAL call the suite makes. It reads the list of processes Core Audio knows about —
    /// no device is opened, no tap is created and no audio is touched — and asserts only that the
    /// read works, because what is running on the machine is not the test's business.
    @Test("The process list can be read without creating anything")
    func processList() throws {
        let list = try CallAudioTap.audioProcesses()
        #expect(list.allSatisfy { $0.objectID != kAudioObjectUnknown })
    }
}
