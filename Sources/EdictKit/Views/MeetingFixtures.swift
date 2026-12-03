import SwiftUI

// Preview and render-harness scaffolding only, behind `#if DEBUG` for the reason `MainWindow.swift`
// gives: the fixture enum is `public` so an out-of-tree harness can link it, which also means it
// cannot be dead-stripped from a release build. Placeholder names only — the repository is public.
#if DEBUG

/// Meetings for `#Preview` blocks and the offscreen `ImageRenderer` proof sheets.
///
/// Every fixture is built at one fixed `now`, and the board is handed the same `now`, so a sheet's
/// clock, its "updated … ago" and its "next notes at" agree with each other and with the cards.
@MainActor
public enum MeetingFixtures {

    // MARK: Live, English

    /// About fourteen minutes into a rollout check-in between Contoso (the user) and Northwind:
    /// 31 lines, five cards, a five-sentence summary, a tail still being heard on each track.
    public static func liveEnglish(now: Date = Date()) -> MeetingLiveState {
        let start = now.addingTimeInterval(-842)
        let record = MeetingRecord(
            title: "Northwind rollout check-in",
            app: .zoom,
            startedAt: start,
            localeIdentifier: "en-US",
            lines: englishLines,
            cards: englishCards(start: start),
            summary: MeetingNotes(overview: englishOverview).overviewLine,
            summaryUpdatedAt: start.addingTimeInterval(760)
        )
        let state = MeetingLiveState(record: record, phase: .recording)
        state.record.notes = englishNotes(stage: .live, updatedAt: start.addingTimeInterval(760))
        state.volatile = [
            .me: "I'll put it in the",
            .others: "Same time works, and could you also bring the",
        ]
        state.trackLive = [.me: true, .others: true]
        state.notesStatus = .waiting(nextAt: start.addingTimeInterval(880))
        return state
    }

    /// The same meeting with the microphone track gone quiet and a sentence saying why.
    public static func microphoneProblem(now: Date = Date()) -> MeetingLiveState {
        let state = liveEnglish(now: now)
        state.trackLive = [.me: false, .others: true]
        state.trackProblem = [
            .me: "Your microphone stopped delivering sound 40 seconds ago. Check that it is still connected, "
                + "or choose another in Settings › Microphone.",
        ]
        state.volatile = [.others: "Same time works, and could you also bring the"]
        return state
    }

    /// The notes writer's last attempt failed.
    public static func notesFailed(now: Date = Date()) -> MeetingLiveState {
        let state = liveEnglish(now: now)
        state.notesStatus = .failed("The on-device model gave back nothing usable for 12:30–14:00.")
        return state
    }

    /// No on-device model: the transcript runs, nothing else can.
    public static func notesUnavailable(now: Date = Date()) -> MeetingLiveState {
        let state = liveEnglish(now: now)
        state.record.cards = []
        state.record.summary = ""
        state.record.summaryUpdatedAt = nil
        state.record.notes = nil
        state.notesStatus = .unavailable("Apple Intelligence is turned off in System Settings, so pointers and the summary cannot be written.")
        return state
    }

    /// Twenty-five seconds in: nobody has said anything yet, and the call audio is not live.
    public static func justStarted(now: Date = Date()) -> MeetingLiveState {
        let start = now.addingTimeInterval(-25)
        let record = MeetingRecord(
            title: "Microsoft Teams meeting",
            app: .teams,
            startedAt: start,
            localeIdentifier: "en-US"
        )
        let state = MeetingLiveState(record: record, phase: .recording)
        state.trackLive = [.me: true, .others: false]
        state.notesStatus = .waiting(nextAt: start.addingTimeInterval(120))
        return state
    }

    /// Stopped and saved; the board stays open on it.
    public static func finished(now: Date = Date()) -> MeetingLiveState {
        let state = liveEnglish(now: now)
        state.record.endedAt = now.addingTimeInterval(-20)
        state.record.summaryUpdatedAt = now.addingTimeInterval(-15)
        state.record.notes = englishNotes(stage: .closed, updatedAt: now.addingTimeInterval(-15))
        state.phase = .finished
        state.volatile = [:]
        state.trackLive = [:]
        state.notesStatus = .idle
        state.otherLanguageIdentifier = "id-ID"
        return state
    }

