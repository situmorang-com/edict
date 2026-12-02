import Foundation

// Whether the user's own voice may be recorded at this moment of a meeting.
//
// The promise this file keeps: **when the user is muted in the call, Edict does not record their
// voice.** Edict hears the microphone through its own audio engine, not through the call app, so a
// mute button in Zoom does nothing to Edict's copy. Edict therefore reads the call app's mute state
// and closes its own microphone track to match — and, because that reading arrives a moment late,
// holds the microphone's audio back for a second so the words spoken just before the mute can be
// thrown away rather than kept.

// MARK: - What the call app says

/// The user's microphone as the call app has it.
public enum CallMicState: String, Sendable, Hashable {
    /// The app shows its unmute control (so it is muted), or it is not taking microphone audio at all.
    case muted
    /// The app shows its mute control and is taking microphone audio.
    case live
    /// Edict could not tell — the app's controls could not be read.
    case unknown
}

/// Reads a call app's microphone button label and says what state it shows.
///
/// A mute *button* names the action it will take: "Unmute" is on screen while muted, "Mute" while
/// live. The labels are the ones the apps put on their controls for accessibility — Zoom ("Unmute
/// audio"), Teams ("Unmute mic", "Mute (⌘+Shift+M)"), Google Meet ("Turn on microphone"), WhatsApp
/// ("Unmute") — plus their Indonesian versions. Pure, so the vocabulary is tested on its own.
public enum CallMuteLabel {

    /// Words in a label that rule it out: these mute something other than the user's microphone.
    static let unrelated = [
        "all", "everyone", "semua", "notification", "notifikasi", "chat", "obrolan", "conversation",
        "percakapan", "participant", "peserta", "speaker", "video", "camera", "kamera", "sound effect",
        "ringtone", "nada dering", "group", "grup", "channel", "saluran",
    ]

    /// The state a control's label shows, or `nil` when the label is not a microphone mute control.
    public static func state(forLabel raw: String) -> CallMicState? {
        let label = raw.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, label.count <= 80 else { return nil }
        if unrelated.contains(where: { label.contains($0) }) { return nil }
        // Status words, not actions: "Muted" on a badge says the state the other way round from a
        // button, and reading it as a button would invert the answer. Left alone.
        if label.hasPrefix("muted") || label.hasPrefix("unmuted") || label.contains("you are muted")
            || label.contains("you're muted") { return nil }

        // Google Meet names the microphone rather than the mute.
        if label.hasPrefix("turn on microphone") || label.hasPrefix("turn on mic")
            || label.hasPrefix("aktifkan mikrofon") || label.hasPrefix("nyalakan mikrofon") {
            return .muted
        }
        if label.hasPrefix("turn off microphone") || label.hasPrefix("turn off mic")
            || label.hasPrefix("nonaktifkan mikrofon") || label.hasPrefix("matikan mikrofon") {
            return .live
        }
        // Zoom's Indonesian client: "Bunyikan" unmutes, "Bisukan" mutes.
        if label.hasPrefix("bunyikan") || label.hasPrefix("aktifkan suara") { return .muted }
        if label.hasPrefix("bisukan") || label.hasPrefix("matikan suara") { return .live }

        if label.hasPrefix("unmute") { return .muted }
        if label.hasPrefix("mute") { return .live }
        return nil
    }
}

// MARK: - The decision

/// What Edict does with the user's microphone track, and the sentence the board shows for it.
public enum MeetingMicStatus: Sendable, Hashable {
    /// Recording the user.
    case recording
    /// Not recording: muted in the call app.
    case mutedInCall(app: String)
    /// Not recording: the user pressed MUTE ME on the board.
    case mutedInEdict
    /// Recording, although Edict cannot read the call app's mute state. Until 2026-12-03 this
    /// state recorded nothing, and a call whose mute button could not be read lost the user's
    /// whole side without a word in the log. Losing half a meeting is the worse mistake, so the
    /// unreadable case now records and says so; MUTE ME is the user's way to stop it.
    case unsure(app: String)

