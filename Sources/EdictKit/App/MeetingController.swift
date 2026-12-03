import AVFoundation
import AppKit
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - MeetingController

/// Runs meeting recording: the offer when a call starts, the recording itself, the live notes, the
/// board window, saving, and the accurate pass after the call.
///
/// The parts it drives are each built and tested on their own — `MeetingDetector` (is a call on?),
/// `MeetingRecorder` (two audio tracks, each transcribed live), `MeetingNotesWriter` (pointers and
/// the running summary, on-device), `MeetingStore` (the meeting's folder). This class only decides
/// *when* each of them runs, which is why most of it is small state transitions.
///
/// **Nothing is ever recorded without a click.** Detection only offers; the offer panel, the board's
/// RECORD MEETING key and ⌃⌥M are the three ways a recording starts.
@MainActor @Observable
public final class MeetingController {

    // MARK: State the views read

    /// The meeting being recorded, or the one just finished while its board is still open.
    public private(set) var live: MeetingLiveState?
    /// Saved meetings, newest first.
    public let store: MeetingStore

    public var isRecording: Bool { live?.phase.isLive == true || live?.phase == .starting }

    // MARK: Collaborators

    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let playback = MeetingPlayback()
    @ObservationIgnored private let engine: SpeechEngine
    @ObservationIgnored private let writer = MeetingNotesWriter()
    @ObservationIgnored private var policy = MeetingNotesPolicy()
    @ObservationIgnored private var recorder: MeetingRecorder?
    @ObservationIgnored private var detector: MeetingDetector?
    @ObservationIgnored private var notesTask: Task<Void, Never>?
    @ObservationIgnored private var notesInFlight = false
    @ObservationIgnored private var forceNotes = false
    /// Meetings whose notes are being written by the closing pass right now.
    @ObservationIgnored private var closingNotes: Set<UUID> = []
    /// How many microphone lines of this meeting were the call heard through the speakers. A count
    /// for the log; the lines themselves are gone.
    @ObservationIgnored private var echoLinesDropped = 0
    @ObservationIgnored private var accurateTask: Task<Void, Never>?
    /// Meetings waiting for their after-call pass, next first. One pass runs at a time and none
    /// while a recording does.
    @ObservationIgnored private var accurateQueue: [UUID] = []
    @ObservationIgnored private var accurateRunning: UUID?
    /// Passes stopped to make room for a recording; they go back to the front of the queue.
    @ObservationIgnored private var accurateSetAside: Set<UUID> = []
    @ObservationIgnored private let windows = MeetingWindows()
    @ObservationIgnored private var endCountdown: Task<Void, Never>?
    @ObservationIgnored private var micTask: Task<Void, Never>?
    /// The board's MUTE ME key, for the meeting in progress.
    @ObservationIgnored private var mutedInEdict = false
    /// Chooses, stretch by stretch, which of the two readings of the meeting in progress is its
    /// transcript. `nil` when the meeting is read in one language only.
    @ObservationIgnored private var weave: MeetingLanguageWeave?
    /// RECORD ME was chosen for this meeting (the call app's mute state could not be read).
    @ObservationIgnored private var recordMeWhenUnsure = false

    /// How often the call app's mute state is read. Half of `MeetingRecorder.micHoldSeconds`, so a
    /// mute noticed one poll late is still inside the holding buffer.
    static let micPoll: Duration = .milliseconds(500)

    /// How often the notes loop looks at the transcript. The policy decides whether to write.
    static let notesTick: Duration = .seconds(10)
    /// How long the "call ended" countdown runs before the recording stops by itself.
    static let endCountdownSeconds = 15

    public init(settings: Settings, engine: SpeechEngine, store: MeetingStore = MeetingStore()) {
        self.settings = settings
        self.engine = engine
        self.store = store
    }

    // MARK: Lifecycle

    /// Load saved meetings and, if the user allows it, start watching for calls.
    public func bootstrap() {
        store.load()
        settleStaleAccuratePasses()
        applyDetectionSetting()
    }

    /// Called when the detection switch or the ignored-apps list changes.
    public func applyDetectionSetting() {
        guard settings.meetingDetection else {
            detector?.stop()
            detector = nil
            return
        }
        if detector == nil {
            detector = MeetingDetector(disabled: settings.meetingIgnoredApps) { [weak self] event in
                self?.handle(event)
            }
            detector?.start()
        } else {
            detector?.setDisabled(settings.meetingIgnoredApps)
        }
    }

    public func shutdown() {
        detector?.stop()
        if isRecording {
            // Quitting mid-meeting keeps what was heard: the record is saved as it stands. The
            // analyzers are not drained — there is no time — so the last few seconds may be lost.
            live?.record.endedAt = Date()
            if let record = live?.record { try? store.save(record) }
        }
        try? store.flush()
    }

    // MARK: Detection

    private func handle(_ event: MeetingDetectionEvent) {
        switch event {
        case .offer(let app):
            guard !isRecording else { return }
            windows.showOffer(
                app: app,
                onRecord: { [weak self] in
                    self?.windows.hideOffer()
                    self?.start(app: app)
                },
                onNotNow: { [weak self] in
                    self?.windows.hideOffer()
                    self?.detector?.userDismissed(app)
                },
                onNeverForApp: { [weak self] in
                    guard let self else { return }
                    self.windows.hideOffer()
                    self.settings.meetingIgnoredApps.insert(app)
                    self.applyDetectionSetting()
                }
            )
        case .withdrawOffer:
            windows.hideOffer()
        case .ended(let app):
            guard live?.phase.isLive == true, live?.record.app == app else { return }
            beginEndCountdown(app: app)
        }
    }