    /// Finished, with nothing of the user's in it and an after-call pass that did not finish: a
    /// call whose microphone gave silence. Recorded before notes were kept, so the recap is all
    /// there is, shown as its sentences.
    public static func finishedOneSided(now: Date = Date()) -> MeetingLiveState {
        let state = finished(now: now)
        state.record.lines = state.record.lines.map { line in
            var copy = line
            copy.speaker = .others
            return copy
        }
        state.record.notes = nil
        state.record.audioFiles = [.me: "me.m4a", .others: "others.m4a"]
        state.record.accuratePass = .failed(reason: "Stopped before it finished.")
        return state
    }

    /// Finished, with the after-call transcript in: three voices, one named, one line to check.
    public static func finishedWithVoices(now: Date = Date()) -> MeetingLiveState {
        let state = finished(now: now)
        let voices = ["A", "B", "C"]
        var others = 0
        state.record.accurateLines = englishLines.prefix(9).enumerated().map { index, line in
            var copy = line
            if line.speaker == .me {
                copy.voice = "B"
            } else {
                copy.voice = voices[others.isMultiple(of: 2) ? 0 : 2]
                others += 1
            }
            if index == 3 { copy.note = "models disagree — \"the fifteenth of January\"" }
            return copy
        }
        state.record.speakerNames = ["A": "Budi Santoso"]
        state.record.audioFiles = [.me: "me.m4a", .others: "others.m4a"]
        state.record.accuratePass = .done(file: "accurate-transcript.md")
        state.record.notes?.stage = .accurate
        return state
    }

    // MARK: Live, Indonesian

    public static func liveIndonesian(now: Date = Date()) -> MeetingLiveState {
        let start = now.addingTimeInterval(-611)
        let record = MeetingRecord(
            title: "Rapat mingguan Contoso",
            app: .whatsapp,
            startedAt: start,
            localeIdentifier: "id-ID",
            lines: (indonesianLines + englishAside).sorted { $0.start < $1.start },
            cards: indonesianCards,
            summary: "Uji coba di dua cabang Jakarta sudah berjalan dan keluhan pelanggan turun sekitar sepertiga. "
                + "Gelombang Surabaya diundur ke 12 Januari karena pembekuan akhir tahun di Northwind. "
                + "Budi Santoso akan memastikan gudang bisa menyimpan perangkat sampai Januari. "
                + "Materi pelatihan versi bahasa Indonesia harus siap sebelum gelombang berikutnya.",
            summaryUpdatedAt: start.addingTimeInterval(540)
        )
        let state = MeetingLiveState(record: record, phase: .recording)
        state.record.notes = MeetingNotes(
            overview: record.summary,
            topics: [
                MeetingTopic(title: "Hasil uji coba Jakarta", from: 0, to: 160, points: [
                    "Uji coba di dua cabang Jakarta sudah berjalan dan keluhan turun sekitar sepertiga.",
                    "Masalah firmware pemindai di cabang kedua sudah diperbaiki.",
                ]),
                MeetingTopic(title: "Jadwal Surabaya dan lisensi", from: 160, to: 590, points: [
                    "Gelombang Surabaya diundur ke 12 Januari karena pembekuan akhir tahun di Northwind.",
                    "Lisensi tambahan belum termasuk dalam penawaran awal.",
                ]),
            ],
            decisions: MeetingOutline.decisions(indonesianCards),
            followUps: MeetingOutline.followUps(indonesianCards),
            openQuestions: MeetingOutline.openQuestions(indonesianCards),
            stage: .live,
            updatedAt: start.addingTimeInterval(540)
        )
        state.volatile = [.others: "Kalau begitu nanti saya kabari lagi"]
        state.trackLive = [.me: true, .others: true]
        state.notesStatus = .writing
        state.otherLanguageIdentifier = "en-US"
        return state
    }

    // MARK: Saved meetings

    public static func savedMeetings(now: Date = Date()) -> [MeetingRecord] {
        let day: TimeInterval = 86_400
        var first = liveEnglish(now: now.addingTimeInterval(-day)).record
        first.endedAt = first.startedAt.addingTimeInterval(1_874)

        var second = liveIndonesian(now: now.addingTimeInterval(-3 * day)).record
        second.endedAt = second.startedAt.addingTimeInterval(2_710)

        let thirdStart = now.addingTimeInterval(-6 * day - 3_600)
        let third = MeetingRecord(
            title: "Contoso design review",
            app: .browser,
            startedAt: thirdStart,
            endedAt: thirdStart.addingTimeInterval(512),
            localeIdentifier: "en-US",
            lines: Array(englishLines.prefix(9)),
            cards: [],
            summary: ""
        )
        return [second, third, first]
    }

