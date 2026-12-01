import SwiftUI

// MARK: - Metrics

enum MeetingsPaneMetrics {
    /// How long a row's DELETE key stays armed. The history pane's CLEAR LOG window: long enough to
    /// be a deliberate second press, short enough that a forgotten armed key disarms itself.
    static let deleteArmWindow: Duration = .seconds(4)
    /// The counters column on a row: duration, words, pointers, each a counter and a tiny label.
    static let countersWidth: CGFloat = 92
    /// An empty tray is capped, the way the history pane caps its own, so one sentence does not sit
    /// in 500 points of void.
    static let emptyTrayHeight: CGFloat = D.size.rowHeight * 7
}

// MARK: - Pane

/// The saved meetings, newest first, under one big RECORD MEETING key.
///
/// Pure: it takes the records and closures, never a store, exactly as `ImportPane` does, so the app
/// layer decides where meetings live and what opening one means.
struct MeetingsPane: View {

    private let meetings: [MeetingRecord]
    private let isRecording: Bool
    private let onRecord: () -> Void
    private let onOpenBoard: () -> Void
    private let onOpen: (MeetingRecord) -> Void
    private let onDelete: (MeetingRecord) -> Void
    /// Render-harness escape hatch: `ImageRenderer` does not rasterise a `ScrollView`'s contents.
    private let unbounded: Bool

    /// Which row's DELETE key is waiting for its second press. One at a time: arming a second row
    /// disarms the first, so two armed keys can never be confused.
    @State private var armed: UUID?

    /// - Parameter onOpenBoard: what OPEN BOARD does while a meeting is recording. Defaults to
    ///   `onRecord`, for a controller whose record action brings the running board forward.
    init(
        meetings: [MeetingRecord],
        isRecording: Bool,
        onRecord: @escaping () -> Void,
        onOpen: @escaping (MeetingRecord) -> Void,
        onDelete: @escaping (MeetingRecord) -> Void,
        onOpenBoard: (() -> Void)? = nil,
        unbounded: Bool = false
    ) {
        self.meetings = meetings
        self.isRecording = isRecording
        self.onRecord = onRecord
        self.onOpenBoard = onOpenBoard ?? onRecord
        self.onOpen = onOpen
        self.onDelete = onDelete
        self.unbounded = unbounded
    }

    var body: some View {
        VStack(alignment: .leading, spacing: D.space.md) {
            recordPanel
            list
        }
        .padding(D.space.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: armed) {
            guard armed != nil else { return }
            try? await Task.sleep(for: MeetingsPaneMetrics.deleteArmWindow)
            if !Task.isCancelled { armed = nil }
        }
    }

    // MARK: Record

