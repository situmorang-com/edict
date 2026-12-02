@preconcurrency import AVFoundation
import Testing
@testable import EdictKit

/// The microphone as it arrives while another app holds it with voice processing: three discrete
/// channels (RECON, "The microphone during a call that uses voice processing").
private func arrayFormat(channels: UInt32 = 3, rate: Double = 96_000) -> AVAudioFormat {
    let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels)!
    return AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: false, channelLayout: layout)
}

/// A 440 Hz tone of `amplitude` on every channel.
private func tone(_ format: AVAudioFormat, frames: Int, amplitude: Float, startFrame: Int = 0) -> AVAudioPCMBuffer {
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    for channel in 0..<Int(format.channelCount) {
        for frame in 0..<frames {
            buffer.floatChannelData![channel][frame] =
                amplitude * sin(2 * .pi * 440 * Float(startFrame + frame) / Float(format.sampleRate))
        }
    }
    return buffer
}

private func peak(_ buffer: AVAudioPCMBuffer) -> Int {
    guard let samples = buffer.int16ChannelData?[0] else { return -1 }
    return (0..<Int(buffer.frameLength)).reduce(0) { max($0, abs(Int(samples[$1]))) }
}

@Suite("Folding a microphone array to one channel")
struct ChannelFoldTests {

    private let analyzer = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!

    @Test("Only what is wider than stereo is folded")
    func which() {
        #expect(ChannelFold.needsFold(arrayFormat()))
        #expect(ChannelFold.needsFold(arrayFormat(channels: 9, rate: 48_000)))
        let mono = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let stereo = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        #expect(!ChannelFold.needsFold(mono) && !ChannelFold.needsFold(stereo))
        #expect(ChannelFold.folded(mono) == mono)
        let folded = ChannelFold.folded(arrayFormat())
        #expect(folded.channelCount == 1 && folded.sampleRate == 96_000 && folded.commonFormat == .pcmFormatFloat32)
    }

    @Test("The fold averages the channels, applies the gain and stays inside ±1")
    func average() throws {
        let format = arrayFormat()
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4)!
        buffer.frameLength = 4
        for (channel, value) in [Float(0.03), 0.06, 0.09].enumerated() {
            for frame in 0..<4 { buffer.floatChannelData![channel][frame] = frame == 3 ? -value : value }
        }
        #expect(abs(ChannelFold.foldedPeak(buffer) - 0.06) < 1e-6)
        let plain = try #require(ChannelFold.fold(buffer))
        #expect(plain.format.channelCount == 1 && plain.frameLength == 4)
        #expect(abs(plain.floatChannelData![0][0] - 0.06) < 1e-6 && abs(plain.floatChannelData![0][3] + 0.06) < 1e-6)
        let lifted = try #require(ChannelFold.fold(buffer, gain: 10))
        #expect(abs(lifted.floatChannelData![0][0] - 0.6) < 1e-5)
        let clipped = try #require(ChannelFold.fold(buffer, gain: 100))
        #expect(clipped.floatChannelData![0][0] == 1 && clipped.floatChannelData![0][3] == -1)
    }

    @Test("A three-channel microphone reaches the analyzer as sound, not as silence")
    func throughTheChunker() {
        let format = arrayFormat()
        let chunker = MeetingChunker(target: analyzer)
        var chunks: [AVAudioPCMBuffer] = []
        for index in 0..<10 { chunks += chunker.convert(tone(format, frames: 9600, amplitude: 0.25, startFrame: index * 9600)) }
        #expect(chunker.conversionFailures == 0)
        #expect(chunks.count >= 9)
        // 0.25 is about 8 192 in Int16. Before the fold this path produced frames of exact zero.
        let loudest = chunks.dropFirst().map(peak).max() ?? 0
        #expect(loudest > 7_000 && loudest < 9_000, "peak \(loudest)")
    }

    @Test("The lift is 20 dB, never clips, and climbs back slowly")
    func gain() {
        var gain = ArrayMicGain()
        #expect(gain.next(peak: 0.001) == 10)
        #expect(gain.next(peak: 0) == 10)
        // A loud buffer gets only what fits under the ceiling, at once.
        let loud = gain.next(peak: 0.3)
        #expect(abs(loud - 3) < 1e-5 && loud * 0.3 <= ArrayMicGain.ceiling + 1e-6)
        // Then 5 % a buffer back towards the most.
        #expect(abs(gain.next(peak: 0.001) - 3.15) < 1e-4)
        for _ in 0..<40 { _ = gain.next(peak: 0.001) }
        #expect(gain.gain == 10)
        // Real levels on a wide interface are turned down, not flattened.
        #expect(abs(gain.next(peak: 1.8) - 0.5) < 1e-5)
    }
}

/// The app's own meeting microphone, opened for three seconds, in numbers only.
///
///     EDICT_MIC_TESTS=1 swift test --filter MeetingMicrophoneLive
///
/// Opens the real microphone, so it is gated and needs the permission. Run it once with the
/// microphone free and once while another process holds it with voice processing (a call, or an
/// `AVAudioEngine` with `setVoiceProcessingEnabled(true)`): the second is the case that used to be
/// recorded as silence. Stores nothing and prints levels, never audio.
@Suite("Meeting microphone — live", .enabled(if: ProcessInfo.processInfo.environment["EDICT_MIC_TESTS"] == "1"), .serialized)
struct MeetingMicrophoneLiveTests {

    private final class Heard: @unchecked Sendable {
        let lock = NSLock()
        var buffers: [AVAudioPCMBuffer] = []
    }

    @Test("What the microphone delivers survives conversion to the analyzer's format", .timeLimit(.minutes(1)))
    func survivesConversion() async throws {
        let heard = Heard()
        let microphone = MeetingMicrophone()
        try microphone.start(voiceProcessing: false, onConfigurationChange: {}, onBuffer: { buffer, _ in
            heard.lock.lock(); heard.buffers.append(buffer); heard.lock.unlock()
        })
        try await Task.sleep(for: .seconds(3))
        microphone.stop()

        let buffers = heard.lock.withLock { heard.buffers }
        let first = try #require(buffers.first)
        #expect(first.format.channelCount <= 2, "the tap hands on at most two channels")
        let analyzer = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
        let chunker = MeetingChunker(target: analyzer)
        let chunks = buffers.flatMap { chunker.convert($0) }
        let loudest = chunks.map(peak).max() ?? 0
        let raw = buffers.map { MicSilenceWatch.peak(of: $0.floatChannelData?[0], count: Int($0.frameLength)) }.max() ?? 0
        print("MIC delivered \(first.format.channelCount) ch \(Int(first.format.sampleRate)) Hz, \(buffers.count) buffers, "
            + "peak \(String(format: "%.1f", 20 * log10(max(raw, 1e-9)))) dB; after conversion \(chunks.count) chunks, "
            + "peak \(loudest) of 32767, failures \(chunker.conversionFailures)")
        #expect(chunker.conversionFailures == 0)
        #expect(loudest > 0, "a room is never exact silence; zeros mean the conversion lost the microphone")
    }
}