    // MARK: Render sheets

    /// Every meeting surface, for `MeetingBoardRenderTests`.
    public static func renderSheets() -> [PreviewFixtures.RenderSheet] {
        let now = Date()
        let board = MeetingBoardMetrics.windowIdeal
        let small = MeetingBoardMetrics.windowMin
        let pane = CGSize(width: D.size.windowMin.width - D.size.railWidth, height: D.size.windowMin.height)
        let panel = CGSize(width: MeetingOfferMetrics.panelWidth + D.space.lg * 2, height: 230)

        func sheet(_ id: String, _ size: CGSize, alignment: Alignment = .top, _ view: some View) -> PreviewFixtures.RenderSheet {
            PreviewFixtures.RenderSheet(
                id: id,
                size: size,
                view: AnyView(
                    view
                        .frame(width: size.width, height: size.height, alignment: alignment)
                        .background(D.surface.deckPaint)
                )
            )
        }

        func boardView(_ state: MeetingLiveState, readingOut: Bool = false, namingVoices: Bool = false) -> some View {
            MeetingBoardView(
                state: state,
                actions: MeetingBoardActions(),
                unbounded: true,
                readingOut: readingOut,
                namingVoices: namingVoices,
                now: now
            )
        }

        return [
            sheet("meeting-board-live", board, boardView(liveEnglish(now: now))),
            sheet("meeting-board-live-min", small, boardView(liveEnglish(now: now))),
            sheet("meeting-board-mic-problem", board, boardView(microphoneProblem(now: now))),
            sheet("meeting-board-indonesian", board, boardView(liveIndonesian(now: now))),
            sheet("meeting-board-empty", board, boardView(justStarted(now: now))),
            sheet("meeting-board-finished", board, boardView(finished(now: now))),
            sheet("meeting-board-one-sided", board, boardView(finishedOneSided(now: now))),
            sheet("meeting-board-voices", board, boardView(finishedWithVoices(now: now))),
            sheet("meeting-board-voices-naming", board, boardView(finishedWithVoices(now: now), namingVoices: true)),
            sheet("meeting-board-notes-failed", small, boardView(notesFailed(now: now))),
            sheet("meeting-board-notes-unavailable", small, boardView(notesUnavailable(now: now))),
            sheet("meeting-board-readout", board, boardView(liveEnglish(now: now), readingOut: true)),
            sheet("meeting-board-readout-min", small, boardView(liveEnglish(now: now), readingOut: true)),
            sheet("meeting-board-readout-empty", small, boardView(justStarted(now: now), readingOut: true)),
            sheet("meeting-offer", panel, alignment: .center,
                  MeetingOfferView(app: .zoom, onRecord: {}, onNotNow: {}, onNeverForApp: {})),
            sheet("meeting-offer-teams", panel, alignment: .center,
                  MeetingOfferView(app: .teams, onRecord: {}, onNotNow: {}, onNeverForApp: {})),
            sheet("meeting-ended", panel, alignment: .center,
                  MeetingEndedView(app: .zoom, secondsLeft: 10, onKeepRecording: {}, onStopNow: {})),
            sheet("meeting-pane", pane,
                  MeetingsPane(meetings: savedMeetings(now: now), isRecording: false,
                               onRecord: {}, onOpen: { _ in }, onDelete: { _ in }, unbounded: true)),
            sheet("meeting-pane-recording", pane,
                  MeetingsPane(meetings: savedMeetings(now: now), isRecording: true,
                               onRecord: {}, onOpen: { _ in }, onDelete: { _ in }, unbounded: true)),
            sheet("meeting-pane-empty", pane,
                  MeetingsPane(meetings: [], isRecording: false,
                               onRecord: {}, onOpen: { _ in }, onDelete: { _ in }, unbounded: true)),
        ]
    }

    // MARK: Content