    public var isRecording: Bool {
        switch self {
        case .recording, .unsure: true
        case .mutedInCall, .mutedInEdict: false
        }
    }

    /// A word for the log: the state, never the app's name.
    public var logWord: String {
        switch self {
        case .recording: "recording"
        case .mutedInCall: "muted-in-call"
        case .mutedInEdict: "muted-in-edict"
        case .unsure: "recording-mute-unreadable"
        }
    }

    /// One line for the board, or `nil` while recording normally.
    public var sentence: String? {
        switch self {
        case .recording: nil
        case .mutedInCall(let app): "Muted in \(app) — Edict is not recording you."
        case .mutedInEdict: "Muted in Edict — not recording you."
        case .unsure(let app):
            "Edict can't see whether you're muted in \(app), so it is recording you the whole time. "
                + "Choose MUTE ME to stop."
        }
    }
}

public enum MeetingMicPolicy {

    /// - Parameters:
    ///   - app: the call app's display name, or `nil` for a meeting started by hand with no call app,
    ///     where there is no mute to follow.
    ///   - call: what the call app shows.
    ///   - mutedInEdict: the board's MUTE ME key.
    ///   - recordWhenUnsure: the user chose RECORD ME for this meeting, or the setting says so.
    public static func status(app: String?, call: CallMicState, mutedInEdict: Bool, recordWhenUnsure: Bool) -> MeetingMicStatus {
        if mutedInEdict { return .mutedInEdict }
        guard let app else { return .recording }
        switch call {
        case .live: return .recording
        case .muted: return .mutedInCall(app: app)
        case .unknown: return recordWhenUnsure ? .recording : .unsure(app: app)
        }
    }
}

// MARK: - The holding buffer

/// Holds each microphone buffer for `delay` seconds before it is recorded, so that when a mute is
/// noticed late the audio from just before it can still be discarded.
///
/// The call app's mute state is read every half second; the delay is twice that, so everything
/// captured between the user pressing mute and Edict noticing is still in here when the gate closes.
/// The cost is that the user's lines appear on the board a second later than the others'.
public struct MicHoldingBuffer<Payload> {

    public let delay: Double
    private var held: [(at: Double, payload: Payload)] = []
    public private(set) var isOpen = true

    public init(delay: Double = 1.0) {
        self.delay = delay
    }

    /// Add a buffer captured at `at` (seconds on any steady clock) and return those old enough to
    /// record now, oldest first. While closed, nothing is kept.
    public mutating func push(_ payload: Payload, at: Double) -> [Payload] {
        guard isOpen else { return [] }
        held.append((at, payload))
        return release(now: at)
    }

    /// Buffers older than `delay` at `now`.
    public mutating func release(now: Double) -> [Payload] {
        let ready = held.prefix { now - $0.at >= delay }
        held.removeFirst(ready.count)
        return ready.map(\.payload)
    }

    /// Stop recording: everything still held is discarded, unrecorded. Returns how many buffers
    /// were dropped, for a count in the log.
    @discardableResult
    public mutating func close() -> Int {
        isOpen = false
        let dropped = held.count
        held.removeAll()
        return dropped
    }

    public mutating func open() {
        isOpen = true
    }

    /// At the end of the meeting or a pause: everything held, if the gate is open.
    public mutating func drain() -> [Payload] {
        defer { held.removeAll() }
        return isOpen ? held.map(\.payload) : []
    }

    public var heldCount: Int { held.count }
}

extension MicHoldingBuffer: Sendable where Payload: Sendable {}

// MARK: - The gain for a microphone in its raw array mode