    private func beginEndCountdown(app: MeetingApp) {
        endCountdown?.cancel()
        endCountdown = Task { [weak self] in
            for left in stride(from: Self.endCountdownSeconds, through: 1, by: -1) {
                guard let self, !Task.isCancelled else { return }
                self.windows.showEnded(
                    app: app, secondsLeft: left,
                    onKeepRecording: { [weak self] in
                        self?.endCountdown?.cancel()
                        self?.windows.hideEnded()
                    },
                    onStopNow: { [weak self] in
                        self?.endCountdown?.cancel()
                        self?.windows.hideEnded()
                        self?.stop()
                    }
                )
                try? await Task.sleep(for: .seconds(1))
            }
            guard let self, !Task.isCancelled else { return }
            self.windows.hideEnded()
            self.stop()
        }
    }

    // MARK: Start

    /// ⌃⌥M and the menu item: start a meeting with no particular app (all system audio), or stop
    /// the one running.
    public func toggleFromShortcut() {
        if isRecording { stop() } else { start(app: .other) }
    }

    /// Start recording a meeting. Opens the board straight away; the board shows `.starting` while
    /// the language model and the taps come up.
    public func start(app: MeetingApp) {
        guard !isRecording else {
            windows.showBoard()
            return
        }
        endCountdown?.cancel()
        pauseAccuratePass()

        let startedAt = Date()
        let record = MeetingRecord(
            title: Self.defaultTitle(app: app, at: startedAt),
            app: app,
            startedAt: startedAt,
            localeIdentifier: settings.meetingLocaleIdentifier
        )
        let state = MeetingLiveState(record: record)
        state.otherLanguageIdentifier = otherLanguage(than: record.localeIdentifier)
        live = state
        echoLinesDropped = 0
        windows.attachBoard(state: state, actions: boardActions())
        windows.showBoard()
        detector?.recordingStarted(app)

        Task { await self.begin(state) }
    }

    private func begin(_ state: MeetingLiveState) async {
        let folder: URL
        do {
            folder = try store.createFolder(for: state.record)
        } catch {
            fail(state, "Could not create the meeting's folder: \(error.localizedDescription)")
            return
        }
        mutedInEdict = false
        recordMeWhenUnsure = false
        // Read before the microphone opens, so a user who joins already muted is never recorded.
        let initial = await micStatus(for: state.record.app)
        state.micStatus = initial
        weave = nil
        let other = otherLanguage(than: state.record.localeIdentifier)
        let recorder = MeetingRecorder(
            engine: engine,
            localeIdentifier: state.record.localeIdentifier,
            alternateLocaleIdentifier: other,
            callSource: Self.callSource(for: state.record.app),
            folder: folder,
            startedAt: state.record.startedAt,
            recordMeAtStart: initial.isRecording,
            onEvent: { [weak self] event in
                Task { @MainActor [weak self] in self?.apply(event) }
            }
        )
        self.recorder = recorder
        do {
            let files = try await recorder.start()
            guard live === state else { return }
            let readTwice = await recorder.readTwice
            if let other, !readTwice.isEmpty {
                weave = MeetingLanguageWeave(first: state.record.localeIdentifier, second: other, readTwice: readTwice)
            }
            state.record.audioFiles = files
            state.phase = .recording
            store.saveSoon(state.record)
            startNotesLoop()
            startMicLoop()
            Log.engine.notice("meeting started: \(state.record.app.rawValue, privacy: .public), tracks \(files.count, privacy: .public)")
        } catch {
            self.recorder = nil
            fail(state, error.localizedDescription)
        }
    }

    /// The process tap's source for an app: its own processes where Edict knows them, the browser's
    /// helpers for a browser meeting, and everything for a meeting started by hand.
    static func callSource(for app: MeetingApp) -> CallAudioTap.Source {
        switch app {
        case .zoom, .teams, .webex, .whatsapp: .processes(bundleIDPrefixes: app.bundleIDPrefixes)
        case .browser: .processes(bundleIDPrefixes: MeetingApp.browserBundleIDPrefixes)
        case .other: .allSystemAudio
        }
    }

    static func defaultTitle(app: MeetingApp, at date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM HH:mm"
        return "\(app == .other ? "Meeting" : app.displayName) — \(formatter.string(from: date))"
    }

    private func fail(_ state: MeetingLiveState, _ sentence: String) {
        state.phase = .failed(sentence)
        state.record.endedAt = Date()
        detector?.recordingStopped()
        // A meeting that never heard a word is not worth a folder in the list.
        if state.record.lines.isEmpty {
            try? store.delete(state.record.id)
        } else {
            try? store.save(state.record)
        }
        Log.engine.error("meeting failed to start or run")
        runNextAccuratePass()
    }

    // MARK: Track events

    private func apply(_ event: MeetingTrackEvent) {
        guard let state = live, state.phase.isLive || state.phase == .starting || state.phase == .finishing else { return }
        switch event {
        case .line(let line):
            if weave != nil { take(weave!.add(line, second: false), in: state) } else { keep(line, in: state) }
        case .alternateLine(let line):
            guard weave != nil else { return }
            take(weave!.add(line, second: true), in: state)
        case .volatile(let speaker, let text):
            // The live text is the reading the newest stretch is being kept in.
            guard weave?.readingSecond(speaker) != true else { return }
            show(volatile: text, for: speaker, in: state)
        case .alternateVolatile(let speaker, let text):
            guard weave?.readingSecond(speaker) == true else { return }
            show(volatile: text, for: speaker, in: state)
        case .live(let speaker, let on):
            state.trackLive[speaker] = on
        case .problem(let speaker, let sentence):
            state.trackProblem[speaker] = sentence
        }
    }