    private static func line(_ speaker: MeetingSpeaker, _ minutes: Int, _ seconds: Int, _ text: String) -> MeetingLine {
        let start = TimeInterval(minutes * 60 + seconds)
        let words = Double(text.split(separator: " ").count)
        return MeetingLine(speaker: speaker, start: start, end: start + words * 0.4, text: text)
    }

    static let englishLines: [MeetingLine] = [
        line(.others, 0, 4, "Morning, can everyone hear me? Budi Santoso here from Northwind."),
        line(.me, 0, 11, "Loud and clear, Budi. Thanks for making the time."),
        line(.others, 0, 18, "Let's start with where the rollout stands on your side."),
        line(.me, 0, 26, "Contoso finished the pilot at the two Jakarta branches last Friday."),
        line(.me, 0, 41, "Both sites are live, and support tickets dropped by about a third in the first week."),
        line(.others, 1, 2, "That's better than we expected. Any trouble with the barcode scanners?"),
        line(.me, 1, 15, "One firmware problem at the second branch, which the vendor patched on Tuesday."),
        line(.others, 1, 38, "Good. Our concern is the training material, it's still only in English."),
        line(.me, 1, 55, "We can have the Indonesian version ready before the next wave."),
        line(.others, 2, 20, "When is the next wave, realistically?"),
        line(.me, 2, 31, "We proposed the fourteenth of December for the five Surabaya stores."),
        line(.others, 2, 52, "December is tight for us because of the year-end freeze."),
        line(.others, 3, 10, "Could we move Surabaya to the second week of January?"),
        line(.me, 3, 26, "That works if the hardware can stay in your warehouse until then."),
        line(.others, 3, 45, "It can. I'll confirm the storage with our logistics team."),
        line(.me, 4, 12, "Then let's agree on the twelfth of January for Surabaya."),
        line(.others, 4, 30, "Agreed. The twelfth of January."),
        line(.others, 4, 58, "Next, the budget. Finance asked whether the extra licences are in the original quote."),
        line(.me, 5, 20, "They are not. The twenty extra seats would be a change request."),
        line(.others, 5, 44, "Then send us a revised quote and we'll take it to the steering committee."),
        line(.me, 6, 5, "I'll send it by Thursday."),
        line(.others, 6, 40, "On data migration, the old customer records are still in the legacy system."),
        line(.me, 7, 12, "We'd recommend migrating only the last three years and archiving the rest."),
        line(.others, 7, 44, "Legal needs to sign off on archiving. I'll ask them this week."),
        line(.me, 8, 30, "Meanwhile our team can run a trial migration on a copy of the data."),
        line(.others, 9, 15, "Yes, please do that, but on the anonymised copy only."),
        line(.me, 10, 5, "Understood. Anonymised copy only."),
        line(.others, 11, 20, "Last item, the go-live announcement to the store managers."),
        line(.me, 12, 2, "We'll draft it and you send it from Northwind, so it comes from your own head office."),
        line(.others, 13, 10, "That makes sense. Let's review the draft at our next check-in."),
        line(.me, 13, 40, "Same time next week, then?"),
    ]

