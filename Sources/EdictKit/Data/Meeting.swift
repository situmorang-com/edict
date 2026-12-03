import Foundation
import Observation

// The shared vocabulary of meeting recording. Every meeting file — capture, transcription, notes,
// detection, the board — speaks these types, so they live in Data/ and depend on nothing.
//
// A meeting is not a dictation. Nothing is typed anywhere; the transcript, the pointers and the
// running summary live in the meeting's own folder (`MeetingStore`), never in `history.json`, and
// none of their text is ever logged — counts and durations only, as everywhere else in Edict.

// MARK: - Who spoke

/// Which audio track a line came from.
///
/// Edict records the user's microphone and the call app's sound as two separate tracks, so "you"
/// and "the others" are known from the wiring, with no speaker model involved. Telling the others
/// apart from each other is the after-call pass's job (`transcribe-meeting`), not the live board's.
public enum MeetingSpeaker: String, Codable, CodingKeyRepresentable, Sendable, Hashable, CaseIterable {
    /// The user's microphone.
    case me
    /// The call app's output — everyone else on the call.
    case others

    public var label: String {
        switch self {
        case .me: "You"
        case .others: "Them"
        }
    }
}

// MARK: - The apps a meeting can come from

/// A call app Edict knows how to recognise. Used by detection to name what it found and by the
/// recorder to choose which processes' sound to capture.
public enum MeetingApp: String, Codable, Sendable, Hashable, CaseIterable {
    case zoom
    case teams
    case webex
    /// Google Meet, Teams, Zoom or another meeting in a browser tab.
    case browser
    case whatsapp
    /// Started by hand with no app in particular: Edict captures all system audio.
    case other

    public var displayName: String {
        switch self {
        case .zoom: "Zoom"
        case .teams: "Microsoft Teams"
        case .webex: "Webex"
        case .browser: "Browser meeting"
        case .whatsapp: "WhatsApp"
        case .other: "Meeting"
        }
    }

    /// Bundle identifiers of the app's own processes. A process whose bundle id *starts with* one of
    /// these belongs to the app (Teams and Zoom run audio in helper processes whose ids extend the
    /// main one). Empty for `.browser` and `.other`, whose audio source is chosen at run time.
    public var bundleIDPrefixes: [String] {
        switch self {
        case .zoom: ["us.zoom."]
        case .teams: ["com.microsoft.teams"]
        case .webex: ["com.cisco.webex", "Cisco-Systems.Spark"]
        case .whatsapp: ["net.whatsapp.WhatsApp", "desktop.WhatsApp"]
        case .browser, .other: []
        }
    }

    /// Browsers whose tabs can hold a meeting. Audio for a tab is produced by a helper process whose
    /// bundle id extends one of these.
    public static let browserBundleIDPrefixes = [
        "com.google.Chrome", "com.apple.Safari", "com.apple.WebKit", "company.thebrowser.Browser",
        "com.microsoft.edgemac", "com.brave.Browser", "org.mozilla.firefox",
    ]

    /// The app a bundle identifier belongs to, or `nil` for one Edict does not watch.
    public static func app(forBundleID id: String) -> MeetingApp? {
        for app in [MeetingApp.zoom, .teams, .webex, .whatsapp]
        where app.bundleIDPrefixes.contains(where: { id.hasPrefix($0) }) {
            return app
        }
        if browserBundleIDPrefixes.contains(where: { id.hasPrefix($0) }) { return .browser }
        return nil
    }
}

// MARK: - The record