    /// What one more line changes, once `MeetingLanguageWeave` has weighed it: the lines of the
    /// reading that turned out wrong for a stretch come out, and the other reading's go in.
    private func take(_ change: MeetingLanguageWeave.Change, in state: MeetingLiveState) {
        guard !change.isEmpty else { return }
        if !change.drop.isEmpty {
            let gone = Set(change.drop)
            state.record.lines.removeAll { gone.contains($0.id) }
        }
        for line in change.keep { keep(line, in: state) }
        store.saveSoon(state.record)
    }

    /// One finished line, into the transcript: fillers out, breaths and echo dropped.
    private func keep(_ line: MeetingLine, in state: MeetingLiveState) {
        var line = line
        do {
            state.volatile[line.speaker] = ""
            if settings.removeFillers {
                // "Uh" and "um" come out before the line is kept, so the notes model is not asked
                // to read them either. A line that was nothing else is not a line.
                line.text = FillerFilter.strip(line.text, localeIdentifier: line.language ?? state.record.localeIdentifier).text
                guard !line.text.isEmpty else { return }
            }
            // A lone "." for a breath is not a line.
            guard !MeetingEcho.isEmpty(line.text) else { return }
            // On speakers the microphone hears the call, and its transcriber writes the others
            // down again as the user. The two tracks finish their lines in either order, so the
            // check runs both ways: a microphone line against the call lines already kept, and a
            // call line against the microphone lines it shows to be echo.
            switch line.speaker {
            case .me:
                if MeetingEcho.isEcho(line, in: state.record.lines) {
                    echoLinesDropped += 1
                    return
                }
            case .others:
                let echoed = Set(MeetingEcho.echoes(revealedBy: line, in: state.record.lines))
                if !echoed.isEmpty {
                    state.record.lines.removeAll { echoed.contains($0.id) }
                    echoLinesDropped += echoed.count
                }
            }
            MeetingLine.insert(line, into: &state.record.lines)
            store.saveSoon(state.record)
        }
    }

    private func show(volatile text: String, for speaker: MeetingSpeaker, in state: MeetingLiveState) {
        if speaker == .me, MeetingEcho.isEcho(
            volatile: text, lines: state.record.lines, callVolatile: state.volatile[.others] ?? "",
            now: Date().timeIntervalSince(state.record.startedAt)
        ) {
            state.volatile[.me] = ""
        } else {
            state.volatile[speaker] = text
        }
    }

    // MARK: The meeting's language

    /// The user's other language: the second when the meeting started in the first, and the first
    /// when it started in the second. `nil` when only one is set up.
    private func otherLanguage(than identifier: String) -> String? {
        guard let second = settings.effectiveSecondaryLocaleIdentifier else { return nil }
        let first = settings.localeIdentifier
        return Settings.localeKey(identifier) == Settings.localeKey(second) ? first : second
    }

    /// The recording is over: the last stretches get their language, and the record takes the
    /// language most of the meeting was held in. The notes' overview and the after-call pass's
    /// main reading go by that.
    private func settleLanguage(in state: MeetingLiveState) {
        guard weave != nil else { return }
        // The weave stays until the next meeting begins: a final that arrives after this still
        // has to go by the language of its stretch.
        take(weave!.finish(), in: state)
        let changes = weave?.changes ?? 0
        let languages = MeetingLanguageWeave.languages(of: state.record.lines, fallback: state.record.localeIdentifier)
        // Counts only: what was said stays out of the log.
        Log.engine.notice("meeting languages: \(languages.count, privacy: .public), \(changes, privacy: .public) changes")
        guard let main = languages.first, Settings.localeKey(main) != Settings.localeKey(state.record.localeIdentifier) else { return }
        state.record.localeIdentifier = main
        state.otherLanguageIdentifier = otherLanguage(than: main)
    }

    // MARK: Following the call's mute

    /// The user's microphone status for `app` now. The reads run off the main actor: the process
    /// list costs ~15 ms and the Accessibility read up to the search budget.
    private func micStatus(for app: MeetingApp) async -> MeetingMicStatus {
        let call: CallMicState = await Task.detached(priority: .userInitiated) {
            CallMuteReader.state(for: app, processes: MeetingDetector.audioProcesses())
        }.value
        return MeetingMicPolicy.status(
            app: app == .other ? nil : app.displayName,
            call: call,
            mutedInEdict: mutedInEdict,
            recordWhenUnsure: recordMeWhenUnsure
        )
    }