    static func englishCards(start: Date) -> [MeetingCard] {
        func at(_ m: Int, _ s: Int) -> TimeInterval { TimeInterval(m * 60 + s) }
        return [
            MeetingCard(
                from: at(0, 0), to: at(2, 20),
                points: [
                    "Pilot is live at both Jakarta branches; support tickets down about a third in week one.",
                    "The scanner firmware fault at the second branch was patched on Tuesday.",
                    "Northwind's concern: the training material is only in English.",
                ],
                actions: [MeetingAction(text: "Prepare the Indonesian training material before the next wave")],
                createdAt: start.addingTimeInterval(at(2, 24))
            ),
            MeetingCard(
                from: at(2, 20), to: at(4, 58),
                points: [
                    "Contoso proposed 14 December for the five Surabaya stores.",
                    "Northwind's year-end freeze makes December tight.",
                ],
                decisions: ["The Surabaya wave moves to 12 January."],
                actions: [MeetingAction(text: "Confirm the hardware can stay in the warehouse until January",
                                        owner: "Budi Santoso")],
                createdAt: start.addingTimeInterval(at(5, 2))
            ),
            MeetingCard(
                from: at(4, 58), to: at(6, 40),
                points: ["The twenty extra licences are not in the original quote; they are a change request."],
                decisions: ["The extra licences go to the steering committee as a change request."],
                actions: [MeetingAction(text: "Send the revised quote by Thursday", by: .init(side: .me), due: "by Thursday")],
                questions: ["Does the steering committee meet again before the January wave?"],
                createdAt: start.addingTimeInterval(at(6, 44))
            ),
            MeetingCard(
                from: at(6, 40), to: at(9, 15),
                points: [
                    "Old customer records are still in the legacy system.",
                    "Contoso recommends migrating the last three years and archiving the rest.",
                ],
                actions: [
                    MeetingAction(text: "Ask Legal to sign off on archiving", owner: "Budi Santoso", due: "this week"),
                    MeetingAction(text: "Run a trial migration on a copy of the data", by: .init(side: .others)),
                ],
                questions: ["We haven't decided how long the archive has to be kept."],
                createdAt: start.addingTimeInterval(at(9, 19))
            ),
            MeetingCard(
                from: at(9, 15), to: at(12, 30),
                points: [
                    "The trial migration runs on the anonymised copy only.",
                    "The go-live announcement to store managers was discussed.",
                ],
                decisions: [
                    "The trial migration uses the anonymised copy only.",
                    "Northwind sends the go-live announcement from its head office.",
                ],
                actions: [
                    MeetingAction(text: "Draft the go-live announcement for store managers", by: .init(side: .me)),
                    // Repeated on purpose, with the owner the first mention lacked: the aggregate
                    // keeps one line and takes the owner.
                    MeetingAction(text: "Run a trial migration on a copy of the data", askedBy: .init(side: .others)),
                ],
                createdAt: start.addingTimeInterval(at(12, 34))
            ),
        ]
    }

    /// The key points the notes open with: one to a line, as `MeetingNotes.overview` holds them.
    static let englishOverview = MeetingNotes.overview(from: [
        "The Jakarta pilot is live at both branches and support tickets fell by about a third.",
        "The Surabaya wave moves to 12 January because of Northwind's year-end freeze.",
        "The twenty extra licences go to the steering committee as a change request.",
        "Data migration starts with a trial on the anonymised copy once Legal has signed off the archiving.",
    ])

    /// The notes the five cards build up to: four topics, the last still open while the meeting runs.
    static func englishNotes(stage: MeetingNotes.Stage, updatedAt: Date) -> MeetingNotes {
        func at(_ m: Int, _ s: Int) -> TimeInterval { TimeInterval(m * 60 + s) }
        let cards = englishCards(start: updatedAt)
        return MeetingNotes(
            overview: englishOverview,
            topics: [
                MeetingTopic(title: "Jakarta pilot results", from: at(0, 0), to: at(2, 20), points: [
                    "The pilot is live at both Jakarta branches and support tickets fell by about a third in the first week.",
                    "The scanner firmware fault at the second branch was patched on Tuesday.",
                    "Northwind needs the training material in Indonesian before the next wave.",
                ]),
                MeetingTopic(title: "Surabaya wave date", from: at(2, 20), to: at(4, 58), points: [
                    "Northwind's year-end freeze rules out 14 December for the five Surabaya stores.",
                    "The wave moves to 12 January, with the hardware held in Northwind's warehouse until then.",
                ]),
                MeetingTopic(title: "Extra licences", from: at(4, 58), to: at(6, 40), points: [
                    "The twenty extra licences are not in the original quote and are a change request.",
                    "A revised quote goes to the steering committee.",
                ]),
                MeetingTopic(title: "Data migration and go-live", from: at(6, 40), to: at(12, 30), points: [
                    "Contoso recommends migrating the last three years of customer records and archiving the rest.",
                    "The trial migration runs on the anonymised copy only.",
                    "Northwind sends the go-live announcement to store managers from its head office.",
                ]),
            ],
            decisions: MeetingOutline.decisions(cards),
            followUps: MeetingOutline.followUps(cards),
            openQuestions: MeetingOutline.openQuestions(cards),
            stage: stage,
            updatedAt: updatedAt
        )
    }

