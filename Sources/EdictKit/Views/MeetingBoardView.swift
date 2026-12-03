import SwiftUI

// MARK: - Metrics

/// The board's own geometry and its three reading sizes.
///
/// The reading sizes are the one place the board leaves `D.type`: the token set stops at 13pt body,
/// and the running summary is written to be *read aloud* from a laptop at arm's length. They are stated
/// here, once, as token candidates (see the report that came with this file) rather than as literals
/// scattered through the views.
enum MeetingBoardMetrics {

    /// The window's floor. The main window's own minimum, so the board can never be smaller than the
    /// window it was opened from.
    static var windowMin: CGSize { D.size.windowMin }                       // 900 × 600
    /// The size the board opens at.
    static let windowIdeal = CGSize(width: 1_200, height: 760)

    /// A column below this stops being a column. Three of them plus the gutters fit 900.
    static let columnMin: CGFloat = 260

    /// The time column on a transcript line. The same 42pt `TranscriptRow` measured for `HH:mm` at
    /// `D.type.counterSmall`: `mm:ss` is the same five glyphs.
    static let timeColumn: CGFloat = 42
    /// "Them" at `D.type.bodyEmphasis` plus its colon, with a hair to spare.
    static let speakerColumn: CGFloat = 40
    /// The speaker column once the voices are apart: "Speaker A:" fits, and a longer name the user
    /// typed is cut with an ellipsis rather than pushing the text column about line by line.
    static let namedSpeakerColumn: CGFloat = 84
    /// The widest the speaker column grows for a typed name. Past it the name is cut.
    static let speakerColumnMax: CGFloat = 132
    /// How many voices the naming list shows before it scrolls.
    static let voiceRowsShown = 6

    /// The speaker column for labels up to `count` characters: about 7.4pt a character at
    /// `D.type.bodyEmphasis`, plus the colon.
    static func speakerWidth(forCharacters count: Int) -> CGFloat {
        min(speakerColumnMax, max(namedSpeakerColumn, CGFloat(count + 1) * 7.4))
    }

    /// How close to the bottom counts as "at the bottom" for auto-scroll. One body line: a user who
    /// is within a line of the end has not scrolled away to read something.
    static let pinSlack: CGFloat = 20

    /// The tell-tale square in a lit channel. `StatusReadout`'s own 5pt square.
    static let tellTale: CGFloat = 5
    /// A lit channel's height: `StatusReadout`'s 18pt, so the two read as one family.
    static var channelHeight: CGFloat { D.size.troughHeight * 3 }

    /// The "So far" column's summary. 16pt with 5pt of extra leading: read at a glance during the
    /// call, so a step above body but nowhere near the teleprompter.
    static let summaryType = D.TypeStyle(font: .system(size: 16, weight: .regular), lineSpacing: 5)

    // ---- Read-out mode -------------------------------------------------------------------

    /// The teleprompter's text. 30pt regular with 40% extra leading: read aloud to a room from a
    /// laptop, so legibility at a metre beats density.
    static let readOutType = D.TypeStyle(font: .system(size: 30, weight: .regular), lineSpacing: 12)
    /// The decided / to-do lists under it: a step down, so the summary stays the thing being read.
    static let readOutListType = D.TypeStyle(font: .system(size: 24, weight: .regular), lineSpacing: 8)
    /// A list heading in the teleprompter. Silkscreen in shape, larger than any panel label because
    /// it sits on a lit display, not on the chassis.
    static let readOutHeading = D.TypeStyle(
        font: .system(size: 15, weight: .bold).width(.condensed),
        tracking: 2,
        textCase: .uppercase
    )
    /// The teleprompter's measure, for ~60 characters a line — what a reader takes in one sweep.
    /// Rendered and counted: at 880pt the fixture summary's first line ran to 70 characters
    /// (≈12.6pt a character at 30pt), so the measure is 760.
    static let readOutMeasure: CGFloat = 760
}

// MARK: - The board

/// The meeting board: what the user watches during a call.
///
/// Three columns on one deck — the live transcript, the pointers jotted down every couple of
/// minutes, and the running summary — under a header carrying the lamp, the clock, the two tracks
/// and the transport. READ OUT turns the whole window into a teleprompter of the summary, because
/// the point of the summary is to be read aloud to the attendees as a recap.
///
/// The board only reads `MeetingLiveState` and calls back through `MeetingBoardActions`; it owns
/// nothing but its own presentation (which mode it is in, the title being edited, whether the
/// transcript is pinned to the bottom).
public struct MeetingBoardView: View {

    private let state: MeetingLiveState
    private let actions: MeetingBoardActions
    /// Render-harness escape hatch: `ImageRenderer` does not rasterise a `ScrollView`'s contents, so
    /// with this set every column is drawn unscrolled and clipped instead — the transcript to its
    /// bottom, which is what auto-scroll shows in the app.
    private let unbounded: Bool
    /// Render-harness clock. `nil` in the app, where a timeline drives the clock.
    private let fixedNow: Date?
    /// Render-harness only: opens the transcript column's list of voices.
    private let namingVoices: Bool

    @State private var readingOut: Bool
    @State private var titleDraft: String
    @FocusState private var titleFocused: Bool

    public init(state: MeetingLiveState, actions: MeetingBoardActions) {
        self.init(state: state, actions: actions, unbounded: false)
    }

    init(
        state: MeetingLiveState,
        actions: MeetingBoardActions,
        unbounded: Bool,
        readingOut: Bool = false,
        namingVoices: Bool = false,
        now: Date? = nil
    ) {
        self.namingVoices = namingVoices
        self.state = state
        self.actions = actions
        self.unbounded = unbounded
        self.fixedNow = now
        self._readingOut = State(initialValue: readingOut)
        self._titleDraft = State(initialValue: state.record.title)
    }

    public var body: some View {
        Group {
            if readingOut {
                MeetingReadOut(
                    state: state,
                    unbounded: unbounded,
                    fixedNow: fixedNow,
                    leave: { readingOut = false }
                )
            } else {
                board
            }
        }
        .frame(
            minWidth: MeetingBoardMetrics.windowMin.width,
            idealWidth: MeetingBoardMetrics.windowIdeal.width,
            maxWidth: .infinity,
            minHeight: MeetingBoardMetrics.windowMin.height,
            idealHeight: MeetingBoardMetrics.windowIdeal.height,
            maxHeight: .infinity
        )
        .background(D.surface.deckPaint)
        .animation(D.motion.pane, value: readingOut)
        .onChange(of: state.record.title) { _, new in
            if !titleFocused { titleDraft = new }
        }
    }

    // MARK: Board