    private var recordPanel: some View {
        PanelSurface("Record a meeting") {
            HStack(alignment: .center, spacing: D.space.lg) {
                TapeButton(
                    "Record meeting",
                    role: .record,
                    isLatched: isRecording,
                    minWidth: D.size.buttonHeight * 5,
                    action: onRecord
                )
                .disabled(isRecording)
                .accessibilityLabel(isRecording ? "A meeting is recording" : "Record a meeting")

                if isRecording {
                    TapeButton("Open board", action: onOpenBoard)
                        .accessibilityLabel("Open the meeting board")
                }

                Text(isRecording
                     ? "A meeting is recording. Its board shows the transcript, the pointers and the summary so far."
                     : "Records your microphone and the call's sound as two tracks, jots down pointers every couple of minutes, and keeps a summary you can read out. Nothing leaves this Mac.")
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: List

    private var list: some View {
        PanelSurface("Saved meetings", inset: D.space.wellInset) {
            RecessedWell(fill: .list, inset: 0) {
                if meetings.isEmpty {
                    empty
                } else {
                    scroll {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(sorted.enumerated()), id: \.element.id) { offset, meeting in
                                if offset > 0 { SeamDivider(.horizontal) }
                                MeetingRow(
                                    meeting: meeting,
                                    isArmed: armed == meeting.id,
                                    onOpen: { onOpen(meeting) },
                                    onDelete: { press(delete: meeting) }
                                )
                            }
                        }
                    }
                }
            }
        }
        .frame(
            minHeight: D.size.rowHeight * 4,
            maxHeight: meetings.isEmpty ? MeetingsPaneMetrics.emptyTrayHeight : .infinity
        )
    }

    @ViewBuilder
    private func scroll(@ViewBuilder _ content: () -> some View) -> some View {
        if unbounded {
            content()
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
                .clipped()
        } else {
            ScrollView { content() }
                .scrollContentBackground(.hidden)
        }
    }

    private var sorted: [MeetingRecord] {
        meetings.sorted { $0.startedAt > $1.startedAt }
    }

    private var empty: some View {
        VStack(spacing: D.space.sm) {
            SilkscreenLabel("No meetings yet", weight: .heading, alignment: .center)
            Text("Press Record meeting when a call starts. Edict also offers to record when Zoom, Teams, Webex, WhatsApp or a meeting in the browser starts a call.")
                .typeStyle(D.type.explain)
                .foregroundStyle(D.color.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)
        }
        .padding(D.space.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    /// Two-stage, as the history pane's CLEAR LOG is: the first press latches the key and changes its
    /// legend to CONFIRM, the second deletes. A meeting is the user's — and other people's — speech,
    /// and there is no undo.
    private func press(delete meeting: MeetingRecord) {
        guard armed == meeting.id else {
            armed = meeting.id
            return
        }
        armed = nil
        onDelete(meeting)
    }
}

// MARK: - Row

private struct MeetingRow: View {

    let meeting: MeetingRecord
    let isArmed: Bool
    let onOpen: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: D.space.md) {
            VStack(alignment: .leading, spacing: D.space.xxs) {
                HStack(alignment: .firstTextBaseline, spacing: D.space.sm) {
                    Text(meeting.title.isEmpty ? "Untitled meeting" : meeting.title)
                        .typeStyle(D.type.bodyEmphasis)
                        .foregroundStyle(D.color.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    SilkscreenLabel(meeting.app.displayName, weight: .tiny)
                }
                Text(dateLine)
                    .typeStyle(D.type.caption)
                    .foregroundStyle(D.color.textSecondary)
                if firstSentence.isEmpty {
                    Text("No summary was written for this meeting.")
                        .typeStyle(D.type.explain)
                        .foregroundStyle(D.color.textSecondary)
                        .padding(.top, D.space.xxs)
                } else {
                    Text(firstSentence)
                        .typeStyle(D.type.explain)
                        .foregroundStyle(D.color.textPrimary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, D.space.xxs)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: D.space.xxs) {
                counter(MeetingDigest.clock(meeting.duration ?? 0), "Length")
                counter("\(meeting.wordCount)", "Words")
                counter("\(meeting.cards.filter { !$0.isEmpty }.count)", "Cards")
            }
            .frame(width: MeetingsPaneMetrics.countersWidth, alignment: .leading)

            VStack(alignment: .trailing, spacing: D.space.xs) {
                TapeButton("Open", action: onOpen)
                    .accessibilityLabel("Open \(meeting.title)")
                TapeButton(isArmed ? "Confirm" : "Delete", isLatched: isArmed, action: onDelete)
                    .accessibilityLabel(isArmed ? "Confirm deleting \(meeting.title)" : "Delete \(meeting.title)")
                    .help(isArmed
                          ? "Press again to delete this meeting's audio, transcript and notes."
                          : "Deletes the meeting's audio, transcript and notes. Press twice.")
            }
        }
        .padding(.horizontal, D.space.rowInset)
        .padding(.vertical, D.space.sm)
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onOpen)
        .accessibilityElement(children: .contain)
    }

    /// The rail's totals layout — label left, figure right on one edge — rather than three
    /// `SegmentCounter`s: their formats reserve different widths (a duration is fixed, a count is
    /// right-aligned in a four-digit field), and side by side the column read as ragged.
    private func counter(_ value: String, _ label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: D.space.xs) {
            SilkscreenLabel(label, weight: .tiny)
                .silkscreenDecorative()
            Spacer(minLength: D.space.xxs)
            Text(value)
                .typeStyle(D.type.counterSmall)
                .foregroundStyle(D.color.textPrimary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }

    private var dateLine: String {
        let day = meeting.startedAt.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year())
        return "\(day), \(MeetingDigest.wallClock(meeting.startedAt))"
    }

    private var firstSentence: String { MeetingDigest.firstSentence(meeting.summary) }
}