    static let indonesianLines: [MeetingLine] = [
        line(.others, 0, 5, "Selamat pagi semua, saya Budi Santoso dari Northwind."),
        line(.me, 0, 12, "Pagi, Pak Budi. Terima kasih sudah meluangkan waktu."),
        line(.others, 0, 20, "Bagaimana perkembangan uji coba di Jakarta?"),
        line(.me, 0, 31, "Dua cabang sudah berjalan sejak Jumat lalu, dan keluhan turun sekitar sepertiga."),
        line(.others, 1, 3, "Bagus sekali. Ada masalah dengan pemindai barcode?"),
        line(.me, 1, 16, "Ada satu masalah firmware di cabang kedua, tapi sudah diperbaiki hari Selasa."),
        line(.others, 1, 49, "Kami khawatir materi pelatihannya masih dalam bahasa Inggris."),
        line(.me, 2, 6, "Versi bahasa Indonesia akan kami siapkan sebelum gelombang berikutnya."),
        line(.others, 2, 40, "Gelombang berikutnya rencananya kapan?"),
        line(.me, 2, 52, "Kami usulkan tanggal empat belas Desember untuk lima toko di Surabaya."),
        line(.others, 3, 20, "Desember agak sulit karena ada pembekuan akhir tahun."),
        line(.others, 3, 41, "Bisa diundur ke minggu kedua Januari?"),
        line(.me, 4, 2, "Bisa, asalkan perangkatnya boleh disimpan di gudang Northwind sampai saat itu."),
        line(.others, 4, 30, "Boleh. Saya akan pastikan dengan tim logistik."),
        line(.me, 5, 8, "Kalau begitu kita sepakati tanggal dua belas Januari untuk Surabaya."),
        line(.others, 5, 20, "Setuju, dua belas Januari."),
        line(.others, 7, 45, "Untuk anggaran, bagian keuangan menanyakan soal lisensi tambahan."),
        line(.me, 8, 10, "Lisensi tambahan belum termasuk dalam penawaran awal."),
        line(.others, 9, 2, "Tolong kirimkan penawaran revisi sebelum hari Kamis."),
        line(.me, 9, 40, "Baik, akan saya kirim paling lambat Kamis."),
    ]

    /// A minute in English inside the Indonesian meeting, kept in English: what a meeting held in
    /// two languages looks like on the board.
    static let englishAside: [MeetingLine] = [
        line(.others, 6, 2, "Sorry to jump in from the regional office. Is the date for Surabaya confirmed now?"),
        line(.me, 6, 15, "Yes, we just agreed on the twelfth of January, as long as the hardware can stay in the warehouse."),
        line(.others, 6, 31, "Good, then I will tell the finance team today. Thank you."),
    ].map { line in
        var line = line
        line.language = "en-US"
        return line
    }

    static let indonesianCards: [MeetingCard] = [
        MeetingCard(
            from: 0, to: 160,
            points: [
                "Uji coba di dua cabang Jakarta sudah berjalan; keluhan turun sekitar sepertiga.",
                "Masalah firmware pemindai di cabang kedua sudah diperbaiki.",
            ],
            actions: [MeetingAction(text: "Siapkan materi pelatihan versi bahasa Indonesia")]
        ),
        MeetingCard(
            from: 160, to: 330,
            points: ["Desember sulit karena pembekuan akhir tahun di Northwind."],
            decisions: ["Gelombang Surabaya diundur ke 12 Januari."],
            actions: [MeetingAction(text: "Pastikan gudang bisa menyimpan perangkat sampai Januari",
                                    owner: "Budi Santoso")]
        ),
        MeetingCard(
            from: 330, to: 590,
            points: ["Lisensi tambahan belum termasuk dalam penawaran awal."],
            actions: [MeetingAction(text: "Kirim penawaran revisi paling lambat Kamis", by: .init(side: .me), due: "paling lambat Kamis")],
            questions: ["Apakah pelatihan untuk kasir termasuk dalam penawaran revisi?"]
        ),
    ]
}

#Preview("Meeting board — live") {
    MeetingBoardView(state: MeetingFixtures.liveEnglish(), actions: MeetingBoardActions())
        .frame(width: 1_200, height: 760)
}

#Preview("Meeting board — read out") {
    MeetingBoardView(state: MeetingFixtures.liveEnglish(), actions: MeetingBoardActions(),
                     unbounded: false, readingOut: true)
        .frame(width: 1_200, height: 760)
}

#Preview("Meeting offer") {
    MeetingOfferView(app: .zoom, onRecord: {}, onNotNow: {}, onNeverForApp: {})
        .padding(D.space.lg)
        .background(D.surface.deckPaint)
}
#endif
