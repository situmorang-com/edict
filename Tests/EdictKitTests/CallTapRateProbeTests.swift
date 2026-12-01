import AVFoundation
import CoreAudio
import Foundation
import Synchronization
import Testing
@testable import EdictKit

/// Does the call tap deliver frames at the rate its format claims?
///
/// A measurement against the real hardware, so gated: it creates a process tap on all system audio
/// (needs the System Audio Recording permission for whatever runs the tests) and lets it run for a
/// few seconds. Silence still arrives as buffers, so nothing has to be playing.
///
///     EDICT_CALL_TAP_TESTS=1 swift test --filter CallTapRateProbe
@Suite("Call tap — delivered rate against the clock",
       .enabled(if: ProcessInfo.processInfo.environment["EDICT_CALL_TAP_TESTS"] == "1"))
struct CallTapRateProbeTests {

    @Test("Frames per second of host time match the format's sample rate")
    func deliveredRate() async throws {
        let tap = CallAudioTap(source: .allSystemAudio)
        let frames = Mutex<Int>(0)
        let firstHost = Mutex<UInt64?>(nil)
        let lastHost = Mutex<(host: UInt64, frames: Int)?>(nil)
        try tap.start(onTimedBuffer: { buffer, host in
            let total = frames.withLock { $0 += Int(buffer.frameLength); return $0 }
            firstHost.withLock { if $0 == nil { $0 = host } }
            lastHost.withLock { $0 = (host, total - Int(buffer.frameLength)) }
        })
        try await Task.sleep(for: .seconds(4))
        // Read before `stop`, which clears them with the rest of the tap's state.
        let format = try #require(tap.format)
        let deviceRate = tap.deviceSampleRate
        tap.stop()

        print("CALL TAP FORMAT  claims \(format.sampleRate) Hz \(format.channelCount) ch; aggregate runs at \(deviceRate.map { String($0) } ?? "nil")")
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let first = try #require(firstHost.withLock { $0 })
        let last = try #require(lastHost.withLock { $0 })
        let seconds = Double(last.host - first) * Double(timebase.numer) / Double(timebase.denom) / 1e9
        let measured = Double(last.frames) / seconds
        print("""

            CALL TAP RATE
              format claims    \(format.sampleRate) Hz, \(format.channelCount) ch, interleaved=\(format.isInterleaved)
              delivered        \(String(format: "%.0f", measured)) frames per second of host time over \(String(format: "%.2f", seconds)) s
              aggregate rate   \(deviceRate.map { String($0) } ?? "nil")

            """)
        #expect(abs(measured / format.sampleRate - 1) < 0.05,
                "the tap claims \(format.sampleRate) Hz and delivers \(Int(measured))")
    }
}