/// One finished stretch of speech on one track.
public struct MeetingLine: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var speaker: MeetingSpeaker
    /// Seconds from the start of the meeting.
    public var start: TimeInterval
    public var end: TimeInterval
    public var text: String
    /// Which voice said it, as the after-call speaker model labelled it: "A", "B"…, or "?" where
    /// it heard words and nobody talking. `nil` on every live line, which knows only the track.
    public var voice: String?
    /// Why this line should be checked by ear, in the after-call tool's own words ("models
    /// disagree — …"), or `nil` when nothing was raised about it.
    public var note: String?
    /// The language the line was read in, as a locale identifier, in a meeting that was read in
    /// two (`MeetingLanguageWeave`). `nil` means the record's own language.
    public var language: String?

    public init(
        id: UUID = UUID(), speaker: MeetingSpeaker, start: TimeInterval, end: TimeInterval, text: String,
        voice: String? = nil, note: String? = nil, language: String? = nil
    ) {
        self.id = id
        self.speaker = speaker
        self.start = start
        self.end = end
        self.text = text
        self.voice = voice
        self.note = note
        self.language = language
    }

    public var wordCount: Int { text.split(whereSeparator: \.isWhitespace).count }

    /// Put `line` into `lines` in order of when it was said.
    ///
    /// Lines do not arrive in that order. Each track finalizes on its own schedule, and the user's
    /// track waits a second in the mute holding buffer — so a line of the user's from 07:26 can
    /// arrive after the others' line from 08:31, and appended it was shown, and saved, last.
    /// Scans from the end, where nearly every line belongs.
    public static func insert(_ line: MeetingLine, into lines: inout [MeetingLine]) {
        var index = lines.endIndex
        while index > lines.startIndex, lines[index - 1].start > line.start { index -= 1 }
        lines.insert(line, at: index)
    }
}

/// An action item: who does what by when. The task is always there; the owner and the date only
/// when the meeting gave them (`skills/meeting-minutes`, "Action item").
public struct MeetingAction: Codable, Sendable, Hashable {

    /// Somebody in the meeting, as far as the recording tells them apart: the track they spoke on,
    /// and the voice when the after-call pass labelled one.
    public struct Party: Codable, Sendable, Hashable {
        /// `nil` when the tracks cannot be believed (`MeetingRecord.sidesKnown`) and only the
        /// voice is known.
        public var side: MeetingSpeaker?
        public var voice: String?

        public init(side: MeetingSpeaker?, voice: String? = nil) {
            self.side = side
            self.voice = voice
        }
    }

    /// The task, in a few words.
    public var text: String
    /// Who is to do it, only when the transcript names them. Never guessed.
    public var owner: String?
    /// Who took it on in their own words — the speaker of "I'll send it". `nil` when nobody did,
    /// and for every task noted before 2026-12-03.
    public var by: Party?
    /// Who asked for it — the speaker of "can you send me the deck?" — when that is all that is
    /// known. Who was asked is not recorded: on a call with three people it cannot be told.
    public var askedBy: Party?
    /// When it is to be done by, in the words that were used: "by Thursday", "besok". Never worked
    /// out from anything else; ``MeetingDue`` turns it into a date for showing.
    public var due: String?

    public init(text: String, owner: String? = nil, by: Party? = nil, askedBy: Party? = nil, due: String? = nil) {
        self.text = text
        self.owner = owner
        self.by = by
        self.askedBy = askedBy
        self.due = due
    }

    /// Who the action item belongs to, for showing: the name that was said, else whoever took it
    /// on — "You", the name the user gave that voice, "Them", or "Speaker B" where only the voice is
    /// known. `nil` when the meeting gave no owner.
    public func ownerLabel(names: [String: String]? = nil) -> String? {
        if let owner = owner?.trimmingCharacters(in: .whitespacesAndNewlines), !owner.isEmpty { return owner }
        return by.map { Self.label(for: $0, names: names) }
    }

    /// The line under the task: its owner, or who asked for it, or that no owner was named — then
    /// the date. An action item with no owner says so rather than leaving a gap, because an
    /// unowned task is the one that does not get done.
    public func detail(names: [String: String]? = nil, meetingDate: Date, timeZone: TimeZone = .current) -> String {
        var parts: [String] = []
        if let who = ownerLabel(names: names) {
            parts.append(who)
        } else if let askedBy {
            parts.append("Asked by \(Self.label(for: askedBy, names: names))")
        } else {
            parts.append("Owner not named")
        }
        if let due, let label = MeetingDue.label(for: due, meetingDate: meetingDate, timeZone: timeZone) {
            parts.append(label)
        }
        return parts.joined(separator: " · ")
    }