/// How much the folded channels of a multi-channel microphone are lifted.
///
/// A built-in microphone held by another app's voice processing delivers its raw capsules, whose
/// room noise measured 21.7 dB below the same room through the microphone in its normal mode
/// (RECON, "The microphone during a call that uses voice processing"). Speech at that level
/// leaves a 16-bit recording a handful of steps to live in, so the fold lifts it by `most` (20 dB).
///
/// The lift never clips: a buffer whose peak would pass `ceiling` gets only as much gain as fits,
/// at once, and the gain then climbs back by `recovery` a buffer — so a four-input interface with
/// real levels on it is turned down rather than flattened. Pure; the audio thread owns one.
public struct ArrayMicGain: Sendable, Hashable {
    public static let most: Float = 10
    public static let ceiling: Float = 0.9
    public static let recovery: Float = 1.05

    public private(set) var gain: Float = most

    public init() {}

    /// The gain for a buffer whose folded peak, before gain, is `peak`.
    public mutating func next(peak: Float) -> Float {
        let fits = peak > 0 ? Self.ceiling / peak : Self.most
        gain = min(Self.most, fits, gain * Self.recovery)
        return gain
    }
}

// MARK: - A microphone that delivers only silence

/// Notices when the meeting microphone delivers nothing but digital silence, and says when to
/// reopen it.
///
/// Measured on 2026-12-01 (RECON, "Microphone silenced by a WhatsApp call"): while WhatsApp held
/// the built-in microphone with Apple's voice processing, Edict's own engine kept receiving
/// buffers, but every sample was zero, for the whole 15-minute call. A real microphone is never
/// that quiet — its own noise sits tens of decibels above `floor` even in a silent room — so a run of
/// buffers below it means the device is handing Edict nothing, not that the user is quiet.
///
/// Pure value; the recorder holds it under a lock, feeds it each buffer's peak from the tap, and
/// asks it once a second whether to reopen the microphone.
struct MicSilenceWatch: Sendable, Hashable {
    /// About −100 dBFS. The silenced track measured below −90 dB; speech and room noise are far above.
    static let floor: Float = 1e-5
    /// How long the microphone must deliver only silence before it is reopened.
    static let restartAfter: Double = 10
    /// The shortest gap between two reopenings, so a microphone that stays silent (a hardware mute
    /// switch, another app that never lets go) is retried calmly rather than in a loop.
    static let retryEvery: Double = 30

    /// Meeting seconds of the last buffer with real sound, or of the last (re)open.
    private(set) var lastSound: Double
    private var lastRestart: Double?
    /// How many times the microphone has been reopened for silence.
    private(set) var restarts = 0
    /// True from the first reopening until real sound arrives again.
    private(set) var flagged = false

    init(openedAt: Double) { lastSound = openedAt }

    /// The microphone was (re)opened at `seconds` — after a pause, a device change or a restart.
    /// Silence before it does not count.
    mutating func opened(at seconds: Double) { lastSound = max(lastSound, seconds) }

    /// One buffer's peak. Returns true when this is the first real sound after the microphone was
    /// flagged, so the owner can clear the warning it showed.
    mutating func heard(peak: Float, at seconds: Double) -> Bool {
        guard peak >= Self.floor else { return false }
        lastSound = max(lastSound, seconds)
        guard flagged else { return false }
        flagged = false
        return true
    }

    /// Ask at `now` whether the microphone should be reopened. A yes is recorded as a restart and
    /// starts the silence count again.
    mutating func shouldRestart(now: Double) -> Bool {
        guard now - lastSound >= Self.restartAfter else { return false }
        if let lastRestart, now - lastRestart < Self.retryEvery { return false }
        lastRestart = now
        restarts += 1
        flagged = true
        lastSound = now
        return true
    }

    /// The loudest sample in the first channel of a float buffer, 0 for anything else.
    static func peak(of samples: UnsafePointer<Float>?, count: Int) -> Float {
        guard let samples, count > 0 else { return 0 }
        var peak: Float = 0
        for i in 0..<count { peak = max(peak, abs(samples[i])) }
        return peak
    }
}
