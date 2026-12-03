//
//  MeetingRecorder.swift
//  One meeting: the user's microphone and the call's sound, each transcribed live by its own
//  long-lived analyzer and each written to disk.
//
//  Data flow, per track:
//
//      source (mic tap / CallAudioTap IOProc)
//          --cheap enqueue--> track queue: convert -> 100 ms chunks --+--> AsyncStream --> SpeechAnalyzer
//                                                                     +--> AAC file (meeting-aligned)
//      SpeechAnalyzer.results --> MeetingTimeline (analyzer s -> meeting s) --> MeetingTrackEvent
//
//  WHAT IS DIFFERENT FROM DICTATION, AND WHY
//
//  * One analyzer for the whole meeting, not one per utterance. RECON §3 forbids *reusing* an
//    analyzer after it has finished; a meeting never finishes it until the end, so the rule is
//    kept. Whether one analyzer stays healthy over a long stream, and whether three can run at once
//    (two tracks plus a dictation the user starts mid-call), is what `MeetingRecorderSpeechTests`
//    measures — see the numbers that came with this file.
//  * Not `SpeechEngine`'s slot. The engine holds one analyzer at a time, on purpose, for dictation;
//    a meeting that took it would lock the user out of dictating for an hour. The tracks build
//    their own analyzers from the engine's *resolved import pass* (locale reserved, assets
//    checked), configured exactly as `SpeechEngine.build(module:locale:)` configures them.
//  * Its own `AVAudioEngine` for the microphone, never `AudioCapture`, which must stay free for
//    dictation during the call.
//
//  None of the text this produces is logged. Counts and durations only.
//

import AVFoundation
import os
import CoreMedia
import Foundation
import Speech
import Synchronization

// MARK: - Events

/// What a running meeting tells its owner. Delivered from background threads; hop to the main actor
/// before touching `MeetingLiveState`.
public enum MeetingTrackEvent: Sendable, Hashable {
    /// A final result, times in seconds from meeting start (wall clock). A line whose `id` was
    /// already delivered **replaces** that line: the analyzer occasionally re-issues a final for a
    /// range it has already finalized (RECON §4's "dedupe only on exact range equality").
    case line(MeetingLine)
    /// The current provisional tail of a track. `""` clears it. Display only — RECON §4 measured
    /// volatile text materially worse than final text.
    case volatile(MeetingSpeaker, String)
    /// Whether the track has delivered non-silent audio in the last ~3 s.
    case live(MeetingSpeaker, Bool)
    /// A sentence for the UI about one track, or nil to clear it.
    case problem(MeetingSpeaker, String?)
    /// A final result of the second reading, in the meeting's other language
    /// (`MeetingLanguageWatch`). The owner decides what it is: nothing to show while the two
    /// readings run side by side, a line of the transcript once that reading has won. Kept apart
    /// from `.line` for good, so a result in flight when the choice is made cannot be mistaken
    /// for the other reading's.
    case alternateLine(MeetingLine)
    /// The second reading's provisional tail, as `.volatile` is the first's.
    case alternateVolatile(MeetingSpeaker, String)
}

public enum MeetingRecorderError: Error, LocalizedError, Sendable, Hashable {
    /// The meeting's language cannot be transcribed right now; the sentence says why.
    case languageUnavailable(String)
    /// Neither track could start. Both sentences, for the UI.
    case noTrack(me: String, others: String)

    public var errorDescription: String? {
        switch self {
        case .languageUnavailable(let why): why
        case .noTrack(let me, let others): "The meeting could not be recorded. Microphone: \(me) Call audio: \(others)"
        }
    }
}

// MARK: - The meeting clock

/// Seconds since the meeting started, on the host clock audio buffers are stamped with.
///
/// `AVAudioTime.seconds(forHostTime:)` shares its epoch with `DispatchTime.uptimeNanoseconds`
/// (RECON, microphone §"hostTime is ticks"), so the meeting's start is translated onto that clock
/// once, here, and every buffer's own timestamp is measured against it — not the moment the buffer
/// reached a queue, which trails the audio by up to a tap period (100–400 ms).
///
/// Uptime stops while the Mac sleeps; a meeting that spans a sleep would see its later lines
/// shifted earlier by the sleep's length. Not handled — a call does not survive a sleep either.
struct MeetingUptimeClock: Sendable {
    let startUptime: Double

    init(startedAt: Date, now: Date = Date(), uptimeNow: Double = MeetingUptimeClock.uptime()) {
        startUptime = uptimeNow - now.timeIntervalSince(startedAt)
    }

    static func uptime() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    func seconds(hostTime: UInt64) -> Double { AVAudioTime.seconds(forHostTime: hostTime) - startUptime }
    func now() -> Double { Self.uptime() - startUptime }
}

// MARK: - Analyzer time -> meeting time

/// Maps a position in an analyzer's audio (seconds of audio *fed*) to seconds since the meeting
/// started.
///
/// The analyzer's timeline is the audio it was given, back to back. The meeting's is the wall
/// clock. They agree until something interrupts the audio: a pause, a source restarted after a
/// device change, a call app that stopped producing buffers, or the slow drift between an audio
/// device's clock and the host's. So the map is a list of anchors, each saying "analyzer second
/// `a` is meeting second `w`, and time runs at one second per second from here". A new anchor is
/// taken when the audio's own timestamp disagrees with the running prediction by more than
/// `tolerance`, or when the owner says continuity was broken (resume).
///
/// Pure value; the track holds it under a lock.
struct MeetingTimeline: Sendable, Hashable {
    struct Anchor: Sendable, Hashable {
        var analyzer: Double
        var wall: Double
    }

    /// Larger than any jitter a timestamped buffer carries, smaller than a gap worth showing. A
    /// device whose clock runs 0.02 % off the host's drifts 0.25 s in about 20 minutes, and is
    /// re-anchored then.
    static let tolerance = 0.25

    private(set) var anchors: [Anchor] = []
    private var broken = false

    /// Record that the audio at analyzer second `analyzer` was captured at meeting second `wall`.
    mutating func record(analyzer: Double, wall: Double) {
        defer { broken = false }
        guard let last = anchors.last, !broken else {
            anchors.append(Anchor(analyzer: analyzer, wall: wall))
            return
        }
        let predicted = last.wall + (analyzer - last.analyzer)
        if abs(predicted - wall) > Self.tolerance {
            anchors.append(Anchor(analyzer: analyzer, wall: wall))
        }
    }

    /// The next `record` starts a new anchor whatever it says. Called on resume.
    mutating func breakContinuity() { broken = true }

    /// How far before an anchor a position still belongs to it.
    ///
    /// Measured: after a pause, the first word's own time range began 0.06 s *before* the resume
    /// anchor — inside the pause silence, where no word can be — and was stamped 50 s too early,
    /// before the pause. Kept below `MeetingTrack.pauseSilenceSeconds`, so the last word before a
    /// pause can never be pulled forward across it.
    static let snap = 0.3

    /// Meeting seconds for an analyzer position. Before the first anchor the first one is
    /// extrapolated backwards; the result is never negative.
    func wall(forAnalyzer seconds: Double) -> Double {
        guard let first = anchors.first else { return max(0, seconds) }
        // Anchors are appended in analyzer order, so the last one at or before `seconds` governs —
        // or one that starts within `snap` after it. The first anchor never snaps: nothing comes
        // before it to be confused with, and it extrapolates backwards instead.
        var governing = 0
        for index in anchors.indices.dropFirst() where anchors[index].analyzer <= seconds + Self.snap {
            governing = index
        }
        let anchor = anchors[governing]
        let offset = governing == 0 ? seconds - first.analyzer : max(0, seconds - anchor.analyzer)
        return max(0, anchor.wall + offset)
    }
}

// MARK: - Conversion into analyzer-sized chunks