    static func label(for party: Party, names: [String: String]?) -> String {
        if let voice = party.voice, let name = names?[voice]?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let side = party.side { return side.label }
        // Only a voice, and nobody has named it yet: what the transcript calls it.
        return party.voice.map { "Speaker \($0)" } ?? "Unknown"
    }
}

/// The pointers jotted down for one stretch of the meeting.
public struct MeetingCard: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    /// The stretch it covers, in seconds from the start.
    public var from: TimeInterval
    public var to: TimeInterval
    public var points: [String]
    public var decisions: [String]
    public var actions: [MeetingAction]
    /// What was asked or raised in the stretch and not settled in it. `nil` on a card written
    /// before open questions were looked for (2026-12-03): "not looked for" is not "none".
    public var questions: [String]?
    public var createdAt: Date

    public init(
        id: UUID = UUID(), from: TimeInterval, to: TimeInterval,
        points: [String] = [], decisions: [String] = [], actions: [MeetingAction] = [],
        questions: [String]? = nil, createdAt: Date = Date()
    ) {
        self.id = id
        self.from = from
        self.to = to
        self.points = points
        self.decisions = decisions
        self.actions = actions
        self.questions = questions
        self.createdAt = createdAt
    }

    public var isEmpty: Bool { points.isEmpty && decisions.isEmpty && actions.isEmpty && (questions ?? []).isEmpty }
}

/// One subject the meeting dealt with, and what mattered in it.
public struct MeetingTopic: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    /// A few words naming the subject. Empty when the model gave none that could be used; the
    /// stretch's times stand in for it.
    public var title: String
    /// The stretch it covers, in seconds from the start.
    public var from: TimeInterval
    public var to: TimeInterval
    /// What mattered in it, most important first.
    public var points: [String]

    public init(id: UUID = UUID(), title: String = "", from: TimeInterval, to: TimeInterval, points: [String] = []) {
        self.id = id
        self.title = title
        self.from = from
        self.to = to
        self.points = points
    }
}

/// The meeting's notes: what it was about, the topics with their main points, what was decided and
/// what is to be done after it.
///
/// Built up while the meeting runs — each new card either extends the topic being discussed or
/// opens the next — and rewritten once at the end, and once more from the after-call transcript
/// when there is one. See `MeetingOutline` for the rules and `MeetingNotesWriter` for the writing.
public struct MeetingNotes: Codable, Sendable, Hashable {

    public enum Stage: String, Codable, Sendable, Hashable {
        /// Still being built up; the last topic is the one being discussed.
        case live
        /// The closing pass has run, on what was heard live.
        case closed
        /// Rewritten from the after-call transcript.
        case accurate
    }

    /// The meeting's key points, one to a line: the few things that matter most, most important
    /// first. Notes written before 2026-12-03 hold two or three sentences of prose here instead;
    /// ``highlights`` reads both.
    public var overview: String
    public var topics: [MeetingTopic]
    public var decisions: [String]
    /// What someone has to do after the meeting.
    public var followUps: [MeetingAction]
    /// What the meeting left unsettled and nobody took on. `nil` for notes written before open
    /// questions were looked for, which show no such section; empty when none was found.
    public var openQuestions: [String]?
    public var stage: Stage
    public var updatedAt: Date

    public init(
        overview: String = "", topics: [MeetingTopic] = [], decisions: [String] = [],
        followUps: [MeetingAction] = [], openQuestions: [String]? = nil, stage: Stage = .live, updatedAt: Date = Date()
    ) {
        self.overview = overview
        self.topics = topics
        self.decisions = decisions
        self.followUps = followUps
        self.openQuestions = openQuestions
        self.stage = stage
        self.updatedAt = updatedAt
    }

    public var isEmpty: Bool {
        overview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && topics.isEmpty && decisions.isEmpty && followUps.isEmpty && (openQuestions ?? []).isEmpty
    }