    private func startMicLoop() {
        micTask?.cancel()
        micTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.micPoll)
                guard let self else { return }
                await self.refreshMic()
            }
        }
    }

    /// Read the mute state and make the recorder and the board agree with it.
    private func refreshMic() async {
        guard let state = live, state.phase == .recording, let recorder else { return }
        let status = await micStatus(for: state.record.app)
        guard live === state else { return }
        apply(status, to: state, recorder: recorder)
    }

    private func apply(_ status: MeetingMicStatus, to state: MeetingLiveState, recorder: MeetingRecorder) {
        let changed = status.isRecording != state.micStatus.isRecording
        // `notice`, so it is kept: on 2026-12-02 two calls lost the user's side and the log could
        // not say whether this state had closed the microphone, because `info` is not stored.
        if status.logWord != state.micStatus.logWord {
            Log.engine.notice("meeting microphone: \(status.logWord, privacy: .public)")
        }
        state.micStatus = status
        if changed { Task { await recorder.setRecordingMe(status.isRecording) } }
    }

    private func toggleMuteMe() {
        guard let state = live, state.phase.isLive, let recorder else { return }
        mutedInEdict.toggle()
        // Immediately, not on the next poll: a key pressed to stop recording must stop it now.
        apply(MeetingMicPolicy.status(
            app: state.record.app == .other ? nil : state.record.app.displayName,
            call: mutedInEdict ? .unknown : .live,
            mutedInEdict: mutedInEdict,
            recordWhenUnsure: true
        ), to: state, recorder: recorder)
        Task { await refreshMic() }
    }

    private func recordMeAnyway() {
        recordMeWhenUnsure = true
        Task { await refreshMic() }
    }

    // MARK: Notes

    private func startNotesLoop() {
        notesTask?.cancel()
        notesTask = Task { [weak self] in
            guard await self?.notesAvailable() == true else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.notesTick)
                guard let self else { return }
                await self.notesStep(force: false)
            }
        }
    }

    /// `.localeUnsupported` still runs: Indonesian measures well although Apple does not list it
    /// (RECON, FoundationModels). Only a model that cannot run at all stops the notes.
    private func notesAvailable() async -> Bool {
        guard let state = live else { return false }
        if case .unavailable(let sentence) = await writer.availability(localeIdentifier: state.record.localeIdentifier) {
            state.notesStatus = .unavailable(sentence)
            return false
        }
        state.notesStatus = .waiting(nextAt: policy.nextDue(lastCardAt: nil, meetingStartedAt: state.record.startedAt))
        return true
    }

    /// One look at the transcript: write a card and update the summary if the policy says so.
    /// - Returns: true when a card was written.
    @discardableResult
    private func notesStep(force: Bool) async -> Bool {
        guard let state = live, !notesInFlight else { return false }
        if case .unavailable = state.notesStatus { return false }
        guard state.phase == .recording || state.phase == .finishing else { return false }
        let force = force || forceNotes
        let covered = state.record.cards.last?.to ?? 0
        // Only lines whose language is settled: the newest stretch may still be swapped for the
        // other reading, and a pointer written from it would outlive the swap.
        let settled = weave?.settledThrough ?? .infinity
        guard let batch = policy.batch(
            lines: settled == .infinity ? state.record.lines : state.record.lines.filter { $0.end <= settled },
            coveredThrough: covered,
            lastCardAt: state.record.cards.last?.createdAt,
            meetingStartedAt: state.record.startedAt,
            now: Date(),
            force: force
        ), !batch.isEmpty else { return false }

        forceNotes = false
        notesInFlight = true
        defer { notesInFlight = false }
        state.notesStatus = .writing
        // A stretch is noted in the language it was spoken in.
        let locale = MeetingLanguageWeave.language(of: batch, fallback: state.record.localeIdentifier)
        do {
            var card = try await writer.card(
                for: batch, earlier: state.record.cards, title: Self.notesTitle(state.record), localeIdentifier: locale,
                sidesKnown: state.record.sidesKnown
            )
            // The card always covers its whole batch, empty or not, so small talk is not re-sent.
            card.from = batch.first?.start ?? covered
            card.to = batch.last?.end ?? covered
            guard live === state else { return false }
            state.record.cards.append(card)
            store.saveSoon(state.record)
            if !card.isEmpty {
                do {
                    try await buildUp(state)
                } catch let failure as MeetingNotesFailure {
                    // Only the overview can fail here, and the one before it still stands. Not a
                    // reason to stop: at the end of a meeting there may be more stretches waiting.
                    Log.engine.notice("meeting overview kept as it was: \(failure.kind, privacy: .public)")
                }
                guard live === state else { return true }
            }
            state.notesStatus = .waiting(nextAt: policy.nextDue(lastCardAt: card.createdAt, meetingStartedAt: state.record.startedAt))
            Log.engine.info("meeting card: \(card.points.count + card.decisions.count + card.actions.count, privacy: .public) items from \(batch.count, privacy: .public) lines")
            return true
        } catch is CancellationError {
            return false
        } catch {
            state.notesStatus = .failed(error.localizedDescription)
            return false
        }
    }

    // MARK: Building the notes up

    /// The title as the notes are told it: nothing while it is still the one a meeting starts
    /// with. That one names the call app and the hour, and a model shown "Meeting: Microsoft Teams
    /// — 2 Dec 09:39" takes Teams for the subject.
    static func notesTitle(_ record: MeetingRecord) -> String {
        record.title == defaultTitle(app: record.app, at: record.startedAt) ? "" : record.title
    }

    /// Fit the newest card into the notes: into the topic still open when it is about the same
    /// thing, into a new topic when the talk has moved on (`MeetingOutline.continues`). The topic
    /// is then written again from all its cards, which is where it is decided what of the new
    /// stretch matters enough to stay; then the lists, then the overview.
    ///
    /// Throws what the overview throws — a `MeetingNotesFailure` — after the topic and the lists
    /// are already in place, or a cancellation.
    private func buildUp(_ state: MeetingLiveState) async throws {
        let cards = state.record.cards.filter { !$0.isEmpty }.sorted { $0.from < $1.from }
        guard let newest = cards.last else { return }
        var notes = state.record.notes ?? MeetingNotes(stage: .live)
        notes.stage = .live
        let title = Self.notesTitle(state.record)
        let lines = state.record.lines

        var open = notes.topics.last
        if !MeetingOutline.joinsOpenTopic(cards, lines: lines, open: open) { open = nil }
        let openCards = open.map { topic in cards.filter { $0.from >= topic.from - 0.001 && $0.id != newest.id } } ?? []
        // A topic is written in the language of its stretch, the overview in the meeting's.
        let fallback = state.record.localeIdentifier
        let topicLanguage = MeetingLanguageWeave.language(
            of: lines, from: (openCards.first ?? newest).from, to: newest.to, fallback: fallback
        )
        guard let topic = try await writer.topic(
            from: openCards + [newest], id: open?.id ?? UUID(), title: title, localeIdentifier: topicLanguage
        ), live === state else { return }
        if open == nil { notes.topics.append(topic) } else { notes.topics[notes.topics.count - 1] = topic }
        notes.decisions = MeetingOutline.decisions(cards)
        notes.followUps = MeetingOutline.followUps(cards)
        notes.openQuestions = MeetingOutline.openQuestions(state.record.cards)
        notes.updatedAt = Date()
        state.record.notes = notes
        store.saveSoon(state.record)

        let overview = try await writer.overview(
            title: title, topics: notes.topics, decisions: notes.decisions, followUps: notes.followUps,
            localeIdentifier: MeetingLanguageWeave.language(of: lines, fallback: fallback), finished: false
        )
        guard live === state else { return }
        notes.overview = overview
        notes.updatedAt = Date()
        state.record.notes = notes
        state.record.summary = notes.overviewLine
        state.record.summaryUpdatedAt = notes.updatedAt
        store.saveSoon(state.record)
    }

    // MARK: The closing pass

    private func record(_ id: UUID) -> MeetingRecord? {
        if let live, live.record.id == id { return live.record }
        return store.meetings.first { $0.id == id }
    }

    private func update(_ id: UUID, _ change: (inout MeetingRecord) -> Void) {
        if let live, live.record.id == id {
            change(&live.record)
            try? store.save(live.record)
        } else if var saved = store.meetings.first(where: { $0.id == id }) {
            change(&saved)
            try? store.save(saved)
        }
    }

    /// Write a finished meeting's notes: its cards cut into topics with every boundary chosen at
    /// once, the decisions and tasks merged, the overview.
    ///
    /// With `fromAccurate` the cards are first written afresh over the after-call transcript,
    /// which heard the meeting better than the live one did, and the notes are rebuilt on those.
    /// The pointers taken during the meeting stay as they were; they are the record of what the
    /// board showed.
    ///
    /// Works by id, on the open board's meeting or a saved one: the after-call pass finishes long
    /// after the board may have moved on.
    private func writeNotes(for id: UUID, fromAccurate: Bool) async {
        guard !closingNotes.contains(id), let record = record(id) else { return }
        let locale = record.localeIdentifier
        if case .unavailable = await writer.availability(localeIdentifier: locale) { return }
        closingNotes.insert(id)
        defer { closingNotes.remove(id) }

        let status: @MainActor (MeetingLiveState.NotesStatus) -> Void = { [weak self] status in
            guard let live = self?.live, live.record.id == id, !live.phase.isLive else { return }
            live.notesStatus = status
        }
        status(.finalising(done: 0, of: 0))
        let title = Self.notesTitle(record)
        let duration = record.duration ?? (record.lines.map(\.end).max() ?? 0)
        do {
            var cards = record.cards
            var lines = record.lines
            var stage = MeetingNotes.Stage.closed
            var before = 0
            if fromAccurate, let accurate = record.accurateLines, !accurate.isEmpty {
                lines = MeetingOutline.noteLines(accurate)
                let stretches = MeetingOutline.noteStretches(accurate).count
                let total = stretches + MeetingOutline.topicCount(cards: stretches, duration: duration) + 1
                cards = try await writer.cards(for: accurate, title: title, localeIdentifier: locale, sidesKnown: record.accurateSidesKnown) { done, _ in
                    Task { @MainActor in status(.finalising(done: done, of: total)) }
                }
                stage = .accurate
                before = stretches
            }
            let notes = try await writer.notes(
                cards: cards, lines: lines, title: title, localeIdentifier: locale, duration: duration,
                stage: stage, reusing: fromAccurate ? [] : record.notes?.topics ?? [],
                previousOverview: record.notes?.overview ?? record.summary
            ) { [before] done, of in
                Task { @MainActor in status(.finalising(done: before + done, of: before + of)) }
            }
            // Let the last progress hop land before the status is cleared.
            await Task.yield()
            guard !notes.topics.isEmpty else {
                status(.idle)
                return
            }
            update(id) { record in
                record.notes = notes
                if !notes.overview.isEmpty { record.summary = notes.overviewLine }
                record.summaryUpdatedAt = notes.updatedAt
            }
            status(.idle)
            Log.engine.notice("meeting notes closed: \(notes.topics.count, privacy: .public) topics, \(notes.decisions.count, privacy: .public) decisions, \(notes.followUps.count, privacy: .public) follow-ups, stage \(stage.rawValue, privacy: .public)")
        } catch is CancellationError {
            status(.idle)
        } catch {
            status(.failed(error.localizedDescription))
        }
    }

    // MARK: Board actions

    private func boardActions() -> MeetingBoardActions {
        MeetingBoardActions(
            stop: { [weak self] in self?.stop() },
            pauseOrResume: { [weak self] in self?.pauseOrResume() },
            notesNow: { [weak self] in
                guard let self else { return }
                self.forceNotes = true
                Task { await self.notesStep(force: true) }
            },
            rename: { [weak self] title in
                guard let self, let state = self.live else { return }
                let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                state.record.title = trimmed
                self.store.saveSoon(state.record)
            },
            revealFolder: { [weak self] in
                guard let self, let state = self.live else { return }
                NSWorkspace.shared.activateFileViewerSelecting([self.store.folder(for: state.record.id)])
            },
            saveMarkdown: { [weak self] in
                guard let state = self?.live else { return nil }
                return MeetingMarkdownFile.save(state.record)
            },
            toggleMuteMe: { [weak self] in self?.toggleMuteMe() },
            recordMeAnyway: { [weak self] in self?.recordMeAnyway() },
            renameVoice: { [weak self] letter, name in
                guard let self, let state = self.live else { return }
                MeetingVoices.rename(letter, to: name, in: &state.record)
                self.store.saveSoon(state.record)
            },
            setVoiceMine: { [weak self] letter, isMine in
                guard let self, let state = self.live else { return }
                MeetingVoices.setMine(letter, isMine, in: &state.record)
                self.store.saveSoon(state.record)
            },
            playLine: { [weak self] line in self?.play(line) },
            rewriteNotes: { [weak self] in
                guard let self, let state = self.live, state.phase == .finished else { return }
                let id = state.record.id
                let accurate = state.record.accurateLines?.isEmpty == false
                Task { await self.writeNotes(for: id, fromAccurate: accurate) }
            },
            transcribeAgain: { [weak self] in
                guard let self, let state = self.live, state.phase == .finished else { return }
                self.queueAccuratePass(state.record.id)
            },
            readInOtherLanguage: { [weak self] in
                guard let self, let state = self.live, state.phase == .finished,
                      let other = self.otherLanguage(than: state.record.localeIdentifier) else { return }
                // The after-call pass reads the recording again with the other language as its
                // main one, and the notes are rewritten from it; what the first made of it is
                // dropped. Stretches the live transcript kept in the first are still read in it.
                state.otherLanguageIdentifier = self.otherLanguage(than: other)
                state.record.localeIdentifier = other
                state.record.accurateLines = nil
                state.record.accuratePass = .none
                state.record.speakerNames = nil
                self.store.saveSoon(state.record)
                self.queueAccuratePass(state.record.id)
            }
        )
    }

    // MARK: Playing a line

    /// Play one line of a finished meeting from its recording, or stop it if it is the one playing.
    ///
    /// The mixed file when the after-call pass made one — its clock is the transcript's — and the
    /// speaker's own track otherwise. Nothing is played during a recording: the sound would go
    /// straight back into the call's track.
    private func play(_ line: MeetingLine) {
        guard let state = live, !isRecording else { return }
        if state.playingLineID == line.id {
            playback.stop()
            state.playingLineID = nil
            return
        }
        let folder = store.folder(for: state.record.id)
        let candidates = ["mixed.m4a"] + [state.record.audioFiles[line.speaker]].compactMap { $0 }
        guard let file = candidates.map({ folder.appendingPathComponent($0) })
            .first(where: { FileManager.default.fileExists(atPath: $0.path) })
        else {
            state.playingLineID = nil
            return
        }
        let id = line.id
        let started = playback.play(file, from: line.start, to: line.end) { [weak self] in
            guard let state = self?.live, state.playingLineID == id else { return }
            state.playingLineID = nil
        }
        state.playingLineID = started ? id : nil
    }

    public func pauseOrResume() {
        guard let state = live, let recorder else { return }
        switch state.phase {
        case .recording:
            state.phase = .paused
            Task { await recorder.pause() }
        case .paused:
            state.phase = .recording
            Task { await recorder.resume() }
        default:
            break
        }
    }

    /// Open the board of a saved meeting (read-only: it is not live).
    public func open(_ record: MeetingRecord) {
        if let live, live.record.id == record.id {
            windows.showBoard()
            return
        }
        guard !isRecording else {
            windows.showBoard()
            return
        }
        let state = MeetingLiveState(record: record, phase: .finished)
        state.otherLanguageIdentifier = otherLanguage(than: record.localeIdentifier)
        live = state
        windows.attachBoard(state: state, actions: boardActions())
        windows.showBoard()
    }

    public func showBoard() { windows.showBoard() }

    public func delete(_ record: MeetingRecord) {
        if live?.record.id == record.id {
            guard !isRecording else { return }
            live = nil
            windows.closeBoard()
        }
        try? store.delete(record.id)
    }

    // MARK: Stop

    public func stop() {
        guard let state = live, state.phase.isLive || state.phase == .starting else { return }
        endCountdown?.cancel()
        windows.hideEnded()
        notesTask?.cancel()
        notesTask = nil
        micTask?.cancel()
        micTask = nil
        state.phase = .finishing
        detector?.recordingStopped()
        Task { await finish(state) }
    }

    private func finish(_ state: MeetingLiveState) async {
        if let recorder {
            await recorder.stop()
        }
        await Task.yield()
        settleLanguage(in: state)
        recorder = nil
        state.record.endedAt = Date()
        state.volatile = [:]

        // The last stretch gets its card, and the summary its last update, before the meeting is
        // called finished — this is the recap the user is most likely to read out. A card already
        // being written when Stop was pressed is waited for, or this step would be skipped.
        while notesInFlight { try? await Task.sleep(for: .milliseconds(200)) }
        while await notesStep(force: true) {}

        state.phase = .finished
        if case .writing = state.notesStatus { state.notesStatus = .idle }
        if case .waiting = state.notesStatus { state.notesStatus = .idle }
        do {
            try store.save(state.record)
        } catch {
            Log.data.error("meeting save failed")
        }
        Log.engine.notice("meeting finished: \(state.record.lines.count, privacy: .public) lines, \(state.record.cards.count, privacy: .public) cards, \(self.echoLinesDropped, privacy: .public) microphone lines dropped as echo")
        // The closing pass before the after-call one, not beside it: they would share the machine,
        // and the notes are what the user is waiting for.
        await writeNotes(for: state.record.id, fromAccurate: false)
        queueAccuratePass(state.record.id)
    }

    // MARK: After the call

    /// Ask for a finished meeting's accurate, speaker-labelled transcript from `transcribe-meeting`.
    ///
    /// Queued rather than started. On 2026-12-02 a second call was recorded a minute after the
    /// first ended: starting it cancelled the first meeting's pass, the meeting was left with
    /// "Stopped before it finished", and nothing ever ran it again. Now a pass a recording
    /// interrupts goes back to the front of the queue and runs when the recording is over.
    private func queueAccuratePass(_ id: UUID) {
        guard settings.meetingAccuratePass, MeetingTool.locate() != nil else { return }
        guard accurateRunning != id, !accurateQueue.contains(id) else { return }
        accurateQueue.append(id)
        update(id) { $0.accuratePass = .waiting }
        runNextAccuratePass()
    }

    /// Stop the running pass for a recording that is about to start, keeping its place.
    private func pauseAccuratePass() {
        guard let id = accurateRunning else { return }
        accurateSetAside.insert(id)
        accurateTask?.cancel()
    }

    /// Start the next waiting pass, if nothing is recording and none is running. Slow on purpose
    /// (about 1.5 minutes per 5 of audio), so it runs in the background and its result lands in
    /// the meeting's folder.
    private func runNextAccuratePass() {
        guard accurateRunning == nil, !isRecording, !accurateQueue.isEmpty else { return }
        let id = accurateQueue.removeFirst()
        guard let tool = MeetingTool.locate(), let record = record(id) else {
            update(id) { $0.accuratePass = .failed(reason: "The transcribe-meeting command was not found.") }
            runNextAccuratePass()
            return
        }
        let folder = store.folder(for: id)
        let tracks = record.audioFiles.values.sorted().map { folder.appendingPathComponent($0) }
        guard !tracks.isEmpty else {
            update(id) { $0.accuratePass = .failed(reason: "This meeting has no audio to transcribe.") }
            runNextAccuratePass()
            return
        }
        let language = MeetingTool.languageCode(forLocale: record.localeIdentifier)
        // A meeting held in two languages: the stretches the live transcript kept in the other
        // one are read in it after the call too. Forced to one language Whisper translates the
        // rest (RECON, "A meeting in two languages"), and it cannot find the stretches itself.
        let other = otherLanguage(than: record.localeIdentifier)
        let stretches = other == nil ? [] : MeetingLanguageWeave.stretches(of: record.lines, notIn: record.localeIdentifier)
        let otherCode = other.map(MeetingTool.languageCode(forLocale:))
        var codes = [language: record.localeIdentifier]
        if let other, let otherCode { codes[otherCode] = other }
        accurateRunning = id
        update(id) { $0.accuratePass = .running }
        Log.engine.notice("after-call pass started; \(self.accurateQueue.count, privacy: .public) waiting")
        accurateTask = Task { [weak self] in
            let mixed = folder.appendingPathComponent("mixed.m4a")
            var outcome: MeetingAccuratePass
            var transcript: MeetingTranscript?
            // The language the recording turned out to be in, when that is not the record's.
            var foundLanguage: String?
            do {
                try await MeetingRecorder.mixdown(tracks, to: mixed)
                var read = try await tool.run(audio: mixed, language: language, stretches: stretches, otherLanguage: otherCode)
                // Forced to the wrong language Whisper translates, fluently, and its two readers
                // then dispute most lines (RECON, "The language of a meeting"). When the tool
                // says so, the recording is read in the user's other language as well and the
                // reading the readers agree on more is the one kept.
                // Not for a meeting whose stretches were named: its languages were found while
                // it ran, and one language for all of it would undo that.
                if stretches.isEmpty, read.twoReaders?.languageInDoubt == true, let other = self?.otherLanguage(than: record.localeIdentifier) {
                    Log.engine.notice("after-call pass: the readers dispute the language; reading again in the other one")
                    let again = try await tool.run(audio: mixed, language: MeetingTool.languageCode(forLocale: other))
                    if let first = read.twoReaders?.disputedShare, let second = again.twoReaders?.disputedShare, second < first {
                        read = again
                        foundLanguage = other
                    }
                }
                let file = "accurate-transcript.md"
                try Data(Self.markdown(read).utf8).write(to: folder.appendingPathComponent(file), options: .atomic)
                transcript = read
                outcome = .done(file: file)
            } catch is CancellationError {
                outcome = .failed(reason: "Stopped before it finished.")
            } catch {
                outcome = .failed(reason: error.localizedDescription)
            }
            guard let self else { return }
            self.accurateRunning = nil
            if transcript == nil, self.accurateSetAside.remove(id) != nil {
                // Interrupted by a recording, not failed: back to the front of the queue.
                outcome = .waiting
                self.accurateQueue.insert(id, at: 0)
                Log.engine.notice("after-call pass set aside for a recording")
            } else {
                self.accurateSetAside.remove(id)
                Log.engine.notice("after-call pass ended: \(transcript == nil ? "failed" : "done", privacy: .public)")
            }
            // The turns become the meeting's own lines, with the voices apart and the user's own
            // voice found by which track had words when it spoke. See `MeetingVoices`.
            let fillers = self.settings.removeFillers
            func finish(_ record: inout MeetingRecord) {
                record.accuratePass = outcome
                guard let transcript else { return }
                if let foundLanguage { record.localeIdentifier = foundLanguage }
                let lines = MeetingVoices.lines(
                    from: transcript, live: record.lines,
                    fillersIn: fillers ? record.localeIdentifier : nil,
                    languages: foundLanguage == nil ? codes : [:]
                )
                if !lines.isEmpty { record.accurateLines = lines }
            }
            self.update(id, finish)
            if let foundLanguage, let state = self.live, state.record.id == id {
                state.otherLanguageIdentifier = self.otherLanguage(than: foundLanguage)
            }
            // The notes again, on the transcript that heard the meeting better.
            if transcript != nil { await self.writeNotes(for: id, fromAccurate: true) }
            self.runNextAccuratePass()
        }
    }

    /// Meetings a previous run of Edict left mid-pass. Nothing is running for them now, so they are
    /// marked as stopped, which is what makes the board offer to run the pass again.
    private func settleStaleAccuratePasses() {
        for record in store.meetings where record.id != accurateRunning && !accurateQueue.contains(record.id) {
            switch record.accuratePass {
            case .running, .waiting:
                update(record.id) { $0.accuratePass = .failed(reason: "Edict quit before it finished.") }
            case .none, .done, .failed:
                break
            }
        }
    }

    /// The tool's transcript as a readable file: one line per turn, with the speaker letter.
    static func markdown(_ transcript: MeetingTranscript) -> String {
        var out = "# Accurate transcript\n\nSpeakers are letters from the speaker model, not names.\n\n"
        for line in transcript.lines {
            let stamp = String(format: "%02d:%02d", Int(line.start) / 60, Int(line.start) % 60)
            let speaker = line.speaker.map { "\($0): " } ?? ""
            out += "[\(stamp)] \(speaker)\(line.text)\n\n"
        }
        return out
    }
}