/// Converts whatever a source delivers into the analyzer's format, in chunks of a fixed length.
///
/// Two sources, two shapes: the microphone tap delivers 100–400 ms Float32 buffers (RECON §19) and
/// the process tap's IOProc delivers ~10 ms stereo ones. Both become 16 kHz mono Int16 interleaved
/// (the analyzer's only format, RECON §17) through **one converter per input format**, reused —
/// a converter per buffer resets the resampler and clicks at every boundary. The output is regrouped
/// into `chunkSeconds` chunks so a 10 ms IOProc does not become a hundred analyzer inputs a second.
///
/// Not thread-safe: owned by one track's serial queue.
final class MeetingChunker {
    static let chunkSeconds = 0.1

    let target: AVAudioFormat
    let chunkFrames: AVAudioFrameCount
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var staged: AVAudioPCMBuffer?
    /// Frames produced so far, staged ones included: the analyzer position of the next frame.
    private(set) var framesProduced: Int64 = 0
    private(set) var conversionFailures = 0
    private(set) var formatChanges = 0

    init(target: AVAudioFormat) {
        self.target = target
        chunkFrames = AVAudioFrameCount(max(1, (target.sampleRate * Self.chunkSeconds).rounded()))
    }

    /// Whether chunks can be stitched by byte copy: one plane (mono or interleaved).
    private var stitchable: Bool { target.isInterleaved || target.channelCount == 1 }

    /// Convert one source buffer; returns the chunks it completed (often none).
    func convert(_ source: AVAudioPCMBuffer) -> [AVAudioPCMBuffer] {
        guard source.frameLength > 0 else { return [] }
        // Wider than stereo — a surround output device, a microphone array — is averaged to one
        // channel first: the converter returns silence for it, without an error (`ChannelFold`).
        var buffer = source
        if ChannelFold.needsFold(source.format) {
            guard let mono = ChannelFold.fold(source) else {
                conversionFailures += 1
                return []
            }
            buffer = mono
        }
        if inputFormat != buffer.format {
            inputFormat = buffer.format
            formatChanges += 1
            if buffer.format == target {
                converter = nil
            } else if let made = AVAudioConverter(from: buffer.format, to: target) {
                made.sampleRateConverterQuality = AVAudioQuality.max.rawValue
                // Stereo call audio becomes mono by mixing, not by dropping the right channel.
                made.downmix = true
                converter = made
            } else {
                converter = nil
                inputFormat = nil
                conversionFailures += 1
                return []
            }
        }
        guard let converted = CaptureNode.convert(buffer, converter: converter, target: target) else {
            conversionFailures += 1
            return []
        }
        framesProduced += Int64(converted.frameLength)
        guard stitchable else { return [converted] }
        return stage(converted)
    }

    /// The partial chunk, if any. Called before a pause and at the end.
    func flush() -> AVAudioPCMBuffer? {
        defer { staged = nil }
        guard let staged, staged.frameLength > 0 else { return nil }
        return staged
    }

    /// Advance the analyzer position for frames fed around the chunker (the silence on pause).
    func account(silentFrames: Int64) { framesProduced += silentFrames }

    private func stage(_ converted: AVAudioPCMBuffer) -> [AVAudioPCMBuffer] {
        let bytesPerFrame = Int(target.streamDescription.pointee.mBytesPerFrame)
        var done: [AVAudioPCMBuffer] = []
        var offset: AVAudioFrameCount = 0
        while offset < converted.frameLength {
            if staged == nil {
                staged = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: chunkFrames)
                staged?.frameLength = 0
            }
            guard let chunk = staged,
                  let from = converted.audioBufferList.pointee.mBuffers.mData,
                  let to = chunk.mutableAudioBufferList.pointee.mBuffers.mData else { break }
            let take = min(chunkFrames - chunk.frameLength, converted.frameLength - offset)
            memcpy(to + Int(chunk.frameLength) * bytesPerFrame, from + Int(offset) * bytesPerFrame,
                   Int(take) * bytesPerFrame)
            chunk.frameLength += take
            offset += take
            if chunk.frameLength == chunkFrames {
                done.append(chunk)
                staged = nil
            }
        }
        return done
    }

    /// A buffer of `frames` zeros. Written explicitly: a fresh `AVAudioPCMBuffer` is **not** zeroed
    /// (RECON, 2026-11-28).
    /// A buffer of its own holding the same samples: an analyzer is handed a buffer to keep, so
    /// two analyzers cannot be handed the same one.
    static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        copy.frameLength = buffer.frameLength
        let from = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (source, target) in zip(from, to) {
            guard let bytes = source.mData, let destination = target.mData else { return nil }
            memcpy(destination, bytes, Int(min(source.mDataByteSize, target.mDataByteSize)))
        }
        return copy
    }

    static func silence(format: AVAudioFormat, frames: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        for plane in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
            if let data = plane.mData { memset(data, 0, Int(plane.mDataByteSize)) }
        }
        return buffer
    }
}

// MARK: - The track's file

/// One track written to disk as AAC, aligned to the meeting's clock.
///
/// **Aligned, not merely appended.** A gap in the audio — the time before the source started, a
/// pause, a restarted device — is written as silence, so second *n* of `me.m4a` and of
/// `others.m4a` are the same moment. That is what lets `mixdown` add the two sample by sample, and
/// what makes the after-call pass's times meeting times.
///
/// Owned by one track's serial queue, which is never the IOProc's thread.
final class MeetingTrackWriter {
    let url: URL
    let format: AVAudioFormat
    private var file: AVAudioFile?
    private(set) var framesWritten: Int64 = 0
    private(set) var paddedFrames: Int64 = 0
    private(set) var failures = 0

    init(url: URL, format: AVAudioFormat) throws {
        self.url = url
        self.format = format
        file = try AVAudioFile(
            forWriting: url,
            settings: MeetingRecorder.fileSettings(for: url, sampleRate: format.sampleRate),
            commonFormat: format.commonFormat,
            interleaved: format.isInterleaved
        )
    }

    /// Frames of silence to write before audio captured at `wall` meeting seconds. Zero unless the
    /// file is behind the clock by more than the timeline's own tolerance — so the jitter of
    /// buffer timestamps never inserts clicks of silence into continuous audio.
    static func paddingFrames(framesWritten: Int64, wall: Double, sampleRate: Double) -> Int64 {
        let behind = wall - Double(framesWritten) / sampleRate
        guard behind > MeetingTimeline.tolerance else { return 0 }
        return Int64((behind * sampleRate).rounded())
    }