    private var board: some View {
        VStack(spacing: 0) {
            header
            SeamDivider(.horizontal, depth: .channel, inset: D.radius.chassis)
            if !alerts.isEmpty {
                MeetingAlertStrip(alerts: alerts)
                SeamDivider(.horizontal, depth: .channel, inset: D.radius.chassis)
            }
            HStack(alignment: .top, spacing: D.space.md) {
                TranscriptColumn(state: state, actions: actions, unbounded: unbounded, namingVoices: namingVoices)
                PointersColumn(state: state, unbounded: unbounded)
                SoFarColumn(state: state, unbounded: unbounded, fixedNow: fixedNow)
            }
            .padding(D.space.md)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The faults worth a line of their own: a track that is not delivering, a meeting that failed.
    private var alerts: [MeetingAlertStrip.Alert] {
        var out: [MeetingAlertStrip.Alert] = []
        if case .failed(let sentence) = state.phase {
            out.append(.init(headline: "Recording stopped", detail: sentence))
        }
        // Not recording the user is said in words, every time: it is the one state where a quiet
        // board could be mistaken for a broken one, and the one the user most needs to trust.
        if state.phase.isLive, let sentence = state.micStatus.sentence {
            out.append(.init(headline: state.micStatus.isRecording ? "Recording you" : "Not recording you", detail: sentence))
        }
        if state.phase == .finished {
            // Half a conversation reads like a whole one unless something says otherwise.
            if state.record.mySideMissing {
                out.append(.init(headline: "Your side is missing", detail: Self.mySideMissingSentence))
            }
            switch state.record.accuratePass {
            case .failed(let reason):
                out.append(.init(
                    headline: "No accurate transcript",
                    detail: "The after-call pass did not finish: \(reason) Choose ACCURATE TRANSCRIPT to run it again."
                ))
            case .waiting:
                out.append(.init(
                    headline: "Accurate transcript waiting",
                    detail: "The after-call pass for this meeting starts when the current recording or pass is over."
                ))
            case .none, .running, .done:
                break
            }
        }
        for speaker in MeetingSpeaker.allCases {
            if let problem = state.trackProblem[speaker] {
                out.append(.init(headline: "\(speaker.trackName) track", detail: problem))
            }
        }
        return out
    }

    static let mySideMissingSentence = "Nothing you said is in this recording. Edict heard only the other side, "
        + "so the notes are half the conversation, and any voice marked Me below is theirs."

    // MARK: Header

    private var header: some View {
        PanelSurface(material: .brushed, radius: D.radius.square, inset: D.space.md) {
            VStack(alignment: .leading, spacing: D.space.sm) {
                HStack(alignment: .center, spacing: D.space.md) {
                    PanelSurface(material: .plastic, inset: D.space.sm) {
                        HStack(spacing: D.space.xs) {
                            RecordLamp(lampMode)
                            MeetingLitChannel(phaseWord, lamp: phaseLamp, template: "Finishing")
                        }
                    }
                    .fixedSize()

                    titleField

                    VStack(alignment: .trailing, spacing: D.space.labelGap) {
                        MeetingTicking(fixedNow: fixedNow, running: state.phase != .finished) { now in
                            SegmentCounter(.duration(state.elapsed(at: now)), scale: .large)
                        }
                        SilkscreenLabel(clockLabel)
                            .silkscreenDecorative()
                    }
                    .fixedSize()
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(clockLabel)
                }

                HStack(alignment: .center, spacing: D.space.md) {
                    // Gone once the meeting is saved: two channels reading OFF say nothing the
                    // lamp and the SAVED channel have not already said.
                    HStack(spacing: D.space.sm) {
                        ForEach(state.phase == .finished ? [] : MeetingSpeaker.allCases, id: \.self) { speaker in
                            MeetingTrackChannel(
                                speaker: speaker,
                                live: state.trackLive[speaker] ?? false,
                                problem: state.trackProblem[speaker] != nil,
                                recording: state.phase.isLive
                            )
                        }
                    }
                    .fixedSize()

                    Spacer(minLength: D.space.sm)

                    transport
                }
            }
        }
    }

    /// A running meeting has an elapsed time; a saved one has a length.
    private var clockLabel: String { state.phase == .finished ? "Length" : "Elapsed" }

    private var titleField: some View {
        VStack(alignment: .leading, spacing: D.space.labelGap) {
            RecessedWell(fill: .list, inset: D.space.xs) {
                if unbounded {
                    // `TextField` is AppKit underneath and `ImageRenderer` draws it as a yellow
                    // "prohibited" placeholder, so the harness prints the same words as text.
                    Text(titleDraft)
                        .typeStyle(D.type.bodyEmphasis)
                        .foregroundStyle(D.color.textPrimary)
                        .lineLimit(1)
                        .padding(.horizontal, D.space.xs)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    TextField("Meeting title", text: $titleDraft)
                        .textFieldStyle(.plain)
                        .typeStyle(D.type.bodyEmphasis)
                        .foregroundStyle(D.color.textPrimary)
                        .focused($titleFocused)
                        .onSubmit(commitTitle)
                        .onChange(of: titleFocused) { _, focused in
                            if !focused { commitTitle() }
                        }
                        .padding(.horizontal, D.space.xs)
                        .accessibilityLabel("Meeting title")
                }
            }
            .frame(maxWidth: .infinity)
            .focusRing(titleFocused)

            HStack(spacing: D.space.sm) {
                SilkscreenLabel(state.record.app.displayName, weight: .tiny)
                SilkscreenLabel(MeetingDigest.startLine(state.record.startedAt), weight: .tiny)
                // Only where there is a choice: with one language set up there is nothing to say.
                // A meeting held in both names both, the one most of it was in first.
                if state.otherLanguageIdentifier != nil {
                    let languages = MeetingLanguageWeave.label(
                        of: state.record.accurateLines ?? state.record.lines, fallback: state.record.localeIdentifier
                    )
                    SilkscreenLabel(languages, weight: .tiny)
                        .accessibilityLabel("Read as \(languages)")
                }
            }
        }
    }

    private func commitTitle() {
        let trimmed = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            titleDraft = state.record.title
            return
        }
        guard trimmed != state.record.title else { return }
        actions.rename(trimmed)
    }

    // MARK: Transport

    /// The keys, by phase. STOP sits last, past a seam, and is the widest key with a glyph on it:
    /// a role never changes a cap's colour in this design, so prominence is position and size.
    @ViewBuilder
    private var transport: some View {
        HStack(spacing: D.space.sm) {
            switch state.phase {
            case .starting, .recording, .paused, .finishing:
                TapeButton(
                    state.phase == .paused ? "Resume" : "Pause",
                    isLatched: state.phase == .paused,
                    minWidth: D.size.buttonHeight * 2.8,
                    action: actions.pauseOrResume
                )
                .disabled(!state.phase.isLive)
                .accessibilityLabel(state.phase == .paused ? "Resume recording" : "Pause recording")

                TapeButton(
                    state.micStatus == .mutedInEdict ? "Unmute me" : "Mute me",
                    isLatched: state.micStatus == .mutedInEdict,
                    action: actions.toggleMuteMe
                )
                .disabled(!state.phase.isLive)
                .accessibilityLabel(state.micStatus == .mutedInEdict ? "Record my microphone again" : "Stop recording my microphone")
                .help("Stops Edict recording your microphone, whatever the call app says.")

                TapeButton("Notes now", action: actions.notesNow)
                    .disabled(!canWriteNotesNow)
                    .help("Writes pointers now from whatever is new, without waiting.")

                readOutKey

                SeamDivider(.vertical)
                    .frame(height: D.size.buttonHeight)

                TapeButton(role: .stop, minWidth: D.size.buttonHeight * 3.4, action: actions.stop) {
                    HStack(spacing: D.space.xs) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 9, weight: .bold))
                        Text("Stop")
                    }
                }
                .disabled(state.phase == .finishing)
                .accessibilityLabel("Stop recording")
                .help("Stops recording, writes the last pointers and the final notes, and saves.")

            case .finished, .failed:
                ReportingButton("Download Markdown", template: "Download Markdown") {
                    actions.saveMarkdown()
                }
                .help("Saves the title, notes, pointers and transcript as a Markdown file, named by date and title, in Downloads.")

                TapeButton("Show in Finder", action: actions.revealFolder)
                    .help("Shows the meeting's folder: its audio tracks and meeting.json.")

                TapeButton("Rewrite notes", action: actions.rewriteNotes)
                    .disabled(!canRewriteNotes)
                    .help("Writes the notes again from the best transcript there is: an overview, the topics with their main points, what was decided, and what is to do after the meeting.")

                if canTranscribeAgain {
                    TapeButton("Accurate transcript", action: actions.transcribeAgain)
                        .help("Runs the after-call pass for this meeting: a slower, more accurate transcript with the voices apart, and the notes rewritten from it.")
                }

                if let other = otherLanguageToReadIn {
                    TapeButton("Read in \(MeetingLanguageWatch.name(other))", action: actions.readInOtherLanguage)
                        .help("For a meeting written down in the wrong language. Runs the after-call pass over the recording again with \(MeetingLanguageWatch.name(other)) as its main language instead of \(MeetingLanguageWatch.name(state.record.localeIdentifier)), and rewrites the notes from it.")
                }

                readOutKey
            }
        }
        .fixedSize()
    }

    /// The language a finished meeting's recording can be read again in: the user's other one,
    /// while no pass is waiting or running.
    private var otherLanguageToReadIn: String? {
        guard state.phase == .finished, !state.record.audioFiles.isEmpty else { return nil }
        switch state.record.accuratePass {
        case .waiting, .running: return nil
        case .none, .done, .failed: return state.otherLanguageIdentifier
        }
    }

    /// A finished meeting with audio whose after-call pass failed or was never run.
    private var canTranscribeAgain: Bool {
        guard state.phase == .finished, !state.record.audioFiles.isEmpty, state.record.accurateLines == nil else { return false }
        switch state.record.accuratePass {
        case .failed, .none: return true
        case .waiting, .running, .done: return false
        }
    }

    private var readOutKey: some View {
        TapeButton("Read out", isLatched: readingOut) { readingOut.toggle() }
            .accessibilityLabel("Read out the notes")
            .help("Shows the notes large, to read to the attendees. Esc leaves.")
    }

    private var canRewriteNotes: Bool {
        guard state.phase == .finished, !state.record.cards.isEmpty || state.record.accurateLines != nil else { return false }
        switch state.notesStatus {
        case .finalising, .unavailable: return false
        default: return true
        }
    }

    private var canWriteNotesNow: Bool {
        guard state.phase == .recording || state.phase == .paused else { return false }
        switch state.notesStatus {
        case .writing, .unavailable: return false
        default: return true
        }
    }

    // MARK: Phase words

    private var lampMode: RecordLamp.Mode {
        switch state.phase {
        case .starting: .armed
        case .recording: .recording
        case .paused, .finishing, .finished: .off
        case .failed: .fault
        }
    }

    private var phaseWord: String { state.phase.word }

    private var phaseLamp: MeetingLitChannel.Lamp {
        switch state.phase {
        case .recording: .lit
        case .starting, .paused, .finishing: .dim
        case .finished: .hollow
        case .failed: .fault
        }
    }
}

