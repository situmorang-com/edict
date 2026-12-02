@preconcurrency import AVFoundation

// MARK: - ChannelFold

/// Mixes a buffer of more than two channels down to one, in Float32, before any converter sees it.
///
/// ## Why this exists
///
/// While another app holds the built-in microphone with Apple's voice processing — a WhatsApp or
/// FaceTime call — the device stops being one channel and becomes the **three raw capsules** of its
/// array, as discrete channels, about 21 dB quieter than the microphone normally is. An
/// `AVAudioConverter` asked to take three discrete channels to mono returns frames, reports no
/// error, and every sample is zero — with `downmix` on or off (RECON, "The microphone during a
/// call that uses voice processing"). Three calls were recorded with the user's whole side silent
/// before this was found, and a dictation started during such a call heard nothing either.
///
/// So anything wider than stereo is averaged here first and handed on as mono; a converter then
/// only ever changes rate and depth, which it does correctly. Stereo is left to the converter,
/// which mixes two channels properly.
enum ChannelFold {

    /// Whether a buffer of this format has to be folded before conversion.
    static func needsFold(_ format: AVAudioFormat) -> Bool {
        format.channelCount > 2 && format.commonFormat == .pcmFormatFloat32 && !format.isInterleaved
    }

    /// The format a buffer of `format` has once folded: itself, or mono Float32 at the same rate.
    static func folded(_ format: AVAudioFormat) -> AVAudioFormat {
        guard needsFold(format),
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate,
                                       channels: 1, interleaved: false) else { return format }
        return mono
    }

    /// The loudest sample of the buffer once its channels are averaged, before any gain.
    static func foldedPeak(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let channels = buffer.floatChannelData else { return 0 }
        let count = Int(buffer.format.channelCount), frames = Int(buffer.frameLength)
        guard count > 0, frames > 0 else { return 0 }
        var peak: Float = 0
        for frame in 0..<frames {
            var sum: Float = 0
            for channel in 0..<count { sum += channels[channel][frame] }
            peak = max(peak, abs(sum / Float(count)))
        }
        return peak
    }

    /// `buffer` as one channel: the average of its channels times `gain`, held inside ±1. A new
    /// buffer — never the caller's. `nil` only when the buffer is not Float32 planes.
    static func fold(_ buffer: AVAudioPCMBuffer, gain: Float = 1) -> AVAudioPCMBuffer? {
        guard let channels = buffer.floatChannelData else { return nil }
        let format = folded(buffer.format)
        guard format.channelCount == 1,
              let mono = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(1, buffer.frameLength)),
              let out = mono.floatChannelData?[0] else { return nil }
        let count = Int(buffer.format.channelCount), frames = Int(buffer.frameLength)
        mono.frameLength = buffer.frameLength
        let scale = gain / Float(count)
        for frame in 0..<frames {
            var sum: Float = 0
            for channel in 0..<count { sum += channels[channel][frame] }
            out[frame] = max(-1, min(1, sum * scale))
        }
        return mono
    }
}