// MARK: - Windows

/// The board window and the two small floating panels.
///
/// AppKit rather than SwiftUI scenes: the controller has to open these from a hot key, a detection
/// callback and a menu, none of which has an `openWindow` environment value to hand.
@MainActor
final class MeetingWindows {

    private var board: NSWindow?
    private var offer: NSPanel?
    private var ended: NSPanel?

    func attachBoard(state: MeetingLiveState, actions: MeetingBoardActions) {
        let root = MeetingBoardView(state: state, actions: actions)
        if let board {
            board.contentView = NSHostingView(rootView: root)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Meeting"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 900, height: 600)
        window.contentView = NSHostingView(rootView: root)
        window.setFrameAutosaveName("edict.meeting-board")
        window.center()
        board = window
    }

    func showBoard() {
        NSApp.activate(ignoringOtherApps: true)
        board?.makeKeyAndOrderFront(nil)
    }

    func closeBoard() { board?.close() }

    func showOffer(app: MeetingApp, onRecord: @escaping () -> Void, onNotNow: @escaping () -> Void,
                   onNeverForApp: @escaping () -> Void) {
        let view = MeetingOfferView(app: app, onRecord: onRecord, onNotNow: onNotNow, onNeverForApp: onNeverForApp)
        offer = present(view, replacing: offer, label: "Record this meeting?")
    }

    func hideOffer() {
        offer?.orderOut(nil)
    }

    func showEnded(app: MeetingApp, secondsLeft: Int, onKeepRecording: @escaping () -> Void,
                   onStopNow: @escaping () -> Void) {
        let view = MeetingEndedView(app: app, secondsLeft: secondsLeft, onKeepRecording: onKeepRecording, onStopNow: onStopNow)
        ended = present(view, replacing: ended, label: "Meeting ended")
    }

    func hideEnded() {
        ended?.orderOut(nil)
    }

    /// A floating, non-activating panel in the top-right corner of the main screen: it must never take
    /// focus from the call the user is in.
    private func present<V: View>(_ view: V, replacing existing: NSPanel?, label: String) -> NSPanel {
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let panel = existing ?? {
            let panel = MeetingPanel(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.isReleasedWhenClosed = false
            panel.setAccessibilityLabel(label)
            panel.setAccessibilitySubrole(.systemFloatingWindow)
            return panel
        }()
        panel.contentView = host
        panel.setContentSize(size)
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameTopLeftPoint(NSPoint(x: frame.maxX - size.width - 16, y: frame.maxY - 16))
        }
        panel.orderFrontRegardless()
        return panel
    }
}

/// Clickable but never key: a click on RECORD must not pull focus out of the call.
final class MeetingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Markdown file

/// DOWNLOAD MARKDOWN: a save panel opened on Downloads with the meeting's name filled in, so one
/// Return saves it. A panel rather than a silent write to `~/Downloads` because the panel is what
/// grants the folder — a direct write would raise the Downloads privacy prompt, and a "Don't Allow"
/// there would fail every save after it with nothing on screen to say why.
enum MeetingMarkdownFile {

