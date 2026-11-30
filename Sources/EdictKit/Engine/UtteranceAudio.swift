import AVFoundation
import Foundation
import Speech

/// The samples of one dictation, held in memory and nowhere else.
///
/// ## Why Edict keeps audio at all, after saying it never does
///
/// The worst failure in the design is an Indonesian sentence handed to the English model. It does
/// not fail — it comes back as fluent English nonsense (RECON amendment 45) — and by the time the
/// user reads it the audio is gone, so the only repair is to say the whole thing again. Handy and
/// Wispr Flow solve that by writing a recording of every dictation to disk. This solves it without
/// the recording: the last utterance stays in RAM, at 32 KB per second, until the next one replaces
/// it or the app quits. Nothing is written, nothing is logged, and there is no file to find later.
///
/// The cost is bounded: `maxSeconds` of 16 kHz mono Int16 is under 20 MB, and a dictation that
/// long has only its beginning kept — flagged, so nothing built on it pretends otherwise.
///
/// Isolation: `@MainActor`. It is filled from `DictationController`'s feed loop, which already
/// runs there, a few thousand samples at a time.
@MainActor
final class UtteranceAudio {

    /// The ceiling on what is kept. Matches the longest recording a double-tap lock allows.
    static let maxSeconds: Double = 600

    private(set) var samples: [Int16] = []
    private(set) var sampleRate: Double = 0
    /// True when the recording outran `maxSeconds` and the tail was not kept.
    private(set) var truncated = false
    /// False when a buffer arrived in a format this cannot hold — not 16-bit mono. The whole
    /// utterance is then unusable, because a gap in the middle would be transcribed as a jump.
    private(set) var usable = true

    var duration: TimeInterval { sampleRate > 0 ? Double(samples.count) / sampleRate : 0 }
    var isEmpty: Bool { samples.isEmpty }

    func append(_ input: AnalyzerInput) {
        // RECON amendment 46: `AnalyzerInput.buffer` builds a fresh buffer on every access. Bind it
        // once and read through the binding, or the samples are read from freed memory.
        append(buffer: input.buffer)
    }

    /// The same, from a buffer. Separate so the format check can be tested: `AnalyzerInput` itself
    /// traps when built from a Float32 buffer (measured — `AnalyzerInput.data(from:)`), so a wrong
    /// format cannot be put through the method above even in a test.
    func append(buffer: AVAudioPCMBuffer) {
        guard usable else { return }
        guard buffer.format.commonFormat == .pcmFormatInt16,
              buffer.format.channelCount == 1,
              let channel = buffer.int16ChannelData else {
            usable = false
            samples.removeAll(keepingCapacity: false)
            return
        }
        if sampleRate == 0 { sampleRate = buffer.format.sampleRate }
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return }
        let limit = Int(Self.maxSeconds * sampleRate)
        let room = limit - samples.count
        guard room > 0 else { truncated = true; return }
        let take = min(room, frames)
        samples.append(contentsOf: UnsafeBufferPointer(start: channel[0], count: take))
        if take < frames { truncated = true }
    }

    /// A value copy that can leave the main actor.
    var snapshot: Recording? {
        guard usable, !samples.isEmpty, sampleRate > 0 else { return nil }
        return Recording(samples: samples, sampleRate: sampleRate, truncated: truncated)
    }

    /// The samples, as something `Sendable`.
    struct Recording: Sendable {
        var samples: [Int16]
        var sampleRate: Double
        var truncated: Bool

        var duration: TimeInterval { Double(samples.count) / sampleRate }

        /// Replay the recording as the stream a speech session reads, in `format`.
        ///
        /// One-second buffers, all queued at once: buffered audio is consumed at 45–48 times
        /// realtime (RECON amendment 45), so pacing it would only add the wait back.
        ///
        /// - Returns: `nil` when `format` is not the 16-bit mono shape the samples are in. A
        ///   sample-rate difference is refused too — resampling here would be a second converter
        ///   with none of the first one's measurements behind it.
        func stream(format: AVAudioFormat) -> AsyncStream<AnalyzerInput>? {
            guard format.commonFormat == .pcmFormatInt16, format.channelCount == 1,
                  format.sampleRate == sampleRate else { return nil }
            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .unbounded)
            let chunk = Int(sampleRate)
            var offset = 0
            while offset < samples.count {
                let count = min(chunk, samples.count - offset)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                      let channel = buffer.int16ChannelData else { break }
                buffer.frameLength = AVAudioFrameCount(count)
                samples.withUnsafeBufferPointer { source in
                    channel[0].update(from: source.baseAddress! + offset, count: count)
                }
                continuation.yield(AnalyzerInput(buffer: buffer))
                offset += count
            }
            continuation.finish()
            return stream
        }
    }
}