// MARK: - Phase vocabulary

extension MeetingLiveState.Phase {
    /// One word for the lit channel. A failure's sentence goes to the alert strip, not here: a
    /// channel that truncates a sentence about what went wrong is a second failure.
    var word: String {
        switch self {
        case .starting: "Starting"
        case .recording: "Recording"
        case .paused: "Paused"
        case .finishing: "Finishing"
        case .finished: "Saved"
        case .failed: "Failed"
        }
    }
}

extension MeetingSpeaker {
    /// What the header calls the track this speaker comes from.
    var trackName: String {
        switch self {
        case .me: "Your microphone"
        case .others: "Call audio"
        }
    }
}

// MARK: - Digest

/// The board's pure arithmetic: aggregation, first sentences, clocks. Static and free of views so
/// the tests can reach it.
enum MeetingDigest {

    /// The small line over the notes: how fresh they are while the meeting runs, and what they
    /// were written from once it is over.
    static func notesCaption(_ record: MeetingRecord, finished: Bool, now: Date) -> String? {
        guard finished else { return updatedAgo(record.notes?.updatedAt ?? record.summaryUpdatedAt, now: now) }
        switch record.notes?.stage {
        case .accurate: return "Final notes · from the after-call transcript"
        case .closed: return "Final notes"
        case .live: return "Notes as the meeting ended"
        // Recorded before notes were kept: all there is is the recap.
        case nil: return record.summaryUpdatedAt == nil ? nil : "Notes as recorded"
        }
    }

    /// The summary's first sentence, for a list row. Falls back to the whole (trimmed) text when
    /// there is no sentence boundary to find.
    static func firstSentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var first: String?
        trimmed.enumerateSubstrings(in: trimmed.startIndex..., options: .bySentences) { sub, _, _, stop in
            if let sub, !sub.trimmingCharacters(in: .whitespaces).isEmpty {
                first = sub.trimmingCharacters(in: .whitespacesAndNewlines)
                stop = true
            }
        }
        return first ?? trimmed
    }

    /// `mm:ss` from the meeting's start, minutes unbounded — the same five glyphs as a card's range,
    /// and the same form `SegmentCounter(.duration)` prints in the header, so every time on the board
    /// is in one unit. `String(format:)` for the reason `SegmentCounter` gives: this machine's locale
    /// is `en_ID`.
    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    /// "Updated 1:20 ago", or "Updated just now" inside the first ten seconds.
    static func updatedAgo(_ date: Date?, now: Date) -> String? {
        guard let date else { return nil }
        let seconds = Int(max(0, now.timeIntervalSince(date)))
        if seconds < 10 { return "Updated just now" }
        return String(format: "Updated %d:%02d ago", seconds / 60, seconds % 60)
    }

    /// "Started 14:05" — the wall-clock time, for the header.
    static func startLine(_ date: Date) -> String {
        "Started \(wallClock(date))"
    }

    /// `HH:mm`, 24-hour, on a POSIX Gregorian calendar — `TranscriptRow`'s rule, for its reason:
    /// fixed width, and no locale substituting its own digit shapes.
    static func wallClock(_ date: Date) -> String {
        let parts = posixCalendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    private static let posixCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()
}