    /// The overview as the bullets a reader is shown: its lines, or — for an overview written as
    /// prose — its sentences.
    public var highlights: [String] {
        let lines = overview.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.count > 1 ? lines : MeetingOutline.sentences(in: overview.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The overview as one line of prose, each point closed with a full stop: what a list row and
    /// `MeetingRecord.summary` hold.
    public var overviewLine: String {
        highlights.map { point in
            guard let last = point.last, !".!?".contains(last) else { return point }
            return point + "."
        }.joined(separator: " ")
    }

    /// Key points as an overview: one to a line.
    public static func overview(from points: [String]) -> String {
        points.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

/// Where the after-call accurate pass stands.
public enum MeetingAccuratePass: Codable, Sendable, Hashable {
    /// Not asked for, or the tool is not installed.
    case none
    /// Asked for, and waiting its turn: a recording is running, or another meeting's pass is.
    case waiting
    case running
    /// Finished; the file name of its transcript inside the meeting folder.
    case done(file: String)
    case failed(reason: String)
}

/// Everything kept about one meeting. Saved as `meeting.json` in the meeting's folder, next to its
/// audio tracks.
public struct MeetingRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var title: String
    public var app: MeetingApp
    public var startedAt: Date
    public var endedAt: Date?
    /// The language the live transcription ran in, e.g. `en-US`.
    public var localeIdentifier: String
    public var lines: [MeetingLine]
    public var cards: [MeetingCard]
    /// The notes' overview as one string: what a list row and an old reader show. Kept equal to
    /// `notes.overview` whenever the notes are written; for a meeting recorded before there were
    /// notes it is the rolling recap that was all there was.
    public var summary: String
    public var summaryUpdatedAt: Date?
    /// The topics, decisions and follow-ups. `nil` for a meeting recorded before they were kept.
    public var notes: MeetingNotes?
    /// Audio track file names inside the meeting folder, by speaker.
    public var audioFiles: [MeetingSpeaker: String]
    public var accuratePass: MeetingAccuratePass
    /// The after-call transcript, one line per speaker turn, once that pass has finished. `nil`
    /// until then and for every meeting recorded before it was kept. The live `lines` stay as they
    /// were: they are what the notes were written from.
    public var accurateLines: [MeetingLine]?
    /// Names the user gave the voices, by the speaker model's letter.
    public var speakerNames: [String: String]?

    /// What a reader should be shown: the after-call transcript when there is one.
    public var bestLines: [MeetingLine] { accurateLines ?? lines }

    public init(
        id: UUID = UUID(), title: String, app: MeetingApp, startedAt: Date = Date(),
        endedAt: Date? = nil, localeIdentifier: String, lines: [MeetingLine] = [],
        cards: [MeetingCard] = [], summary: String = "", summaryUpdatedAt: Date? = nil,
        audioFiles: [MeetingSpeaker: String] = [:], accuratePass: MeetingAccuratePass = .none
    ) {
        self.id = id
        self.title = title
        self.app = app
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.localeIdentifier = localeIdentifier
        self.lines = lines
        self.cards = cards
        self.summary = summary
        self.summaryUpdatedAt = summaryUpdatedAt
        self.audioFiles = audioFiles
        self.accuratePass = accuratePass
    }

    /// The notes a reader is shown. For a meeting recorded before notes were kept these are what
    /// it has: its rolling recap as the overview, no topics, and its cards' decisions and tasks
    /// with the repeats merged.
    public var shownNotes: MeetingNotes {
        if let notes, !notes.isEmpty { return notes }
        return MeetingNotes(
            overview: summary.trimmingCharacters(in: .whitespacesAndNewlines),
            decisions: MeetingOutline.decisions(cards),
            followUps: MeetingOutline.followUps(cards),
            openQuestions: MeetingOutline.openQuestions(cards),
            stage: endedAt == nil ? .live : .closed,
            updatedAt: summaryUpdatedAt ?? startedAt
        )
    }

    /// The share of the microphone's lines that may be the call coming out of the speakers before
    /// the tracks stop telling the two sides apart. A guess, not a measurement: the one recording
    /// it was set against had nearly every microphone line an echo, and a clean one has none.
    public static let echoedShare = 0.2
    /// How far the user's share of the words may differ between the live transcript and the
    /// after-call one before the after-call voices are not believed. A guess as well.
    public static let sideShareSlack = 0.25

    /// Whether a line's track says whose side it is. Decides whether an action item can say who
    /// took it on: "You" on somebody else's promise is worse than no name.
    ///
    /// True when the call's sound was heard — so the microphone is the user and the rest is
    /// everyone else — and the microphone was not hearing the call as well. False for a meeting
    /// that came in through the microphone alone, where "You" would be whoever was in the room,
    /// and for one recorded with the call on the speakers before the echo was filtered
    /// (2026-12-02), whose microphone track holds both sides.
    public var sidesKnown: Bool {
        guard lines.contains(where: { $0.speaker == .others }) else { return false }
        let mine = lines.filter { $0.speaker == .me }
        guard !mine.isEmpty else { return true }
        let echoed = mine.filter { MeetingEcho.isEcho($0, in: lines) }.count
        return Double(echoed) <= Self.echoedShare * Double(mine.count)
    }

    /// The same for the after-call transcript, whose sides come from a speaker model's voices
    /// (`MeetingVoices.mine`): believed only when the live sides are, and when the user's share of
    /// the words there is about what it was live. Measured 2026-12-03 on a two-hour call: all five
    /// voices had been given to the user, and fourteen of the presenter's promises would have
    /// been shown as the user's.
    public var accurateSidesKnown: Bool {
        guard sidesKnown, let accurate = accurateLines, !accurate.isEmpty else { return false }
        func mineShare(_ lines: [MeetingLine]) -> Double {
            let total = lines.reduce(0) { $0 + $1.wordCount }
            guard total > 0 else { return 0 }
            return Double(lines.filter { $0.speaker == .me }.reduce(0) { $0 + $1.wordCount }) / Double(total)
        }
        return abs(mineShare(accurate) - mineShare(lines)) <= Self.sideShareSlack
    }

    public var duration: TimeInterval? { endedAt.map { $0.timeIntervalSince(startedAt) } }
    public var wordCount: Int { lines.reduce(0) { $0 + $1.wordCount } }

    /// The fewest lines of the others a meeting must hold before a missing "You" means anything.
    public static let mySideMissingAfter = 5

    /// Whether nothing the user said is in this meeting: the others were written down and not one
    /// line is the user's own. Either they never spoke unmuted, or the microphone gave nothing — as
    /// on the three WhatsApp calls of 2026-12-01 and 02 (RECON, "The microphone during a call
    /// that uses voice processing"). The board says so, because notes written from half a
    /// conversation read as if they were the whole of it.
    public var mySideMissing: Bool {
        lines.count >= Self.mySideMissingAfter && !lines.contains { $0.speaker == .me }
    }
}

// MARK: - Live state, observed by the board

/// The state of the meeting in progress, as the board draws it.
///
/// Owned and mutated by the app layer's meeting controller on the main actor; the board only reads
/// it and calls back through `MeetingBoardActions`. Kept here, in Data/, so the views and the
/// controller can be built and tested apart.
@MainActor @Observable
public final class MeetingLiveState {

    public enum Phase: Sendable, Hashable {
        /// Asking for permissions, preparing the language model and the audio taps.
        case starting
        case recording
        case paused
        /// Stopped; the last card and the final summary are being written.
        case finishing
        /// Saved. The board stays open on the finished meeting.
        case finished
        case failed(String)

        public var isLive: Bool { self == .recording || self == .paused }
    }

    /// What the notes writer is doing, shown on the pointers column.
    public enum NotesStatus: Sendable, Hashable {
        case idle
        /// Waiting for enough new talk; the date the next card is due at the earliest.
        case waiting(nextAt: Date?)
        case writing
        /// The closing pass is running: step `done` of `of`.
        case finalising(done: Int, of: Int)
        /// The last attempt failed; the sentence says why. The next attempt is automatic.
        case failed(String)
        /// The on-device model is not available on this Mac; the sentence says why.
        case unavailable(String)
    }

    public var record: MeetingRecord
    public var phase: Phase
    /// The provisional words still being heard on each track, shown greyed after the last line.
    public var volatile: [MeetingSpeaker: String]
    public var notesStatus: NotesStatus
    /// Whether each track is delivering sound, for a live/silent indicator.
    public var trackLive: [MeetingSpeaker: Bool]
    /// A sentence for a problem with one track ("Call audio is not permitted…"), or nil.
    public var trackProblem: [MeetingSpeaker: String]
    /// Whether Edict is recording the user's voice right now, and why not when it isn't.
    public var micStatus: MeetingMicStatus = .recording
    /// The user's other language, when two are set up: what a finished meeting can be read again in.
    public var otherLanguageIdentifier: String?
    /// The line being played back from the recording, if any.
    public var playingLineID: UUID?

    public init(record: MeetingRecord, phase: Phase = .starting) {
        self.record = record
        self.phase = phase
        self.volatile = [:]
        self.notesStatus = .idle
        self.trackLive = [:]
        self.trackProblem = [:]
    }

    /// Seconds since the meeting started, for a clock. Paused time is included.
    public func elapsed(at now: Date = Date()) -> TimeInterval {
        (record.endedAt ?? now).timeIntervalSince(record.startedAt)
    }
}

/// What the board can ask the controller to do.
public struct MeetingBoardActions {
    public var stop: @MainActor () -> Void
    public var pauseOrResume: @MainActor () -> Void
    /// Write a card now from whatever is new, without waiting for the interval.
    public var notesNow: @MainActor () -> Void
    public var rename: @MainActor (String) -> Void
    public var revealFolder: @MainActor () -> Void
    /// Save the meeting as a Markdown file. Returns what happened, or nil when the user cancelled.
    public var saveMarkdown: @MainActor () -> ActionReport?
    /// The board's MUTE ME key: stop or resume recording the user, whatever the call app says.
    public var toggleMuteMe: @MainActor () -> Void
    /// RECORD ME: record the user for this meeting even though the call app's mute state is unreadable.
    public var recordMeAnyway: @MainActor () -> Void
    /// Give the voice with this letter a name; an empty name takes it away.
    public var renameVoice: @MainActor (String, String) -> Void
    /// Say that the voice with this letter is, or is not, the user's own.
    public var setVoiceMine: @MainActor (String, Bool) -> Void
    /// Play this line from the recording, or stop it if it is the one playing.
    public var playLine: @MainActor (MeetingLine) -> Void
    /// Write a finished meeting's notes again, from the best transcript there is.
    public var rewriteNotes: @MainActor () -> Void
    /// Run the after-call pass for a finished meeting that has no accurate transcript.
    public var transcribeAgain: @MainActor () -> Void
    /// Read a finished meeting's recording again in the user's other language, for a meeting that
    /// was written down in the wrong one.
    public var readInOtherLanguage: @MainActor () -> Void

    public init(
        stop: @escaping @MainActor () -> Void = {},
        pauseOrResume: @escaping @MainActor () -> Void = {},
        notesNow: @escaping @MainActor () -> Void = {},
        rename: @escaping @MainActor (String) -> Void = { _ in },
        revealFolder: @escaping @MainActor () -> Void = {},
        saveMarkdown: @escaping @MainActor () -> ActionReport? = { nil },
        toggleMuteMe: @escaping @MainActor () -> Void = {},
        recordMeAnyway: @escaping @MainActor () -> Void = {},
        renameVoice: @escaping @MainActor (String, String) -> Void = { _, _ in },
        setVoiceMine: @escaping @MainActor (String, Bool) -> Void = { _, _ in },
        playLine: @escaping @MainActor (MeetingLine) -> Void = { _ in },
        rewriteNotes: @escaping @MainActor () -> Void = {},
        transcribeAgain: @escaping @MainActor () -> Void = {},
        readInOtherLanguage: @escaping @MainActor () -> Void = {}
    ) {
        self.readInOtherLanguage = readInOtherLanguage
        self.rewriteNotes = rewriteNotes
        self.transcribeAgain = transcribeAgain
        self.renameVoice = renameVoice
        self.setVoiceMine = setVoiceMine
        self.playLine = playLine
        self.toggleMuteMe = toggleMuteMe
        self.recordMeAnyway = recordMeAnyway
        self.stop = stop
        self.pauseOrResume = pauseOrResume
        self.notesNow = notesNow
        self.rename = rename
        self.revealFolder = revealFolder
        self.saveMarkdown = saveMarkdown
    }
}
