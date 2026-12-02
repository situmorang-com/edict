import AVFoundation
import Foundation
import Testing
@testable import EdictKit

/// The call track's sample rate, and the order of a meeting's lines.
///
/// The bug these pin was found in a real 9 min 14 s Teams meeting: the call track was 18 min 28 s
/// long. The tap reported 48 kHz, the aggregate device it ran on (the MacBook's speakers) ran at
/// 96 kHz, and every buffer was labelled with the tap's rate — so the other people were transcribed
/// at half speed.
@Suite("Call audio — rate and order")
struct CallAudioRateTests {

    private let tap48 = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true)!

    @Test("Buffers carry the aggregate device's rate, in the tap's layout")
    func deliveredFormat() {
        let delivered = CallAudioTap.deliveredFormat(tap: tap48, deviceRate: 96_000)
        #expect(delivered.sampleRate == 96_000)
        #expect(delivered.channelCount == 2)
        #expect(delivered.commonFormat == .pcmFormatFloat32)
        #expect(delivered.isInterleaved)
    }

    @Test("No device rate, or the same rate, leaves the tap's format alone")
    func unchanged() {
        #expect(CallAudioTap.deliveredFormat(tap: tap48, deviceRate: nil).sampleRate == 48_000)
        #expect(CallAudioTap.deliveredFormat(tap: tap48, deviceRate: 48_000).sampleRate == 48_000)
        #expect(CallAudioTap.deliveredFormat(tap: tap48, deviceRate: 0).sampleRate == 48_000)
    }

    // MARK: The clock check

    /// The host clock the buffers are stamped with. Carried across calls, so a test that changes
    /// the rate mid-way keeps time moving forward.
    private final class HostClock { var now: Double = 100 }

    /// Feed `seconds` of buffers of `frames` each, at `actualRate`.
    private func run(_ watch: inout CallAudioTap.RateWatch, actualRate: Double, seconds: Double,
                     frames: Int = 512, clock: HostClock = HostClock()) -> [Double] {
        var corrections: [Double] = []
        var delivered = 0
        let start = clock.now
        defer { clock.now = start + Double(delivered) / actualRate }
        while Double(delivered) / actualRate < seconds {
            let at = start + Double(delivered) / actualRate
            if let corrected = watch.observe(frames: frames, hostSeconds: at) { corrections.append(corrected) }
            delivered += frames
        }
        return corrections
    }

    @Test("A wrong label is caught within two windows and snapped to the real rate")
    func catchesTheHalfSpeedBug() {
        var watch = CallAudioTap.RateWatch(claimed: 48_000)
        let corrections = run(&watch, actualRate: 96_000, seconds: 5)
        #expect(corrections == [96_000], "corrected once, then left alone")
        #expect(watch.claimed == 96_000)
    }

    @Test("A right label is never changed, drift and all")
    func leavesARightLabelAlone() {
        var watch = CallAudioTap.RateWatch(claimed: 48_000)
        let clock = HostClock()
        #expect(run(&watch, actualRate: 48_000, seconds: 10, clock: clock).isEmpty)
        // Drift compensation moves the rate by fractions of a percent.
        #expect(run(&watch, actualRate: 48_120, seconds: 10, clock: clock).isEmpty)
        #expect(watch.claimed == 48_000)
    }

    @Test("A Bluetooth headset dropping to 24 kHz mid-call is followed")
    func followsAChange() {
        var watch = CallAudioTap.RateWatch(claimed: 48_000)
        let clock = HostClock()
        #expect(run(&watch, actualRate: 48_000, seconds: 5, clock: clock).isEmpty)
        // The window that straddles the change is a blend of the two rates; the two after it are
        // clean and agree. So the change is followed within three windows.
        #expect(run(&watch, actualRate: 24_000, seconds: 9, clock: clock).last == 24_000)
        #expect(run(&watch, actualRate: 44_100, seconds: 9, clock: clock).last == 44_100)
        #expect(watch.claimed == 44_100)
    }

    @Test("One short window, as when a call ends part-way through it, changes nothing")
    func oneOddWindow() {
        var watch = CallAudioTap.RateWatch(claimed: 96_000)
        let clock = HostClock()
        #expect(run(&watch, actualRate: 96_000, seconds: 5, clock: clock).isEmpty)
        // Frames arrive at half the rate for a little over one window, then as before.
        #expect(run(&watch, actualRate: 48_000, seconds: 2.5, clock: clock).isEmpty)
        #expect(run(&watch, actualRate: 96_000, seconds: 6, clock: clock).isEmpty)
        #expect(watch.claimed == 96_000)
    }

    @Test("Nothing is decided before a whole window has passed")
    func needsAWindow() {
        var watch = CallAudioTap.RateWatch(claimed: 48_000)
        #expect(run(&watch, actualRate: 96_000, seconds: CallAudioTap.RateWatch.window * 0.9).isEmpty)
    }

    // MARK: Order

    @Test("A line that arrives late is placed by when it was said")
    func lateLineIsPlacedInOrder() {
        var lines = [
            MeetingLine(speaker: .others, start: 400, end: 405, text: "a"),
            MeetingLine(speaker: .others, start: 511, end: 515, text: "b"),
        ]
        // The user's line from 07:26, finalized after the others' line from 08:31.
        MeetingLine.insert(MeetingLine(speaker: .me, start: 446, end: 450, text: "mine"), into: &lines)
        MeetingLine.insert(MeetingLine(speaker: .others, start: 520, end: 522, text: "c"), into: &lines)
        MeetingLine.insert(MeetingLine(speaker: .me, start: 10, end: 12, text: "first"), into: &lines)
        #expect(lines.map(\.text) == ["first", "a", "mine", "b", "c"])
    }

    @Test("Two lines at the same moment keep the order they arrived in")
    func ties() {
        var lines: [MeetingLine] = []
        MeetingLine.insert(MeetingLine(speaker: .others, start: 5, end: 6, text: "one"), into: &lines)
        MeetingLine.insert(MeetingLine(speaker: .me, start: 5, end: 6, text: "two"), into: &lines)
        #expect(lines.map(\.text) == ["one", "two"])
    }

    // MARK: Length

    @Test("A track that ends muted is padded to the meeting's end")
    func padToEnd() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("edict-pad-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
        let writer = try MeetingTrackWriter(url: url, format: format)
        let speech = MeetingChunker.silence(format: format, frames: 16_000)!
        writer.write(speech, wall: 0)            // one second said
        writer.padToEnd(wall: 10)                // then muted until the end at 10 s
        #expect(writer.framesWritten == 160_000)
        writer.close()
        let file = try AVAudioFile(forReading: url)
        #expect(file.length == 160_000)
    }
}