    func write(_ buffer: AVAudioPCMBuffer, wall: Double) {
        guard let file else { return }
        do {
            var pad = Self.paddingFrames(framesWritten: framesWritten, wall: wall, sampleRate: format.sampleRate)
            paddedFrames += pad
            let second = AVAudioFrameCount(format.sampleRate)
            while pad > 0 {
                let frames = AVAudioFrameCount(min(Int64(second), pad))
                guard let zeros = MeetingChunker.silence(format: format, frames: frames) else { break }
                try file.write(from: zeros)
                framesWritten += Int64(frames)
                pad -= Int64(frames)
            }
            try file.write(from: buffer)
            framesWritten += Int64(buffer.frameLength)
        } catch {
            failures += 1
            if failures == 1 {
                Log.audio.error("meeting track file write failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Silence up to `wall` meeting seconds, so a track that ends muted or paused is as long as the
    /// meeting. Without it the user's track stopped at their last word — measured on a real
    /// 9 min 14 s Teams meeting, 7 min 32 s — and anything laid against the meeting's clock drifted.
    func padToEnd(wall: Double) {
        guard let file else { return }
        var pad = Self.paddingFrames(framesWritten: framesWritten, wall: wall, sampleRate: format.sampleRate)
        paddedFrames += pad
        let second = AVAudioFrameCount(format.sampleRate)
        while pad > 0 {
            let frames = AVAudioFrameCount(min(Int64(second), pad))
            guard let zeros = MeetingChunker.silence(format: format, frames: frames),
                  (try? file.write(from: zeros)) != nil else { break }
            framesWritten += Int64(frames)
            pad -= Int64(frames)
        }
    }

    func close() {
        file?.close()
        file = nil
    }
}

// MARK: - One track

/// Health counters for one track. Logged at the end and read by the gated tests.
struct MeetingTrackStats: Sendable, Hashable {
    var sourceBuffers = 0
    var droppedWhilePaused = 0
    var chunksFed = 0
    var framesFed: Int64 = 0
    var conversionFailures = 0
    var finals = 0
    var revisedFinals = 0
    var emptyFinals = 0
    var volatiles = 0
    /// Seconds of audio fed beyond a final's end at the moment it arrived — how far behind the
    /// analyzer is running. Large and growing means it cannot keep up.
    var maxFinalLag: Double = 0
    var totalFinalLag: Double = 0
    var fileFailures = 0
    var paddedSeconds: Double = 0
}

/// One audio track of a meeting: a converter, a long-lived `SpeechAnalyzer`, a file, and the map
/// from the analyzer's time to the meeting's.
///
/// Factored apart from any device so the gated tests can feed it from a file at many times
/// realtime: `append` takes a buffer and the meeting second it was captured at, and that is all a
/// source has to provide.
///
/// `@unchecked Sendable`: the converter and the writer are touched only on `queue`; everything the
/// results task and the callers' threads share is in `shared`, a `Mutex`.
final class MeetingTrack: @unchecked Sendable {

    let speaker: MeetingSpeaker
    let analyzerFormat: AVAudioFormat
    let fileURL: URL?

    /// Non-silent means an RMS above this. Room tone on the microphones RECON measured sat at
    /// −61…−48 dBFS and speech at −18…−13, so this calls speech and loud rooms live and a quiet
    /// room or a muted call silent. Not measured against a real call.
    static let liveThresholdDBFS: Float = -50
    static let liveWindow: Double = 3
    /// Silence fed on pause, so the speech just before it is finalized as its own line instead of
    /// being glued to whatever is said after the resume.
    static let pauseSilenceSeconds = 1.0

    private struct Shared {
        var open = true
        var timeline = MeetingTimeline()
        var lastLoudUptime: Double?
        var stats = MeetingTrackStats()
        var volatileShown = false
        /// The last few finals' ranges and the ids they were delivered under, for replacement.
        var recentFinals: [(range: CMTimeRange, id: UUID)] = []
        /// Which analyzers are being fed and believed.
        var reading = Reading.main
        /// The track's analyzer time at which the second reading began: its own clock starts at
        /// zero there.
        var alternateOffset = 0.0
        var alternateFinals: [(range: CMTimeRange, id: UUID)] = []
    }

    /// A track is read by its own analyzer, by two side by side while the meeting's language is
    /// being settled, or by the second alone once that one has won.
    enum Reading: Sendable, Hashable {
        case main, both, alternate
    }

    /// The second reading: the same audio through an analyzer in the meeting's other language.
    private struct Alternate {
        let continuation: AsyncStream<AnalyzerInput>.Continuation
        let analyzer: SpeechAnalyzer
        var results: Task<Void, Error>?
    }

    private let shared = Mutex(Shared())
    private let queue: DispatchQueue
    private let chunker: MeetingChunker
    private let writer: MeetingTrackWriter?
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let analyzer: SpeechAnalyzer
    private let resultsTask = Mutex<Task<Void, Error>?>(nil)
    private let alternate = Mutex<Alternate?>(nil)
    private let onEvent: @Sendable (MeetingTrackEvent) -> Void

    private init(
        speaker: MeetingSpeaker, analyzerFormat: AVAudioFormat, fileURL: URL?, writer: MeetingTrackWriter?,
        continuation: AsyncStream<AnalyzerInput>.Continuation, analyzer: SpeechAnalyzer,
        onEvent: @escaping @Sendable (MeetingTrackEvent) -> Void
    ) {
        self.speaker = speaker
        self.analyzerFormat = analyzerFormat
        self.fileURL = fileURL
        self.writer = writer
        self.continuation = continuation
        self.analyzer = analyzer
        self.onEvent = onEvent
        chunker = MeetingChunker(target: analyzerFormat)
        queue = DispatchQueue(label: "com.edict.meeting.\(speaker.rawValue)", qos: .userInitiated)
    }

    /// Build the module and the analyzer, and open the file. Throws before any audio is accepted.
    static func open(
        speaker: MeetingSpeaker,
        module: TranscriptionModule,
        locale: Locale,
        analyzerFormat: AVAudioFormat,
        fileURL: URL?,
        onEvent: @escaping @Sendable (MeetingTrackEvent) -> Void
    ) async throws -> MeetingTrack {
        // `AnalyzerInput(buffer:)` traps on a Float32 buffer (RECON, 2026-11-28). Refuse here, where
        // it is an error, rather than at the first chunk, where it is a crash.
        guard analyzerFormat.commonFormat != .pcmFormatFloat32, analyzerFormat.channelCount > 0 else {
            throw SpeechEngineError.noAudioFormat
        }
        let writer = try fileURL.map { try MeetingTrackWriter(url: $0, format: analyzerFormat) }
        let built = buildModule(module: module, locale: locale, alternate: false)
        // Unbounded: the analyzer runs many times faster than realtime, so the queue stays near
        // empty; if it ever falls behind, holding 32 KB per second is better than RECON §20's
        // `.bufferingNewest`, which would silently delete the *oldest* — already-spoken — audio.
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .unbounded)
        let analyzer = SpeechAnalyzer(
            inputSequence: stream,
            modules: [built.module],
            // Below dictation's `.userInitiated`: when the user dictates mid-call, their dictation
            // is the one waiting on a result, and a meeting track can catch up a second later.
            options: SpeechAnalyzer.Options(priority: .medium, modelRetention: .processLifetime)
        )
        let track = MeetingTrack(
            speaker: speaker, analyzerFormat: analyzerFormat, fileURL: fileURL, writer: writer,
            continuation: continuation, analyzer: analyzer, onEvent: onEvent
        )
        do {
            try await analyzer.prepareToAnalyze(in: analyzerFormat)
        } catch {
            // The analyzer started at init (RECON §3); finish the stream first, then cancel —
            // the order `SpeechEngine.beginSession` uses for a half-built analyzer.
            continuation.finish()
            await analyzer.cancelAndFinishNow()
            writer?.close()
            throw error
        }
        track.resultsTask.withLock { $0 = built.consume(track) }
        Log.stt.info("""
            meeting track \(speaker.rawValue, privacy: .public) open: \
            \(module.rawValue, privacy: .public) \(locale.identifier, privacy: .public)
            """)
        return track
    }

    // MARK: Feeding (any thread)

    /// Hand over one source buffer captured at `meetingSeconds`. Returns at once: the conversion,
    /// the analyzer hand-off and the file write all happen on the track's queue. The buffer must be
    /// one the caller owns and will not touch again.
    func append(_ buffer: AVAudioPCMBuffer, meetingSeconds: Double) {
        let open: Bool = shared.withLock { state in
            if state.open { state.stats.sourceBuffers += 1 } else { state.stats.droppedWhilePaused += 1 }
            return state.open
        }
        guard open else { return }
        let box = BufferBox(buffer)
        queue.async { self.process(box.buffer, wall: meetingSeconds) }
    }

    /// Stop accepting audio. Whatever was in flight is fed, then a second of silence so the last
    /// words before the pause are finalized now.
    func pause() {
        shared.withLock { $0.open = false }
        queue.async {
            self.flushStaged()
            let frames = AVAudioFrameCount(self.analyzerFormat.sampleRate * Self.pauseSilenceSeconds)
            if let zeros = MeetingChunker.silence(format: self.analyzerFormat, frames: frames) {
                self.chunker.account(silentFrames: Int64(frames))
                self.feed(zeros)
            }
        }
    }

    /// Accept audio again. The next buffer re-anchors the timeline, so lines after the resume carry
    /// their real wall-clock times.
    func resume() {
        shared.withLock { state in
            state.timeline.breakContinuity()
            state.open = true
        }
    }

    /// Whether non-silent audio arrived in the last `liveWindow` seconds.
    func isLive(uptime: Double = MeetingUptimeClock.uptime()) -> Bool {
        shared.withLock { state in
            guard state.open, let loud = state.lastLoudUptime else { return false }
            return uptime - loud < Self.liveWindow
        }
    }

    var stats: MeetingTrackStats { shared.withLock { $0.stats } }

    /// Seconds of audio handed to the analyzer so far.
    var fedSeconds: Double { Double(shared.withLock { $0.stats.framesFed }) / analyzerFormat.sampleRate }

    /// Finalize: feed what is staged, close the input, let the analyzer emit its remaining finals,
    /// close the file. RECON §5's order: stop feeding → finish the stream → finalize → await the
    /// results task.
    /// - Parameter endWall: the meeting's end, in meeting seconds. The file is padded to it.
    func finish(endWall: Double? = nil) async -> MeetingTrackStats {
        shared.withLock { $0.open = false }
        await onQueue { self.flushStaged() }
        if let endWall { await onQueue { self.writer?.padToEnd(wall: endWall) } }
        // An analyzer that was retired when the other reading won is already finished.
        if shared.withLock({ $0.reading }) != .alternate {
            continuation.finish()
            do {
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            } catch {
                Log.stt.error("meeting track \(self.speaker.rawValue, privacy: .public) finalize failed: \(String(describing: error), privacy: .public)")
            }
        }
        await drainResults()
        if let second = alternate.withLock({ $0 }) {
            second.continuation.finish()
            do {
                try await second.analyzer.finalizeAndFinishThroughEndOfInput()
            } catch {
                Log.stt.error("meeting track \(self.speaker.rawValue, privacy: .public) second reading finalize failed: \(String(describing: error), privacy: .public)")
            }
            _ = try? await second.results?.value
        }
        await onQueue { self.writer?.close() }
        clearVolatile()
        let stats = finalStats()
        Log.stt.info("""
            meeting track \(self.speaker.rawValue, privacy: .public) finished: \
            fed=\(String(format: "%.1f", Double(stats.framesFed) / self.analyzerFormat.sampleRate), privacy: .public)s \
            finals=\(stats.finals, privacy: .public) revised=\(stats.revisedFinals, privacy: .public) \
            maxLag=\(String(format: "%.2f", stats.maxFinalLag), privacy: .public)s \
            convFail=\(stats.conversionFailures, privacy: .public) fileFail=\(stats.fileFailures, privacy: .public) \
            padded=\(String(format: "%.1f", stats.paddedSeconds), privacy: .public)s
            """)
        return stats
    }

    /// Tear down without waiting for pending finals — for a track that failed to start its source.
    func cancel() async {
        shared.withLock { $0.open = false }
        continuation.finish()
        await analyzer.cancelAndFinishNow()
        await drainResults()
        if let second = alternate.withLock({ value -> Alternate? in defer { value = nil }; return value }) {
            second.continuation.finish()
            await second.analyzer.cancelAndFinishNow()
            _ = try? await second.results?.value
        }
        await onQueue { self.writer?.close() }
    }

    // MARK: The second reading

    /// Start reading the same audio in a second language, beside the first. Its finals arrive as
    /// `.alternateLine` and nothing else of it is reported until `settle(keepAlternate: true)`.
    ///
    /// The second analyzer takes the track's own format: the caller checks that the two modules
    /// agree on it, because one chunker feeds both.
    func openAlternate(module: TranscriptionModule, locale: Locale) async throws {
        guard alternate.withLock({ $0 == nil }), shared.withLock({ $0.reading == .main }) else { return }
        let built = Self.buildModule(module: module, locale: locale, alternate: true)
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .unbounded)
        let analyzer = SpeechAnalyzer(
            inputSequence: stream,
            modules: [built.module],
            options: SpeechAnalyzer.Options(priority: .medium, modelRetention: .processLifetime)
        )
        do {
            try await analyzer.prepareToAnalyze(in: analyzerFormat)
        } catch {
            continuation.finish()
            await analyzer.cancelAndFinishNow()
            throw error
        }
        let results = built.consume(self)
        // On the queue, so no chunk is fed between noting where the second clock starts and
        // starting to feed it.
        await onQueue {
            self.alternate.withLock { $0 = Alternate(continuation: continuation, analyzer: analyzer, results: results) }
            self.shared.withLock { state in
                state.alternateOffset = Double(state.stats.framesFed) / self.analyzerFormat.sampleRate
                state.alternateFinals = []
                state.reading = .both
            }
        }
        Log.stt.info("""
            meeting track \(self.speaker.rawValue, privacy: .public) second reading open: \
            \(module.rawValue, privacy: .public) \(locale.identifier, privacy: .public)
            """)
    }

    /// End the side-by-side reading. Keeping the second retires the first analyzer: from here the
    /// second one's results are the track's lines. Dropping it leaves the track as it was opened.
    func settle(keepAlternate: Bool) async {
        guard shared.withLock({ $0.reading == .both }) else { return }
        if keepAlternate {
            // On the queue, so the switch falls between two chunks and neither analyzer is left
            // holding half of one.
            await onQueue { self.shared.withLock { $0.reading = .alternate } }
            clearVolatile()
            continuation.finish()
            await analyzer.cancelAndFinishNow()
            await drainResults()
        } else {
            await onQueue { self.shared.withLock { $0.reading = .main } }
            guard let second = alternate.withLock({ value -> Alternate? in defer { value = nil }; return value }) else { return }
            second.continuation.finish()
            await second.analyzer.cancelAndFinishNow()
            _ = try? await second.results?.value
        }
    }

    var reading: Reading { shared.withLock { $0.reading } }

    // MARK: The queue

    private func onQueue(_ work: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async {
                work()
                done.resume()
            }
        }
    }

    private func process(_ buffer: AVAudioPCMBuffer, wall: Double) {
        let (rms, _) = audioRMSPeak(buffer)
        let loud = audioDBFS(rms) > Self.liveThresholdDBFS
        let rate = analyzerFormat.sampleRate
        let start = Double(chunker.framesProduced) / rate
        shared.withLock { state in
            state.timeline.record(analyzer: start, wall: wall)
            if loud { state.lastLoudUptime = MeetingUptimeClock.uptime() }
        }
        for chunk in chunker.convert(buffer) {
            feed(chunk)
        }
        shared.withLock { $0.stats.conversionFailures = chunker.conversionFailures }
    }

    private func flushStaged() {
        if let partial = chunker.flush() { feed(partial) }
    }

    /// Yield one analyzer-format chunk and write it at its meeting time.
    private func feed(_ chunk: AVAudioPCMBuffer) {
        let rate = analyzerFormat.sampleRate
        let wall: Double = shared.withLock { state in
            let at = state.timeline.wall(forAnalyzer: Double(state.stats.framesFed) / rate)
            state.stats.framesFed += Int64(chunk.frameLength)
            state.stats.chunksFed += 1
            return at
        }
        writer?.write(chunk, wall: wall)
        let reading = shared.withLock { $0.reading }
        if reading != .main, let copy = MeetingChunker.copy(chunk) {
            let second = alternate.withLock { $0?.continuation }
            second?.yield(AnalyzerInput(buffer: copy))
        }
        if reading != .alternate { continuation.yield(AnalyzerInput(buffer: chunk)) }
    }

    private func finalStats() -> MeetingTrackStats {
        let fileFailures = writer?.failures ?? 0
        let padded = Double(writer?.paddedFrames ?? 0) / analyzerFormat.sampleRate
        return shared.withLock { state in
            state.stats.fileFailures = fileFailures
            state.stats.paddedSeconds = padded
            return state.stats
        }
    }

    private func drainResults() async {
        let task = resultsTask.withLock { $0 }
        do {
            try await task?.value
        } catch {
            Log.stt.error("meeting track \(self.speaker.rawValue, privacy: .public) results failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func clearVolatile() {
        let shown = shared.withLock { state in
            defer { state.volatileShown = false }
            return state.volatileShown
        }
        if shown { onEvent(.volatile(speaker, "")) }
    }

    // MARK: Results

    /// One result from the analyzer. Finals become lines on the meeting's clock; volatiles replace
    /// the tail (RECON §4 — they are cumulative from the last final, never appended).
    func ingest(isFinal: Bool, range: CMTimeRange, text: AttributedString, alternate: Bool = false) {
        let trimmed = String(text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        let rate = analyzerFormat.sampleRate
        let spoken = isFinal ? Self.spokenSpan(of: text) : nil
        var events: [MeetingTrackEvent] = []
        shared.withLock { state in
            // Whose results these are: the track's own, the second reading's while it only
            // listens in, or nobody's — the first analyzer after the second has taken over, and
            // the second after it was dropped.
            let listeningIn = alternate && state.reading == .both
            if alternate ? state.reading == .main : state.reading == .alternate { return }
            func tail(_ text: String) -> MeetingTrackEvent { alternate ? .alternateVolatile(speaker, text) : .volatile(speaker, text) }
            // The second analyzer's clock starts where it was opened.
            let offset = alternate ? state.alternateOffset : 0
            let fed = Double(state.stats.framesFed) / rate - offset
            guard isFinal else {
                guard !listeningIn else { return }
                state.stats.volatiles += 1
                state.volatileShown = !trimmed.isEmpty
                events.append(tail(trimmed))
                return
            }
            if state.volatileShown, !listeningIn {
                state.volatileShown = false
                events.append(tail(""))
            }
            guard !trimmed.isEmpty else {
                if !listeningIn { state.stats.emptyFinals += 1 }
                return
            }
            // The words' own times where the result carries them, the result's range otherwise. Not
            // a refinement: a result's range can begin in the silence before its first word, and
            // when that silence is a pause the range straddles two timeline anchors — measured, a
            // line spoken after a resume at 60 s was stamped as starting before the pause. An
            // invalid range (never observed) is placed at the audio fed so far rather than at 0.
            let startA = spoken?.start ?? (range.start.isNumeric ? range.start.seconds : fed)
            let endA = spoken?.end ?? (range.isValid && range.end.isNumeric ? range.end.seconds : fed)
            if !listeningIn {
                let lag = max(0, fed - endA)
                state.stats.maxFinalLag = max(state.stats.maxFinalLag, lag)
                state.stats.totalFinalLag += lag
            }

            let id: UUID
            let earlier = (alternate ? state.alternateFinals : state.recentFinals).first { CMTimeRangeEqual($0.range, range) }
            if let earlier {
                id = earlier.id
                if !listeningIn { state.stats.revisedFinals += 1 }
            } else {
                id = UUID()
                if !listeningIn { state.stats.finals += 1 }
                if alternate {
                    state.alternateFinals.append((range, id))
                    if state.alternateFinals.count > 16 { state.alternateFinals.removeFirst() }
                } else {
                    state.recentFinals.append((range, id))
                    if state.recentFinals.count > 16 { state.recentFinals.removeFirst() }
                }
            }
            let start = state.timeline.wall(forAnalyzer: startA + offset)
            let end = max(start, state.timeline.wall(forAnalyzer: endA + offset))
            let line = MeetingLine(id: id, speaker: speaker, start: start, end: end, text: trimmed)
            events.append(alternate ? .alternateLine(line) : .line(line))
        }
        for event in events { onEvent(event) }
    }

    /// The analyzer-time span from the first spoken word to the last, from the per-run
    /// `audioTimeRange` attributes both modules deliver when asked for them (RECON §7; on `id_ID`
    /// the dictation module gives time ranges on every run but confidence on none). Nil when no run
    /// carries a time.
    static func spokenSpan(of text: AttributedString) -> (start: Double, end: Double)? {
        var start: Double?
        var end: Double?
        for run in text.runs {
            guard let range = run.attributes[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self],
                  range.start.isNumeric, range.end.isNumeric,
                  !String(text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { continue }
            start = min(start ?? range.start.seconds, range.start.seconds)
            end = max(end ?? range.end.seconds, range.end.seconds)
        }
        guard let start, let end else { return nil }
        return (start, end)
    }

    /// The two transcriber configurations, exactly as `SpeechEngine.build(module:locale:)` makes
    /// them (that one is private to the engine). The explicit initializer is mandatory: every named
    /// preset carries `attributeOptions == []` and therefore no time ranges (RECON §7), and a
    /// meeting line without a time is not placeable.
    private static func buildModule(
        module: TranscriptionModule, locale: Locale, alternate: Bool
    ) -> (module: any SpeechModule, consume: (MeetingTrack) -> Task<Void, Error>) {
        switch module {
        case .dictation:
            let transcriber = DictationTranscriber(
                locale: locale,
                contentHints: [],
                transcriptionOptions: [.punctuation],
                reportingOptions: [.volatileResults],
                attributeOptions: [.transcriptionConfidence, .audioTimeRange]
            )
            // Hoisted out of the task: Swift 6 rejects capturing the module's sequence lazily
            // alongside mutable state (RECON §7).
            let results = transcriber.results
            return (transcriber, { track in
                Task {
                    for try await result in results {
                        track.ingest(isFinal: result.isFinal, range: result.range, text: result.text, alternate: alternate)
                    }
                }
            })
        case .general:
            let transcriber = SpeechTranscriber(
                locale: locale,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults],
                attributeOptions: [.transcriptionConfidence, .audioTimeRange]
            )
            let results = transcriber.results
            return (transcriber, { track in
                Task {
                    for try await result in results {
                        track.ingest(isFinal: result.isFinal, range: result.range, text: result.text, alternate: alternate)
                    }
                }
            })
        }
    }
}

/// Carries a buffer the sender has given up into a `@Sendable` closure.
/// A microphone buffer waiting in the holding buffer, with the meeting time it was captured at.
struct HeldMicBuffer: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    let meetingSeconds: Double
}

private struct BufferBox: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
}

// MARK: - The meeting's microphone

/// The user's microphone for the length of a meeting, on its own `AVAudioEngine`.
///
/// Its own engine because `AudioCapture` belongs to dictation, which must keep working during the
/// call. Two engines on the default input at once is **not measured** here — no test opens a
/// microphone.
final class MeetingMicrophone: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private var observer: NSObjectProtocol?

    /// Start the engine and deliver a copy of every tap buffer with its capture host time.
    ///
    /// `voiceProcessing` turns on Apple's echo canceller, which subtracts what the Mac is playing —
    /// the other people on the call, on speakers — from what the microphone hears. Off by default:
    /// it is unmeasured here, and on macOS it ducks other apps' audio, which this asks to be
    /// minimal.
    func start(
        voiceProcessing: Bool,
        onConfigurationChange: @escaping @Sendable () -> Void,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer, UInt64) -> Void
    ) throws {
        // Checked rather than left to the engine: a denied microphone does not make
        // `engine.start()` fail on every route, and a track of silence is a worse answer than a
        // sentence saying why.
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .denied, .restricted: throw AudioError.microphoneDenied
        default: break
        }
        let input = engine.inputNode
        if voiceProcessing {
            try input.setVoiceProcessingEnabled(true)
            input.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
        }
        let format = input.outputFormat(forBus: 0)
        guard AudioFormats.isUsable(format) else { throw AudioError.noInputDevice }
        // `format: nil` — an explicit format after a device change throws an uncatchable ObjC
        // exception (RECON §18).
        let gain = OSAllocatedUnfairLock(initialState: ArrayMicGain())
        let announced = OSAllocatedUnfairLock(initialState: false)
        input.installTap(onBus: 0, bufferSize: 4800, format: nil) { buffer, when in
            let host = when.isHostTimeValid ? when.hostTime : mach_absolute_time()
            // A microphone another app holds with voice processing arrives as its raw capsules,
            // which a converter turns into silence. Folded here, so the silence watch, the holding
            // buffer, the file and the transcriber all get one audible channel. See `ChannelFold`.
            if ChannelFold.needsFold(buffer.format) {
                let lift = gain.withLock { $0.next(peak: ChannelFold.foldedPeak(buffer)) }
                guard let mono = ChannelFold.fold(buffer, gain: lift) else { return }
                if announced.withLock({ seen in defer { seen = true }; return !seen }) {
                    Log.audio.notice("meeting microphone arrives as \(buffer.format.channelCount, privacy: .public) channels; folding them to one")
                }
                onBuffer(mono, host)
                return
            }
            // A copy, never the tap's own buffer (RECON, "COPY QUESTION").
            guard let copy = CaptureNode.deepCopy(buffer) else { return }
            onBuffer(copy, host)
        }
        // The typed constant: the hand-typed string never fires (RECON §18).
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { _ in onConfigurationChange() }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            stop()
            throw AudioError.engineStartFailed(String(describing: error))
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

// MARK: - The recorder

/// Runs one meeting: the user's microphone (track `.me`) and the call's sound (track `.others`),
/// each converted, transcribed live by its own long-lived analyzer, and written to `me.m4a` /
/// `others.m4a` in `folder`.
public actor MeetingRecorder {

    public static let fileNames: [MeetingSpeaker: String] = [.me: "me.m4a", .others: "others.m4a"]

    private let engine: SpeechEngine
    private let localeIdentifier: String
    /// The user's other language, read beside `localeIdentifier` while the meeting opens. `nil`
    /// when there is none to compare with.
    private let alternateLocaleIdentifier: String?
    /// Whether any track has a second reading running.
    public private(set) var readingBoth = false
    private let callSource: CallAudioTap.Source
    private let folder: URL
    private let clock: MeetingUptimeClock
    private let echoCancellation: Bool
    private let onEvent: @Sendable (MeetingTrackEvent) -> Void

    private var tracks: [MeetingSpeaker: MeetingTrack] = [:]
    private var microphone: MeetingMicrophone?
    private var tap: CallAudioTap?
    private var paused = false
    private var stopped = false
    /// Whether the user's voice may be recorded now — false while they are muted in the call app,
    /// muted on the board, or Edict cannot tell. See `MeetingMicPolicy`.
    private var recordingMe: Bool
    /// The microphone's audio waits here for a second before it reaches the track, so the words
    /// spoken just before a mute is noticed can be discarded. Shared with the tap callback, hence the
    /// mutex rather than actor state.
    private let micHold: OSAllocatedUnfairLock<MicHoldingBuffer<HeldMicBuffer>>
    private var liveTask: Task<Void, Never>?
    /// Watches the microphone for digital silence. Fed from the tap callback, hence the lock.
    private let micSilence = OSAllocatedUnfairLock(initialState: MicSilenceWatch(openedAt: 0))
    /// Whether the microphone runs through voice processing now. Starts as `echoCancellation`; a
    /// silent microphone is reopened with it flipped every second attempt (`checkMicSilence`).
    private var micVoiceProcessing: Bool
    private var reportedLive: [MeetingSpeaker: Bool] = [:]
    /// The call app had no audio process yet when the meeting started. Its track is open and the
    /// tap is retried every `waitingRetry` until it appears — a meeting started a moment before
    /// joining the call should not lose the call.
    private var waitingForCall = false
    private var lastCallAttempt = Date.distantPast
    static let waitingRetry: TimeInterval = 5

    /// - Parameter echoCancellation: run the microphone through Apple's voice processing, so a user
    ///   on speakers does not have the others' voices transcribed as their own. Off by default and
    ///   unmeasured; see `MeetingMicrophone.start`.
    /// - Parameter alternateLocaleIdentifier: a second language to read the opening in as well,
    ///   so `MeetingLanguageWatch` can tell which one the meeting is in.
    public init(
        engine: SpeechEngine, localeIdentifier: String, alternateLocaleIdentifier: String? = nil,
        callSource: CallAudioTap.Source, folder: URL,
        startedAt: Date, echoCancellation: Bool = false, recordMeAtStart: Bool = true,
        onEvent: @escaping @Sendable (MeetingTrackEvent) -> Void
    ) {
        self.alternateLocaleIdentifier = alternateLocaleIdentifier
        self.recordingMe = recordMeAtStart
        var hold = MicHoldingBuffer<HeldMicBuffer>(delay: Self.micHoldSeconds)
        if !recordMeAtStart { hold.close() }
        self.micHold = OSAllocatedUnfairLock(initialState: hold)
        self.engine = engine
        self.localeIdentifier = localeIdentifier
        self.callSource = callSource
        self.folder = folder
        self.clock = MeetingUptimeClock(startedAt: startedAt)
        self.echoCancellation = echoCancellation
        self.micVoiceProcessing = echoCancellation
        self.onEvent = onEvent
    }

    /// Returns audio file names (inside `folder`) per track. A track that cannot start (e.g. call
    /// audio not permitted) reports `.problem` and the meeting continues on the other track; throws
    /// only if BOTH fail.
    public func start() async throws -> [MeetingSpeaker: String] {
        // The import pass: `SpeechTranscriber` where the language allows and its model is on disk
        // (measured 4.2 % word error against 10.1 % on a long file), `DictationTranscriber`
        // otherwise — Indonesian always. Never a different *language*.
        let resolution = await engine.resolveImportPass(preferGeneral: true, localeIdentifier: localeIdentifier)
        guard let pass = resolution.pass else {
            throw MeetingRecorderError.languageUnavailable(resolution.reason ?? "The language is not available.")
        }
        guard let format = await engine.bestAudioFormat(for: pass) ?? AudioFormats.analyzerFallback() else {
            throw MeetingRecorderError.languageUnavailable("The speech model reported no audio format.")
        }
        let locale = Locale(identifier: pass.canonicalIdentifier)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        var reasons: [MeetingSpeaker: String] = [:]
        for speaker in [MeetingSpeaker.me, .others] {
            do {
                let track = try await MeetingTrack.open(
                    speaker: speaker, module: pass.module, locale: locale, analyzerFormat: format,
                    fileURL: folder.appendingPathComponent(Self.fileNames[speaker]!), onEvent: onEvent
                )
                do {
                    try startSource(for: speaker, track: track)
                    tracks[speaker] = track
                } catch CallAudioTap.TapError.noMatchingProcess where speaker == .others {
                    tracks[speaker] = track
                    waitingForCall = true
                    lastCallAttempt = Date()
                    onEvent(.problem(.others, CallAudioTap.TapError.noMatchingProcess.errorDescription))
                } catch {
                    await track.cancel()
                    try? FileManager.default.removeItem(at: folder.appendingPathComponent(Self.fileNames[speaker]!))
                    throw error
                }
            } catch {
                let sentence = Self.sentence(for: error, speaker: speaker)
                reasons[speaker] = sentence
                onEvent(.problem(speaker, sentence))
                Log.audio.error("meeting track \(speaker.rawValue, privacy: .public) did not start: \(String(describing: error), privacy: .public)")
            }
        }
        guard !tracks.isEmpty else {
            throw MeetingRecorderError.noTrack(me: reasons[.me] ?? "", others: reasons[.others] ?? "")
        }
        await openSecondReading(format: format)
        startLivenessPoll()
        Log.audio.info("meeting recording started: \(self.tracks.count, privacy: .public) tracks, \(pass.module.rawValue, privacy: .public)")
        return tracks.keys.reduce(into: [:]) { $0[$1] = Self.fileNames[$1] }
    }

    /// Read every track in the other language as well, where that language can be read without a
    /// download and its model takes the same audio format. A meeting whose second reading cannot
    /// start is simply read in one language, as before.
    private func openSecondReading(format: AVAudioFormat) async {
        guard let other = alternateLocaleIdentifier else { return }
        let resolution = await engine.resolveImportPass(preferGeneral: true, localeIdentifier: other)
        guard let pass = resolution.pass else {
            Log.audio.notice("meeting: no second reading — the other language is not available")
            return
        }
        guard let otherFormat = await engine.bestAudioFormat(for: pass), otherFormat == format else {
            Log.audio.notice("meeting: no second reading — the two languages' models want different audio formats")
            return
        }
        let locale = Locale(identifier: pass.canonicalIdentifier)
        for track in tracks.values {
            do {
                try await track.openAlternate(module: pass.module, locale: locale)
                readingBoth = true
            } catch {
                Log.audio.error("meeting: second reading did not start: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// End the side-by-side reading on every track: the second language takes over, or is dropped.
    public func settleLanguage(keepAlternate: Bool) async {
        guard readingBoth else { return }
        readingBoth = false
        // After `stop` both analyzers have finished and there is nothing left to retire: the
        // owner already has every line of both readings and keeps the one it chose.
        guard !stopped else { return }
        for track in tracks.values { await track.settle(keepAlternate: keepAlternate) }
        Log.audio.notice("meeting language settled: \(keepAlternate ? "the second reading took over" : "kept", privacy: .public)")
    }

    /// Stop feeding and writing. The microphone and the tap are closed, so the menu-bar indicators
    /// go out while paused. Times stay wall-clock correct after `resume`.
    public func pause() {
        guard !paused, !stopped else { return }
        paused = true
        stopSources()
        releaseHeldMicrophone()
        for (speaker, track) in tracks where speaker != .me || recordingMe { track.pause() }
        for speaker in tracks.keys { report(live: false, for: speaker) }
    }

    public func resume() {
        guard paused, !stopped else { return }
        paused = false
        for (speaker, track) in tracks {
            if speaker != .me || recordingMe { track.resume() }
            do {
                try startSource(for: speaker, track: track)
                if speaker == .others { waitingForCall = false }
                onEvent(.problem(speaker, nil))
            } catch CallAudioTap.TapError.noMatchingProcess where speaker == .others {
                waitingForCall = true
                lastCallAttempt = Date()
                onEvent(.problem(.others, CallAudioTap.TapError.noMatchingProcess.errorDescription))
            } catch {
                onEvent(.problem(speaker, Self.sentence(for: error, speaker: speaker)))
            }
        }
    }

    /// Finalize both analyzers (emitting their remaining finals) and close the files.
    public func stop() async {
        guard !stopped else { return }
        stopped = true
        liveTask?.cancel()
        liveTask = nil
        stopSources()
        releaseHeldMicrophone()
        let running = tracks
        let end = clock.now()
        await withTaskGroup(of: Void.self) { group in
            for track in running.values {
                group.addTask { _ = await track.finish(endWall: end) }
            }
        }
        for speaker in running.keys { report(live: false, for: speaker) }
    }

    // MARK: Sources

    private func startSource(for speaker: MeetingSpeaker, track: MeetingTrack) throws {
        let clock = self.clock
        switch speaker {
        case .me:
            let mic = MeetingMicrophone()
            let silence = micSilence
            let onEvent = self.onEvent
            silence.withLock { $0.opened(at: clock.now()) }
            try mic.start(
                voiceProcessing: micVoiceProcessing,
                onConfigurationChange: { [weak self] in
                    // Never rebuild inside the handler: AVAudioEngine's own queue would deadlock on
                    // its teardown (RECON §18). Bounce to the actor.
                    Task { await self?.microphoneChanged() }
                },
                onBuffer: { [micHold] buffer, host in
                    let at = clock.seconds(hostTime: host)
                    let peak = MicSilenceWatch.peak(
                        of: buffer.floatChannelData?[0], count: Int(buffer.frameLength))
                    if silence.withLock({ $0.heard(peak: peak, at: at) }) {
                        onEvent(.problem(.me, nil))
                        Log.audio.notice("meeting microphone has sound again after a silent stretch")
                    }
                    let held = HeldMicBuffer(buffer: buffer, meetingSeconds: at)
                    let ready = micHold.withLock { $0.push(held, at: at) }
                    for held in ready { track.append(held.buffer, meetingSeconds: held.meetingSeconds) }
                }
            )
            microphone = mic
        case .others:
            let tap = CallAudioTap(source: callSource)
            try tap.start(onTimedBuffer: { buffer, host in
                track.append(buffer, meetingSeconds: clock.seconds(hostTime: host))
            })
            self.tap = tap
        }
    }

    // MARK: The user's voice

    /// Twice the controller's mute poll (0.5 s), so a mute noticed one poll late still catches
    /// everything said after it.
    static let micHoldSeconds = 1.0

    /// Start or stop recording the user's voice — to follow the call app's mute, the board's MUTE
    /// ME key, or an unreadable mute state.
    ///
    /// Stopping discards whatever the holding buffer still has (up to `micHoldSeconds` of audio
    /// captured before this call), then closes the track the way a pause does: the words already
    /// heard are finalized and the file is padded with silence until the user is recorded again.
    public func setRecordingMe(_ on: Bool) {
        guard on != recordingMe, !stopped else { return }
        recordingMe = on
        let track = tracks[.me]
        if on {
            micHold.withLock { $0.open() }
            if !paused { track?.resume() }
        } else {
            let dropped = micHold.withLock { $0.close() }
            if !paused { track?.pause() }
            report(live: false, for: .me)
            Log.audio.notice("meeting: not recording the user; \(dropped, privacy: .public) held buffers discarded")
        }
    }

    /// Hand the track what the holding buffer has, at a pause or the end, if the user may be
    /// recorded. Discards it otherwise.
    private func releaseHeldMicrophone() {
        let held = micHold.withLock { $0.drain() }
        guard let track = tracks[.me] else { return }
        for buffer in held { track.append(buffer.buffer, meetingSeconds: buffer.meetingSeconds) }
    }

    private func stopSources() {
        microphone?.stop()
        microphone = nil
        tap?.stop()
        tap = nil
    }

    /// The input device changed (AirPods connected, a USB mic unplugged). The old engine has
    /// stopped itself; build a new one on the new default device. The track keeps its analyzer —
    /// its chunker rebuilds the converter when it sees the new format, and the timeline re-anchors
    /// on the gap.
    private func microphoneChanged() {
        guard !paused, !stopped, let track = tracks[.me] else { return }
        microphone?.stop()
        microphone = nil
        do {
            try startSource(for: .me, track: track)
            Log.audio.notice("meeting microphone rebuilt after a device change")
        } catch {
            onEvent(.problem(.me, Self.sentence(for: error, speaker: .me)))
        }
    }

    // MARK: A silent microphone

    static let silentMicSentence = "Your microphone is giving Edict only silence — another app, such "
        + "as a WhatsApp call, may be holding it. Edict reopened it and keeps trying; your side may be "
        + "missing from this stretch of the recording."

    /// Reopen a microphone that has delivered only digital silence for `MicSilenceWatch.restartAfter`.
    ///
    /// The first reopening keeps the current settings; every second one flips voice processing, the
    /// mode a call app holds the microphone in. Whether either brings the sound back while another app
    /// holds the microphone is **not measured** — it needs a live WhatsApp call.
    private func checkMicSilence() {
        guard microphone != nil, let track = tracks[.me] else { return }
        let now = clock.now()
        guard micSilence.withLock({ $0.shouldRestart(now: now) }) else { return }
        let attempt = micSilence.withLock { $0.restarts }
        micVoiceProcessing = attempt.isMultiple(of: 2) ? !echoCancellation : echoCancellation
        onEvent(.problem(.me, Self.silentMicSentence))
        microphone?.stop()
        microphone = nil
        do {
            try startSource(for: .me, track: track)
            Log.audio.notice("meeting microphone reopened after silence, attempt \(attempt, privacy: .public), voice processing \(self.micVoiceProcessing, privacy: .public)")
        } catch {
            onEvent(.problem(.me, Self.sentence(for: error, speaker: .me)))
        }
    }

    // MARK: Liveness

    private func startLivenessPoll() {
        liveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                // A recorder dropped without `stop()` ends the loop rather than leaving it to tick
                // for the life of the process.
                guard let self else { return }
                await self.pollLiveness()
            }
        }
    }

    private func pollLiveness() {
        guard !paused, !stopped else { return }
        checkMicSilence()
        if waitingForCall, tap == nil, let track = tracks[.others],
           Date().timeIntervalSince(lastCallAttempt) >= Self.waitingRetry {
            lastCallAttempt = Date()
            do {
                try startSource(for: .others, track: track)
                waitingForCall = false
                onEvent(.problem(.others, nil))
                Log.audio.info("meeting call audio found after waiting")
            } catch CallAudioTap.TapError.noMatchingProcess {
                // Still not there; the sentence is already showing.
            } catch {
                waitingForCall = false
                onEvent(.problem(.others, Self.sentence(for: error, speaker: .others)))
            }
        }
        let now = MeetingUptimeClock.uptime()
        for (speaker, track) in tracks { report(live: track.isLive(uptime: now), for: speaker) }
    }

    private func report(live: Bool, for speaker: MeetingSpeaker) {
        guard reportedLive[speaker] != live else { return }
        reportedLive[speaker] = live
        onEvent(.live(speaker, live))
    }

    private static func sentence(for error: Error, speaker: MeetingSpeaker) -> String {
        if let tap = error as? CallAudioTap.TapError, let text = tap.errorDescription { return text }
        if let audio = error as? AudioError {
            switch audio {
            case .microphoneDenied:
                return "Edict is not allowed to use the microphone. Turn it on in System Settings › Privacy & Security › Microphone."
            case .noInputDevice:
                return "There is no microphone to record from."
            case .engineStartFailed, .converterUnavailable:
                return "The microphone could not be started."
            }
        }
        let what = speaker == .me ? "Your microphone" : "The call's sound"
        return "\(what) could not be transcribed: \((error as? LocalizedError)?.errorDescription ?? String(describing: error))"
    }

    // MARK: - Files

    /// Settings for a file by its extension: AAC for `m4a`/`mp4`/`aac`, 16-bit PCM otherwise.
    /// Mono at the given rate either way — a meeting track is one voice source and the analyzer's
    /// 16 kHz is all the after-call pass needs.
    static func fileSettings(for url: URL, sampleRate: Double) -> [String: Any] {
        switch url.pathExtension.lowercased() {
        case "m4a", "mp4", "aac":
            return [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1,
            ]
        default:
            return [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
            ]
        }
    }

    /// Mix both tracks into one mono file for the after-call accurate pass.
    ///
    /// Sample by sample from the start: the tracks are written aligned to the meeting's clock
    /// (`MeetingTrackWriter`), so no offset is needed. Summed rather than averaged — two people
    /// rarely talk over each other, and halving every lone voice would only make the pass's job
    /// harder — and clamped where they do. The output runs as long as the longest input, at the
    /// highest input rate, and is streamed a second at a time, so an hour costs no more memory than
    /// a minute.
    public static func mixdown(_ files: [URL], to output: URL) async throws {
        let inputs = try files.map { try MixInput(url: $0) }
        let rate = inputs.map(\.file.fileFormat.sampleRate).max() ?? 16_000
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
            throw AudioError.converterUnavailable
        }
        for input in inputs { try input.prepare(target: mono) }
        let out = try AVAudioFile(
            forWriting: output, settings: fileSettings(for: output, sampleRate: rate),
            commonFormat: .pcmFormatFloat32, interleaved: false
        )
        defer { out.close() }
        let chunk = Int(rate)
        var written = 0
        while true {
            try Task.checkCancellation()
            for input in inputs { try input.fill(to: chunk) }
            let frames = min(chunk, inputs.map(\.pending.count).max() ?? 0)
            guard frames > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(frames)),
                  let samples = buffer.floatChannelData?[0] else { break }
            buffer.frameLength = AVAudioFrameCount(frames)
            for index in 0..<frames { samples[index] = 0 }
            for input in inputs {
                let take = min(frames, input.pending.count)
                for index in 0..<take { samples[index] += input.pending[index] }
                input.pending.removeFirst(take)
            }
            for index in 0..<frames { samples[index] = min(1, max(-1, samples[index])) }
            try out.write(from: buffer)
            written += frames
        }
        Log.audio.info("meeting mixdown: \(inputs.count, privacy: .public) tracks, \(String(format: "%.1f", Double(written) / rate), privacy: .public)s")
    }
}

/// One input of `mixdown`: a file, a converter to mono at the output rate, and the samples converted
/// but not yet mixed.
private final class MixInput: @unchecked Sendable {
    let file: AVAudioFile
    var pending: [Float] = []
    private var converter: AVAudioConverter?
    private var target: AVAudioFormat?
    private var finished = false