// MARK: - Shared parts

/// A clock that ticks once a second in the app and holds still in the render harness.
///
/// Only the views that print a time sit inside one, so the whole board is not re-evaluated every
/// second just to move a counter.
struct MeetingTicking<Content: View>: View {
    let fixedNow: Date?
    let running: Bool
    @ViewBuilder let content: (Date) -> Content

    var body: some View {
        if let fixedNow {
            content(fixedNow)
        } else {
            TimelineView(.animation(minimumInterval: 1, paused: !running)) { context in
                content(context.date)
            }
        }
    }
}

/// A lit channel with a word in it — `StatusReadout`'s shape for a state `StatusReadout.Condition`
/// cannot name. Built from the same parts (a `.display` well, a 5pt tell-tale square, silkscreen in
/// display ink) so it reads as the same instrument.
struct MeetingLitChannel: View {

    enum Lamp: Hashable {
        /// Lit: the thing is happening.
        case lit
        /// At ghost: waiting, paused, preparing.
        case dim
        /// Outlined: off, or nothing to report.
        case hollow
        /// Outlined in alert ink.
        case fault
    }

    let text: String
    let lamp: Lamp
    var template: String?

    @Environment(\.edictIncreasedContrast) private var increasedContrast

    init(_ text: String, lamp: Lamp, template: String? = nil) {
        self.text = text
        self.lamp = lamp
        self.template = template
    }

    var body: some View {
        RecessedWell(fill: .display, radius: D.radius.tight, inset: D.space.xs) {
            HStack(spacing: D.space.xs) {
                tellTale
                ZStack(alignment: .leading) {
                    if let template {
                        styled(template).hidden().accessibilityHidden(true)
                    }
                    styled(text)
                        .id(text)
                        .transition(.opacity)
                }
                .animation(D.motion.readout, value: text)
            }
        }
        .frame(minHeight: MeetingBoardMetrics.channelHeight)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }

    private func styled(_ string: String) -> some View {
        Text(string)
            .typeStyle(D.type.silkscreen)
            .foregroundStyle(D.color.displayInk)
            .lineLimit(1)
            .dynamicTypeSize(.large)
    }

    @ViewBuilder
    private var tellTale: some View {
        let size = MeetingBoardMetrics.tellTale
        switch lamp {
        case .lit:
            Rectangle().fill(D.color.displayInk).frame(width: size, height: size)
        case .dim:
            Rectangle().fill(D.color.displayInk)
                .opacity(increasedContrast ? 1 : D.opacity.ghost)
                .frame(width: size, height: size)
        case .hollow:
            Rectangle().strokeBorder(D.color.displayInk, lineWidth: D.border.hairline)
                .frame(width: size, height: size)
        case .fault:
            Rectangle().strokeBorder(D.color.alert, lineWidth: D.border.thin)
                .frame(width: size, height: size)
        }
    }
}

/// One track's live/silent indicator: "YOU · LIVE".
private struct MeetingTrackChannel: View {
    let speaker: MeetingSpeaker
    let live: Bool
    let problem: Bool
    let recording: Bool

    var body: some View {
        MeetingLitChannel("\(speaker.label) · \(word)", lamp: lamp, template: "Them · Silent")
            .help(problem ? "\(speaker.trackName) has a problem; it is described under the header." : "")
            .accessibilityLabel("\(speaker.trackName): \(word)")
    }

    private var word: String {
        if problem { return "Fault" }
        if !recording { return "Off" }
        return live ? "Live" : "Silent"
    }

    private var lamp: MeetingLitChannel.Lamp {
        if problem { return .fault }
        if !recording { return .hollow }
        return live ? .lit : .hollow
    }
}

/// The line under the header for a fault. `AttentionBanner`'s vocabulary: a hollow alert square,
/// a headline in alert ink, the sentence in secondary ink.
private struct MeetingAlertStrip: View {

    struct Alert: Hashable {
        var headline: String
        var detail: String
    }

    let alerts: [Alert]