    @MainActor
    static func save(_ record: MeetingRecord) -> ActionReport? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = MeetingStore.markdownFilename(for: record)
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return write(record, to: url)
    }

    /// The write on its own, so a refused destination can be tested without a panel.
    static func write(_ record: MeetingRecord, to url: URL) -> ActionReport {
        do {
            try Data(MeetingStore.markdown(record).utf8).write(to: url, options: .atomic)
            Log.data.info("Saved a meeting as Markdown.")
            return .done("Saved")
        } catch {
            Log.data.error("Could not save the meeting's Markdown: \(error.localizedDescription, privacy: .public)")
            return .failed("Not saved")
        }
    }
}

// MARK: - Playback

/// Plays a stretch of a meeting's recording.
///
/// `AVAudioPlayer` rather than an engine: one file, one stretch, no mixing. A little is played
/// before the line and after it, because the tool's turn boundaries are good to about a second and
/// a line cut at its first syllable is harder to check than one with a breath of lead-in.
@MainActor
final class MeetingPlayback {

    nonisolated static let leadIn: TimeInterval = 0.6
    nonisolated static let tail: TimeInterval = 0.4

    private var player: AVAudioPlayer?
    private var stopTask: Task<Void, Never>?

    /// The stretch actually played for a line from `start` to `end` in a file `duration` long.
    nonisolated static func window(start: TimeInterval, end: TimeInterval, duration: TimeInterval) -> ClosedRange<TimeInterval>? {
        guard duration > 0, start < duration else { return nil }
        let from = max(0, start - leadIn)
        let to = min(duration, max(end, start) + tail)
        return to > from ? from...to : nil
    }

    /// - Returns: false when the file could not be opened or the line lies outside it.
    func play(_ file: URL, from start: TimeInterval, to end: TimeInterval, finished: @escaping @MainActor () -> Void) -> Bool {
        stop()
        guard let player = try? AVAudioPlayer(contentsOf: file),
              let window = Self.window(start: start, end: end, duration: player.duration) else { return false }
        player.currentTime = window.lowerBound
        guard player.play() else { return false }
        self.player = player
        let length = window.upperBound - window.lowerBound
        stopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(length))
            guard !Task.isCancelled else { return }
            self?.player?.stop()
            self?.player = nil
            finished()
        }
        return true
    }

    func stop() {
        stopTask?.cancel()
        stopTask = nil
        player?.stop()
        player = nil
    }
}