    init(url: URL) throws { file = try AVAudioFile(forReading: url) }

    func prepare(target: AVAudioFormat) throws {
        guard let converter = AVAudioConverter(from: file.processingFormat, to: target) else {
            throw AudioError.converterUnavailable
        }
        converter.downmix = true
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        self.converter = converter
        self.target = target
    }

    /// Convert until `count` samples are pending or the file is done. The converter pulls from the
    /// file itself, so its resampler sees one continuous stream and is flushed at the end.
    func fill(to count: Int) throws {
        guard let converter, let target else { return }
        let file = self.file
        let source = FileFeed(file: file)
        while !finished, pending.count < count {
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 8192) else { return }
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { packets, status in
                source.next(packets, status)
            }
            if let error { throw error }
            if out.frameLength > 0, let data = out.floatChannelData?[0] {
                pending.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
            }
            if status == .endOfStream || status == .error || (out.frameLength == 0 && source.exhausted) {
                finished = true
            }
        }
    }
}

/// The converter's input block for `MixInput`. `@Sendable` because `AVAudioConverterInputBlock` is
/// (RECON §17); it is called synchronously inside `convert`, so the box is race-free.
private final class FileFeed: @unchecked Sendable {
    let file: AVAudioFile
    private(set) var exhausted = false

    init(file: AVAudioFile) { self.file = file }

    func next(_ packets: AVAudioPacketCount, _ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        guard !exhausted,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: max(packets, 1024)) else {
            status.pointee = .endOfStream
            return nil
        }
        do {
            try file.read(into: buffer, frameCount: max(packets, 1024))
        } catch {
            exhausted = true
            status.pointee = .endOfStream
            return nil
        }
        guard buffer.frameLength > 0 else {
            exhausted = true
            status.pointee = .endOfStream
            return nil
        }
        status.pointee = .haveData
        return buffer
    }
}