    var body: some View {
        VStack(alignment: .leading, spacing: D.space.xs) {
            ForEach(alerts, id: \.self) { alert in
                HStack(alignment: .firstTextBaseline, spacing: D.space.md) {
                    Rectangle()
                        .strokeBorder(D.color.alert, lineWidth: D.border.medium)
                        .frame(width: D.size.troughHeight * 2, height: D.size.troughHeight * 2)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                    Text(alert.headline)
                        .typeStyle(D.type.bodyEmphasis)
                        .foregroundStyle(D.color.alert)
                        .fixedSize()
                    Text(alert.detail)
                        .typeStyle(D.type.explain)
                        .foregroundStyle(D.color.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, D.space.md)
        .padding(.vertical, D.space.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A column's content, scrolled in the app and clipped to an edge in the render harness.
private struct MeetingColumnScroll<Content: View>: View {
    let unbounded: Bool
    /// Which end the harness keeps when the content overflows.
    var keep: Alignment = .top
    @ViewBuilder let content: Content

    var body: some View {
        if unbounded {
            content
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: keep)
                .clipped()
        } else {
            ScrollView { content }
                .scrollContentBackground(.hidden)
        }
    }
}

/// A centred sentence or two in an empty tray, the way the history pane's empty log reads.
private struct MeetingEmptyTray: View {
    let heading: String
    let lines: [String]

    var body: some View {
        VStack(spacing: D.space.sm) {
            SilkscreenLabel(heading, weight: .heading, alignment: .center)
            ForEach(lines, id: \.self) { line in
                Text(line)
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(D.space.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Column 1: transcript

private struct TranscriptColumn: View {

    let state: MeetingLiveState
    let actions: MeetingBoardActions
    let unbounded: Bool

    /// Whether the list of voices to name is open. Closed until asked for: it is nine rows on a
    /// nine-person call.
    @State private var namingVoices: Bool

    init(state: MeetingLiveState, actions: MeetingBoardActions, unbounded: Bool, namingVoices: Bool = false) {
        self.state = state
        self.actions = actions
        self.unbounded = unbounded
        self._namingVoices = State(initialValue: namingVoices)
        // A meeting being read back starts at its first line; one being recorded follows its last.
        let readingBack = !(state.phase.isLive || state.phase == .starting) && state.record.accurateLines != nil
        self._position = State(initialValue: ScrollPosition(edge: readingBack ? .top : .bottom))
        self._pinned = State(initialValue: !readingBack)
    }

    /// The after-call transcript once the meeting is over and that pass has finished; the live
    /// lines until then, and always while recording.
    private var shown: [MeetingLine] {
        state.phase.isLive || state.phase == .starting ? state.record.lines : state.record.bestLines
    }

    private var showsVoices: Bool {
        !(state.phase.isLive || state.phase == .starting) && state.record.accurateLines != nil
    }

    /// A line can be played once nothing is being recorded: the sound would otherwise go straight
    /// into the call's track.
    private var canPlay: Bool {
        switch state.phase {
        case .finished, .failed: !state.record.audioFiles.isEmpty
        default: false
        }
    }

    /// Starts at the bottom and stays there while the user has not scrolled away.
    @State private var position: ScrollPosition
    @State private var pinned: Bool

    var body: some View {
        PanelSurface("Transcript", inset: D.space.wellInset) {
            VStack(alignment: .leading, spacing: D.space.sm) {
                // Above the scrolling lines, not in them: the transcript opens at its last line,
                // and a key that names the speakers must not be an hour of scrolling away.
                if showsVoices {
                    voicesHeader
                    if namingVoices { voiceList }
                }
                RecessedWell(fill: .list, inset: 0) {
                    if shown.isEmpty && tails.isEmpty {
                        MeetingEmptyTray(heading: "Listening…", lines: [listeningLine])
                    } else if unbounded {
                        MeetingColumnScroll(unbounded: true, keep: showsVoices ? .top : .bottom) { lines }
                    } else {
                        scrolling
                    }
                }
            }
        }
        .frame(minWidth: MeetingBoardMetrics.columnMin, maxWidth: .infinity, maxHeight: .infinity)
    }

    private var scrolling: some View {
        ScrollView { lines }
            .scrollContentBackground(.hidden)
            .scrollPosition($position)
            .defaultScrollAnchor(showsVoices ? .top : .bottom)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.containerSize.height
                    >= geometry.contentSize.height - MeetingBoardMetrics.pinSlack
            } action: { _, atBottom in
                pinned = atBottom
            }
            .onChange(of: tailKey) { _, _ in
                guard pinned else { return }
                position.scrollTo(edge: .bottom)
            }
            .overlay(alignment: .bottomTrailing) {
                // Only while lines are still arriving: a finished transcript has no "latest".
                if !pinned, !showsVoices {
                    TapeButton("Latest") {
                        pinned = true
                        withAnimation(D.motion.panel) { position.scrollTo(edge: .bottom) }
                    }
                    .padding(D.space.sm)
                    .accessibilityLabel("Scroll to the latest line")
                    .transition(.opacity)
                }
            }
            .animation(D.motion.readout, value: pinned)
    }

    /// Lazy in the app, where an hour-long meeting is several hundred lines. Eager in the harness:
    /// measured, a `LazyVStack` asked for its ideal height under-reported it at 900pt and the clip
    /// cut the last tail off the bottom of the column.
    @ViewBuilder
    private var lines: some View {
        Group {
            if unbounded {
                VStack(alignment: .leading, spacing: D.space.xs) { rows }
            } else {
                LazyVStack(alignment: .leading, spacing: D.space.xs) { rows }
            }
        }
        .padding(.horizontal, D.space.rowInset)
        .padding(.vertical, D.space.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var rows: some View {
        ForEach(shown) { line in
            MeetingLineRow(
                time: MeetingDigest.clock(line.start),
                speaker: line.speaker,
                label: MeetingVoices.label(for: line, names: state.record.speakerNames),
                speakerWidth: speakerWidth,
                text: line.text,
                note: line.note,
                provisional: false,
                isPlaying: state.playingLineID == line.id,
                play: canPlay ? { actions.playLine(line) } : nil
            )
        }
        ForEach(tails, id: \.speaker) { tail in
            MeetingLineRow(
                time: nil, speaker: tail.speaker, label: tail.speaker.label,
                speakerWidth: MeetingBoardMetrics.speakerColumn,
                text: tail.text, note: nil, provisional: true, isPlaying: false, play: nil
            )
        }
    }

    /// Wide enough for the longest name in use, within limits: one long name must not take the
    /// text column from every line.
    private var speakerWidth: CGFloat {
        guard showsVoices else { return MeetingBoardMetrics.speakerColumn }
        let longest = shown.map { MeetingVoices.label(for: $0, names: state.record.speakerNames).count }.max() ?? 0
        return MeetingBoardMetrics.speakerWidth(forCharacters: longest)
    }

    /// One row per voice. Scrolls on its own past six, so a large call cannot push the transcript
    /// off the column.
    @ViewBuilder private var voiceList: some View {
        let voices = MeetingVoices.voices(in: shown)
        let rows = VStack(alignment: .leading, spacing: D.space.xs) {
            ForEach(voices) { voice in
                MeetingVoiceRow(
                    voice: voice,
                    name: state.record.speakerNames?[voice.letter] ?? "",
                    isPlaying: state.playingLineID == voice.firstLine.id,
                    canPlay: canPlay,
                    unbounded: unbounded,
                    actions: actions
                )
            }
        }
        if voices.count > MeetingBoardMetrics.voiceRowsShown, !unbounded {
            ScrollView { rows }
                .frame(height: CGFloat(MeetingBoardMetrics.voiceRowsShown) * (D.size.buttonHeight + D.space.xs))
        } else {
            rows
        }
    }

    /// Says which transcript this is, and opens the list of voices.
    private var voicesHeader: some View {
        let voices = MeetingVoices.voices(in: shown)
        let toCheck = shown.filter { $0.note != nil }.count
        return HStack(spacing: D.space.sm) {
            Text(Self.voicesSentence(voices: voices.count, toCheck: toCheck))
                .typeStyle(D.type.explain)
                .foregroundStyle(D.color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !voices.isEmpty {
                TapeButton(namingVoices ? "Done" : "Name speakers", isLatched: namingVoices) {
                    namingVoices.toggle()
                }
                .help("Give each voice a name. Play a voice's first line to hear whose it is.")
            }
        }
    }

    static func voicesSentence(voices: Int, toCheck: Int) -> String {
        var sentence = "After-call transcript"
        if voices > 0 { sentence += " · \(voices) \(voices == 1 ? "voice" : "voices")" }
        if toCheck > 0 { sentence += " · \(toCheck) to check" }
        return sentence
    }

    /// The words still being heard, per track, in a fixed order so the two tails never swap places.
    private var tails: [(speaker: MeetingSpeaker, text: String)] {
        MeetingSpeaker.allCases.compactMap { speaker in
            guard let text = state.volatile[speaker]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return nil }
            return (speaker, text)
        }
    }

    /// Changes whenever something is appended at the bottom.
    private var tailKey: Int {
        var hasher = Hasher()
        hasher.combine(shown.count)
        for tail in tails { hasher.combine(tail.text) }
        return hasher.finalize()
    }

    private var listeningLine: String {
        let parts = MeetingSpeaker.allCases.map { speaker in
            "\(speaker.label): \((state.trackLive[speaker] ?? false) ? "live" : "silent")"
        }
        return parts.joined(separator: " · ")
    }
}

/// `04:12  You   …`. A fixed-pitch time column and a fixed speaker column, so the text column has
/// one left edge to read down.
///
/// On a finished meeting the time is a key: pressing it plays the line from the recording, which is
/// the only way to settle a line the two readers disagreed on.
private struct MeetingLineRow: View {
    let time: String?
    let speaker: MeetingSpeaker
    let label: String
    let speakerWidth: CGFloat
    let text: String
    /// Why this line should be checked by ear, or nil.
    let note: String?
    let provisional: Bool
    let isPlaying: Bool
    let play: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: D.space.sm) {
            timeCell
                .frame(width: MeetingBoardMetrics.timeColumn, alignment: .leading)
            Text("\(label):")
                .typeStyle(D.type.bodyEmphasis)
                .foregroundStyle(speaker == .me ? D.color.textPrimary : D.color.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: speakerWidth, alignment: .leading)
                .help(label)
            VStack(alignment: .leading, spacing: D.space.xxs) {
                Text(text)
                    .typeStyle(D.type.body)
                    .italic(provisional)
                    .foregroundStyle(provisional ? D.color.textSecondary : D.color.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                if let note {
                    HStack(alignment: .firstTextBaseline, spacing: D.space.xs) {
                        Rectangle()
                            .strokeBorder(D.color.alert, lineWidth: D.border.thin)
                            .frame(width: MeetingBoardMetrics.tellTale, height: MeetingBoardMetrics.tellTale)
                            .accessibilityHidden(true)
                        Text("Check by ear: \(note)")
                            .typeStyle(D.type.caption)
                            .foregroundStyle(D.color.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(provisional ? "\(label), still speaking: \(text)" : "\(label): \(text)")
        .accessibilityAddTraits(play == nil ? [] : .isButton)
        .accessibilityAction(named: isPlaying ? "Stop" : "Play this line") { play?() }
    }

    @ViewBuilder private var timeCell: some View {
        let stamp = Text(isPlaying ? "■ stop" : (time ?? "··:··"))
            .typeStyle(D.type.counterSmall)
            .foregroundStyle(isPlaying ? D.color.textPrimary : D.color.textSecondary)
        if let play {
            Button(action: play) { stamp }
                .buttonStyle(.plain)
                .help(isPlaying ? "Stop playing" : "Play this line from the recording")
        } else {
            stamp
        }
    }
}

/// One voice in the "Name speakers" list: play its first line, type its name, or say it is yours.
private struct MeetingVoiceRow: View {
    let voice: MeetingVoices.Voice
    let name: String
    let isPlaying: Bool
    let canPlay: Bool
    /// The render harness draws a `TextField` as a "prohibited" placeholder, so it prints text.
    let unbounded: Bool
    let actions: MeetingBoardActions

    @State private var draft: String
    @FocusState private var focused: Bool

    init(voice: MeetingVoices.Voice, name: String, isPlaying: Bool, canPlay: Bool, unbounded: Bool, actions: MeetingBoardActions) {
        self.unbounded = unbounded
        self.voice = voice
        self.name = name
        self.isPlaying = isPlaying
        self.canPlay = canPlay
        self.actions = actions
        self._draft = State(initialValue: name)
    }

    var body: some View {
        HStack(spacing: D.space.sm) {
            TapeButton(isPlaying ? "Stop" : "Play") { actions.playLine(voice.firstLine) }
                .disabled(!canPlay)
                .accessibilityLabel(isPlaying ? "Stop playing" : "Play the first line of speaker \(voice.letter)")
            Text(voice.letter)
                .typeStyle(D.type.bodyEmphasis)
                .foregroundStyle(D.color.textSecondary)
                .frame(width: MeetingBoardMetrics.timeColumn / 2, alignment: .center)
                .help("Speaker \(voice.letter): \(voice.lineCount) \(voice.lineCount == 1 ? "line" : "lines")")
            RecessedWell(fill: .list, inset: D.space.xs) {
                if unbounded {
                    Text(draft.isEmpty ? (voice.isMine ? "You" : "Name") : draft)
                        .typeStyle(D.type.body)
                        .foregroundStyle(draft.isEmpty ? D.color.textSecondary : D.color.textPrimary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    TextField(voice.isMine ? "You" : "Name", text: $draft)
                        .textFieldStyle(.plain)
                        .typeStyle(D.type.body)
                        .foregroundStyle(D.color.textPrimary)
                        .focused($focused)
                        .onSubmit(commit)
                        .onChange(of: focused) { _, isFocused in
                            if !isFocused { commit() }
                        }
                        .accessibilityLabel("Name for speaker \(voice.letter)")
                }
            }
            .frame(maxWidth: .infinity)
            TapeButton("Me", isLatched: voice.isMine) { actions.setVoiceMine(voice.letter, !voice.isMine) }
                .accessibilityLabel(voice.isMine ? "Speaker \(voice.letter) is me" : "Mark speaker \(voice.letter) as me")
                .help("Marks this voice as yours. Edict guesses it from your microphone track.")
        }
    }

    private func commit() {
        guard draft.trimmingCharacters(in: .whitespacesAndNewlines) != name else { return }
        actions.renameVoice(voice.letter, draft)
    }
}

// MARK: - Column 2: pointers

private struct PointersColumn: View {

    let state: MeetingLiveState
    let unbounded: Bool

    var body: some View {
        PanelSurface("Pointers", inset: D.space.wellInset) {
            VStack(alignment: .leading, spacing: D.space.sm) {
                status
                RecessedWell(fill: .list, inset: 0) {
                    if cards.isEmpty {
                        MeetingEmptyTray(heading: notesUnavailable ? "No pointers" : "No pointers yet",
                                         lines: [emptyLine])
                    } else {
                        MeetingColumnScroll(unbounded: unbounded) {
                            VStack(alignment: .leading, spacing: 0) {
                                // Newest first, directly under the notes readout: the eye is already
                                // on the line that says the next card is coming, and that is where
                                // it lands. The transcript is the log that grows downwards; this is
                                // a stack of notes with the latest on top.
                                ForEach(Array(cards.enumerated()), id: \.element.id) { offset, card in
                                    if offset > 0 { SeamDivider(.horizontal) }
                                    MeetingCardView(card: card, number: cards.count - offset, record: state.record)
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(minWidth: MeetingBoardMetrics.columnMin, maxWidth: .infinity, maxHeight: .infinity)
    }

    private var cards: [MeetingCard] {
        state.record.cards.filter { !$0.isEmpty }.sorted { $0.from > $1.from }
    }

    /// The status line above already says why; the tray says only what still works.
    private var emptyLine: String {
        notesUnavailable
            ? "The transcript is still being kept, and is saved with the meeting."
            : "First pointers after about 2 minutes of talk."
    }

    private var notesUnavailable: Bool {
        if case .unavailable = state.notesStatus { return true }
        return false
    }

    @ViewBuilder
    private var status: some View {
        let (word, lamp, sentence, isFault) = statusParts
        VStack(alignment: .leading, spacing: D.space.xs) {
            MeetingLitChannel(word, lamp: lamp, template: "Next notes at 000:00")
            if let sentence {
                Text(sentence)
                    .typeStyle(D.type.explain)
                    .foregroundStyle(isFault ? D.color.alert : D.color.textSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var statusParts: (String, MeetingLitChannel.Lamp, String?, Bool) {
        switch state.notesStatus {
        case .idle:
            return state.phase == .finished
                ? ("Notes done", .hollow, nil, false)
                : ("Waiting for talk", .dim, nil, false)
        case .waiting(let nextAt):
            guard let nextAt else { return ("Waiting for talk", .dim, nil, false) }
            let at = nextAt.timeIntervalSince(state.record.startedAt)
            return ("Next notes at \(MeetingDigest.clock(at))", .dim, nil, false)
        case .writing:
            return ("Writing pointers…", .lit, nil, false)
        case .finalising(let done, let of):
            return (of > 0 ? "Writing notes \(min(done + 1, of))/\(of)" : "Writing notes…", .lit, nil, false)
        case .failed(let sentence):
            // A finished meeting is not tried again by itself; REWRITE NOTES is the next try.
            return ("Notes failed", .fault, state.phase == .finished ? sentence : sentence + " The next try is automatic.", true)
        case .unavailable(let sentence):
            return ("Notes unavailable", .hollow, sentence, false)
        }
    }
}

/// One card: its stretch, its points, what was decided and what someone will do.
private struct MeetingCardView: View {
    let card: MeetingCard
    let number: Int
    let record: MeetingRecord

    var body: some View {
        VStack(alignment: .leading, spacing: D.space.sm) {
            HStack(alignment: .firstTextBaseline, spacing: D.space.sm) {
                Text("\(MeetingDigest.clock(card.from))–\(MeetingDigest.clock(card.to))")
                    .typeStyle(D.type.counterSmall)
                    .foregroundStyle(D.color.textPrimary)
                Spacer(minLength: D.space.xs)
                SilkscreenLabel("No. \(number)", weight: .tiny)
            }
            if !card.points.isEmpty {
                MeetingBullets(items: card.points)
            }
            if !card.decisions.isEmpty {
                MeetingListSection(heading: MeetingMinutes.decisions, items: card.decisions)
            }
            if !card.actions.isEmpty {
                MeetingActionSection(items: card.actions, record: record)
            }
            if let questions = card.questions, !questions.isEmpty {
                MeetingListSection(heading: MeetingMinutes.openQuestions, items: questions)
            }
        }
        .padding(.horizontal, D.space.rowInset)
        .padding(.vertical, D.space.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A silkscreened heading over a bullet list. With `whenEmpty`, a section that holds nothing says
/// so in that sentence instead of disappearing: minutes that list no decisions are read as "none
/// were made", and a missing heading as "the notes forgot".
private struct MeetingListSection: View {
    let heading: String
    let items: [String]
    var whenEmpty: String?

    var body: some View {
        VStack(alignment: .leading, spacing: D.space.xxs) {
            SilkscreenLabel(heading, weight: .tiny)
            if items.isEmpty, let whenEmpty {
                MeetingNoneLine(text: whenEmpty)
            } else {
                MeetingBullets(items: items)
            }
        }
    }
}

/// The action items: each task, and under it who it belongs to and when it is due.
private struct MeetingActionSection: View {
    let items: [MeetingAction]
    let record: MeetingRecord
    var whenEmpty: String?

    var body: some View {
        VStack(alignment: .leading, spacing: D.space.xxs) {
            SilkscreenLabel(MeetingMinutes.actionItems, weight: .tiny)
            if items.isEmpty, let whenEmpty {
                MeetingNoneLine(text: whenEmpty)
            } else {
                MeetingBullets(
                    items: items.map(\.text),
                    details: items.map { $0.detail(names: record.speakerNames, meetingDate: record.startedAt) }
                )
            }
        }
    }
}

/// "None recorded.", in the ink of a caption.
private struct MeetingNoneLine: View {
    let text: String

    var body: some View {
        Text(text)
            .typeStyle(D.type.body)
            .foregroundStyle(D.color.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Bullets with a hanging indent. With `details`, each has a second line in secondary ink — an
/// action item's owner and date.
private struct MeetingBullets: View {
    let items: [String]
    var details: [String]?
    var style: D.TypeStyle = D.type.body
    var spacing: CGFloat = D.space.xxs

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: D.space.xs) {
                    Text("•")
                        .typeStyle(style)
                        .foregroundStyle(D.color.textSecondary)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(item)
                            .typeStyle(style)
                            .foregroundStyle(D.color.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                        if let details, index < details.count {
                            Text(details[index])
                                .typeStyle(D.type.caption)
                                .foregroundStyle(D.color.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Column 3: so far

/// The notes as they stand: the overview, the topics with their points, what was decided and what
/// is to do after the meeting. Built up while the meeting runs and rewritten once at its end.
private struct SoFarColumn: View {

    let state: MeetingLiveState
    let unbounded: Bool
    let fixedNow: Date?

    var body: some View {
        PanelSurface(state.phase == .finished ? "Notes" : "So far", inset: D.space.wellInset) {
            RecessedWell(fill: .list, inset: 0) {
                if notes.isEmpty {
                    if case .unavailable = state.notesStatus {
                        MeetingEmptyTray(
                            heading: "No notes",
                            lines: ["The notes need the same on-device model as the pointers."]
                        )
                    } else {
                        MeetingEmptyTray(
                            heading: "No notes yet",
                            lines: ["They start with the first pointers and grow topic by topic."]
                        )
                    }
                } else {
                    MeetingColumnScroll(unbounded: unbounded) { content }
                }
            }
        }
        .frame(minWidth: MeetingBoardMetrics.columnMin, maxWidth: .infinity, maxHeight: .infinity)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: D.space.md) {
            MeetingTicking(fixedNow: fixedNow, running: state.phase.isLive) { now in
                if let line = MeetingDigest.notesCaption(state.record, finished: state.phase == .finished, now: now) {
                    SilkscreenLabel(line, weight: .tiny)
                }
            }
            // The order of minutes (`skills/meeting-minutes`): what came of the meeting first —
            // summary, decisions, action items — and the discussion they came out of after.
            if !notes.highlights.isEmpty {
                VStack(alignment: .leading, spacing: D.space.xs) {
                    SilkscreenLabel(MeetingMinutes.summary, weight: .tiny)
                    // The same bullets as everywhere on the board, a size up.
                    MeetingBullets(items: notes.highlights, style: MeetingBoardMetrics.summaryType, spacing: D.space.xs)
                }
            }
            SeamDivider(.horizontal)
            MeetingListSection(heading: MeetingMinutes.decisions, items: notes.decisions, whenEmpty: none)
            SeamDivider(.horizontal)
            MeetingActionSection(items: notes.followUps, record: state.record, whenEmpty: none)
            // Absent, not empty, on notes written before open questions were looked for: "None
            // recorded" would claim a look that never happened.
            if let questions = notes.openQuestions {
                SeamDivider(.horizontal)
                MeetingListSection(heading: MeetingMinutes.openQuestions, items: questions, whenEmpty: none)
            }
            if !notes.topics.isEmpty {
                SeamDivider(.horizontal)
                SilkscreenLabel(MeetingMinutes.discussed, weight: .tiny)
            }
            ForEach(Array(notes.topics.enumerated()), id: \.element.id) { offset, topic in
                if offset > 0 { SeamDivider(.horizontal) }
                MeetingTopicView(topic: topic, isOpen: notes.stage == .live && state.phase.isLive && offset == notes.topics.count - 1)
            }
        }
        .padding(.horizontal, D.space.rowInset)
        .padding(.vertical, D.space.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var notes: MeetingNotes { state.record.shownNotes }

    private var none: String { MeetingMinutes.none(finished: state.phase == .finished) }
}

/// One topic: its title, when it was discussed, and what mattered in it. A topic the model gave no
/// usable title is headed by its times alone.
private struct MeetingTopicView: View {
    let topic: MeetingTopic
    /// The topic the meeting is on right now.
    let isOpen: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: D.space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: D.space.sm) {
                if topic.title.isEmpty {
                    times.foregroundStyle(D.color.textPrimary)
                } else {
                    Text(topic.title)
                        .typeStyle(D.type.bodyEmphasis)
                        .foregroundStyle(D.color.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                Spacer(minLength: D.space.xs)
                if isOpen { SilkscreenLabel("Now", weight: .tiny) }
                if !topic.title.isEmpty { times.foregroundStyle(D.color.textSecondary) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            MeetingBullets(items: topic.points)
        }
    }

    private var times: Text {
        Text("\(MeetingDigest.clock(topic.from))–\(MeetingDigest.clock(topic.to))")
            .font(D.type.counterSmall.font)
    }
}

// MARK: - Read-out mode

/// The teleprompter. The whole window is one lit display: the overview at 30pt on a ~60-character
/// measure, then each topic with its points, what was decided and what is to be done, with one
/// small line at the top saying the meeting is still recording and for how long.
///
/// A `.display` well rather than a `.list` one, deliberately: this is the one place on the board the
/// text is read *from a distance and aloud*, and display ink on the display fill is the highest
/// contrast pair the palette has, in both appearances.
private struct MeetingReadOut: View {

    let state: MeetingLiveState
    let unbounded: Bool
    let fixedNow: Date?
    let leave: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            statusLine
            SeamDivider(.horizontal, depth: .channel, inset: D.radius.chassis)
            RecessedWell(fill: .display, radius: D.radius.square, inset: 0) {
                MeetingColumnScroll(unbounded: unbounded) {
                    prompter
                        .frame(maxWidth: MeetingBoardMetrics.readOutMeasure, alignment: .leading)
                        .padding(.horizontal, D.space.xxxl)
                        .padding(.vertical, D.space.xxl)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private var statusLine: some View {
        PanelSurface(material: .brushed, radius: D.radius.square, inset: D.space.md) {
            HStack(spacing: D.space.md) {
                HStack(spacing: D.space.xs) {
                    RecordLamp(lampMode, fitting: .compact)
                    SilkscreenLabel(state.phase.word)
                }
                MeetingTicking(fixedNow: fixedNow, running: state.phase != .finished) { now in
                    HStack(spacing: D.space.md) {
                        SegmentCounter(.duration(state.elapsed(at: now)), scale: .small)
                        if let line = MeetingDigest.notesCaption(state.record, finished: state.phase == .finished, now: now) {
                            SilkscreenLabel(state.phase == .finished ? line : "Notes \(line.lowercasedFirst)", weight: .tiny)
                        }
                    }
                }
                Spacer(minLength: D.space.sm)
                SilkscreenLabel("Esc leaves", weight: .tiny)
                TapeButton("Leave read-out", isLatched: false, action: leave)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Leave read-out mode")
            }
        }
    }

    @ViewBuilder
    private var prompter: some View {
        let notes = state.record.shownNotes

        VStack(alignment: .leading, spacing: D.space.xxl) {
            if notes.isEmpty {
                Text("Nothing to read yet. The notes start with the first pointers, after about two minutes of talk.")
                    .typeStyle(MeetingBoardMetrics.readOutListType)
                    .foregroundStyle(D.color.displayInk)
                    .opacity(D.opacity.ghost)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !notes.highlights.isEmpty {
                VStack(alignment: .leading, spacing: D.space.md) {
                    ForEach(Array(notes.highlights.enumerated()), id: \.offset) { _, point in
                        HStack(alignment: .firstTextBaseline, spacing: D.space.md) {
                            Text("•")
                            Text(point)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .typeStyle(MeetingBoardMetrics.readOutType)
                        .foregroundStyle(D.color.displayInk)
                    }
                }
            }
            // The same order as the notes column. Read aloud, an action item is its task and
            // then whose it is: "Send the revised quote — You, due Thu 4 Dec".
            if !notes.decisions.isEmpty {
                section(MeetingMinutes.decisions, items: notes.decisions)
            }
            if !notes.followUps.isEmpty {
                section(MeetingMinutes.actionItems, items: notes.followUps.map { action in
                    "\(action.text) — " + action.detail(names: state.record.speakerNames, meetingDate: state.record.startedAt)
                        .replacingOccurrences(of: " · ", with: ", ")
                })
            }
            if let questions = notes.openQuestions, !questions.isEmpty {
                section(MeetingMinutes.openQuestions, items: questions)
            }
            ForEach(notes.topics) { topic in
                section(
                    topic.title.isEmpty ? "\(MeetingDigest.clock(topic.from))–\(MeetingDigest.clock(topic.to))" : topic.title,
                    items: topic.points
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func section(_ heading: String, items: [String]) -> some View {
        VStack(alignment: .leading, spacing: D.space.sm) {
            Text(heading)
                .typeStyle(MeetingBoardMetrics.readOutHeading)
                .foregroundStyle(D.color.displayInk)
                .opacity(D.opacity.ghost)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: D.space.sm) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: D.space.md) {
                        Text("•")
                        Text(item)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .typeStyle(MeetingBoardMetrics.readOutListType)
                    .foregroundStyle(D.color.displayInk)
                }
            }
        }
    }

    private var lampMode: RecordLamp.Mode {
        switch state.phase {
        case .starting: .armed
        case .recording: .recording
        case .paused, .finishing, .finished: .off
        case .failed: .fault
        }
    }
}

private extension String {
    /// "Updated 1:20 ago" → "updated 1:20 ago", for the middle of a phrase.
    var lowercasedFirst: String {
        guard let first else { return self }
        return first.lowercased() + dropFirst()
    }
}
