import Foundation
import Observation

/// Owns the saved meetings: one folder per meeting under `<support>/meetings/`, holding
/// `meeting.json` next to its audio tracks.
///
/// **One folder per meeting, not one file for all of them.** A meeting is large (hours of lines) and
/// written every few seconds while it runs; a single `meetings.json` would rewrite every past meeting
/// on each of those saves, and one torn write would cost all of them. Per-folder files also let the
/// audio and the after-call transcript sit beside the record they belong to, so "Show in Finder"
/// shows one meeting, and deleting a meeting is deleting a folder.
///
/// **Folder names are chosen once.** `<yyyy-MM-dd HHmm> <first 8 of the id>` in local time, so the
/// folders sort by date in Finder and two meetings in the same minute still differ. The name is
/// composed when the folder is created and never recomputed: a time-zone change would otherwise
/// move a meeting's expected folder away from its real one. `load()` learns each meeting's folder
/// from where its `meeting.json` was found.
///
/// **Saving during a meeting is debounced.** The controller saves after every line; `saveSoon`
/// updates `meetings` at once and writes at most every ``debounce`` seconds, encoding off the main
/// actor. `flush()` writes whatever is pending, and must be called when a meeting ends and when
/// the app quits.
///
/// Like everything else in Edict, writes go through `AppPaths.writeAtomically`, which keeps the
/// previous version as `meeting.json.bak`; `load()` falls back to it when `meeting.json` cannot be
/// read. Nothing here logs meeting text — counts only.
@MainActor @Observable
public final class MeetingStore {

    /// Newest first, by `startedAt`. Filled by ``load()`` and kept current by every save and delete.
    public private(set) var meetings: [MeetingRecord] = []
    /// How many `meeting.json` files the last load could not read (and had no readable backup for).
    /// They are left on disk untouched.
    public private(set) var lastLoadSkipped = 0
    /// Why the last debounced write failed, or `nil`. A debounced write has no caller to throw to.
    public private(set) var lastSaveError: String?

    public let directory: URL

    /// Seconds a ``saveSoon(_:)`` waits for further changes before writing.
    @ObservationIgnored public var debounce: TimeInterval = 2

    @ObservationIgnored private var folders: [UUID: URL] = [:]
    @ObservationIgnored private var pending: [UUID: MeetingRecord] = [:]
    @ObservationIgnored private var pendingTask: Task<Void, Never>?

    nonisolated public static let recordFileName = "meeting.json"

    public init(directory: URL = AppPaths.supportDirectory.appendingPathComponent("meetings", isDirectory: true)) {
        self.directory = directory
    }

    // MARK: - Folders

    /// The folder for a meeting: where it was found or created, else an existing folder whose name
    /// ends in the id's prefix, else `<dir>/<full id>` — a path that does not exist yet, so a caller
    /// that asks before ``createFolder(for:)`` gets a stable, harmless answer.
    public func folder(for id: UUID) -> URL {
        if let known = folders[id] { return known }
        let suffix = " " + Self.idPrefix(id)
        if let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
           let match = names.first(where: { $0.hasSuffix(suffix) }) {
            let url = directory.appendingPathComponent(match, isDirectory: true)
            folders[id] = url
            return url
        }
        return directory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// Create the meeting's folder, so the recorder has somewhere to write audio before the first
    /// save. Idempotent: a second call returns the same folder.
    public func createFolder(for record: MeetingRecord) throws -> URL {
        if let known = folders[record.id] {
            try FileManager.default.createDirectory(at: known, withIntermediateDirectories: true)
            return known
        }
        let url = directory.appendingPathComponent(Self.folderName(for: record), isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        folders[record.id] = url
        return url
    }

    /// `2026-11-30 1405 3f2a9c1b`: local start time to the minute, then the first eight hex digits of
    /// the id.
    nonisolated public static func folderName(for record: MeetingRecord, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        return "\(formatter.string(from: record.startedAt)) \(idPrefix(record.id))"
    }

    nonisolated static func idPrefix(_ id: UUID) -> String {
        String(id.uuidString.lowercased().prefix(8))
    }

    // MARK: - Load

    /// Read every meeting folder. A `meeting.json` that cannot be read is replaced by its `.bak` when
    /// that reads, and otherwise skipped and counted in ``lastLoadSkipped`` — one damaged meeting
    /// must never hide the others. Folders with no record at all (audio from a meeting that never
    /// saved) are ignored.
    public func load() {
        flushQuietly()
        var loaded: [MeetingRecord] = []
        var found: [UUID: URL] = [:]
        var skipped = 0
        var recovered = 0
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where !name.hasPrefix(".") {
            let folder = directory.appendingPathComponent(name, isDirectory: true)
            let file = folder.appendingPathComponent(Self.recordFileName)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            if let record = Self.decode(file) {
                loaded.append(record)
                found[record.id] = folder
            } else if let record = Self.decode(file.appendingPathExtension("bak")) {
                loaded.append(record)
                found[record.id] = folder
                recovered += 1
            } else {
                skipped += 1
            }
        }
        meetings = loaded.sorted { $0.startedAt > $1.startedAt }
        folders = found
        lastLoadSkipped = skipped
        if skipped > 0 || recovered > 0 {
            Log.data.error("meetings: loaded \(loaded.count, privacy: .public), \(recovered, privacy: .public) from backup, skipped \(skipped, privacy: .public) unreadable")
        }
    }

    nonisolated private static func decode(_ url: URL) -> MeetingRecord? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return try? makeDecoder().decode(MeetingRecord.self, from: data)
    }

    // MARK: - Save

    /// Write `meeting.json` now, atomically, and update ``meetings``. Creates the folder if needed.
    /// Supersedes any pending ``saveSoon(_:)`` of the same meeting.
    public func save(_ record: MeetingRecord) throws {
        pending[record.id] = nil
        adopt(record)
        let folder = try createFolder(for: record)
        let data = try Self.makeEncoder().encode(record)
        try AppPaths.writeAtomically(data, to: folder.appendingPathComponent(Self.recordFileName))
    }

    /// Update ``meetings`` now and write within ``debounce`` seconds. For the many saves of a meeting
    /// in progress; the last record given wins.
    public func saveSoon(_ record: MeetingRecord) {
        adopt(record)
        pending[record.id] = record
        guard pendingTask == nil else { return }
        let delay = debounce
        pendingTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.writePending()
        }
    }

    /// Write every pending ``saveSoon(_:)`` now. Throws the first failure; every record is attempted.
    public func flush() throws {
        pendingTask?.cancel()
        pendingTask = nil
        let records = Array(pending.values)
        pending.removeAll()
        var firstError: (any Error)?
        for record in records {
            do {
                let folder = try createFolder(for: record)
                try AppPaths.writeAtomically(try Self.makeEncoder().encode(record), to: folder.appendingPathComponent(Self.recordFileName))
            } catch {
                firstError = firstError ?? error
            }
        }
        if let firstError {
            lastSaveError = firstError.localizedDescription
            throw firstError
        }
    }

    /// The debounced write. Encodes and writes off the main actor: a three-hour meeting is a few
    /// hundred kilobytes of JSON, which is not work for the thread drawing the board.
    private func writePending() async {
        pendingTask = nil
        let jobs: [(MeetingRecord, URL)]
        do {
            jobs = try pending.values.map { ($0, try createFolder(for: $0)) }
        } catch {
            lastSaveError = error.localizedDescription
            Log.data.error("meetings: could not create a meeting folder for a debounced save")
            return
        }
        pending.removeAll()
        let failures = await Task.detached(priority: .utility) { () -> [String] in
            var failures: [String] = []
            for (record, folder) in jobs {
                // Deleted while this write was waiting: writing now would bring the folder back.
                guard FileManager.default.fileExists(atPath: folder.path) else { continue }
                do {
                    let data = try MeetingStore.makeEncoder().encode(record)
                    try AppPaths.writeAtomically(data, to: folder.appendingPathComponent(MeetingStore.recordFileName))
                } catch {
                    failures.append(error.localizedDescription)
                }
            }
            return failures
        }.value
        lastSaveError = failures.first
        if !failures.isEmpty {
            Log.data.error("meetings: \(failures.count, privacy: .public) debounced save(s) failed")
        }
    }

    private func flushQuietly() {
        do { try flush() } catch {
            Log.data.error("meetings: flush before load failed")
        }
    }

    private func adopt(_ record: MeetingRecord) {
        if let index = meetings.firstIndex(where: { $0.id == record.id }) {
            meetings[index] = record
        } else {
            meetings.append(record)
        }
        meetings.sort { $0.startedAt > $1.startedAt }
    }

    // MARK: - Delete

    /// Remove the meeting and its folder, audio and after-call transcript included. A meeting whose
    /// folder is already gone is simply forgotten.
    public func delete(_ id: UUID) throws {
        pending[id] = nil
        let url = folder(for: id)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        folders[id] = nil
        meetings.removeAll { $0.id == id }
    }

    // MARK: - Coding

    /// Pretty-printed: a meeting file is one meeting, and someone may well open it.
    nonisolated static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    nonisolated static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    // MARK: - Markdown

    /// The name DOWNLOAD MARKDOWN offers: `<yyyy-MM-dd> <title>.md` in local time, so a folder of
    /// them sorts by date and each still says which meeting it was. The app's name stands in for an
    /// empty title, as it does in the Markdown's heading.
    nonisolated public static func markdownFilename(for record: MeetingRecord, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let trimmed = record.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = TranscriptExport.sanitizeForFilename(trimmed.isEmpty ? record.app.displayName : trimmed)
        // A leading dot would hide the file in Finder.
        let visible = String(title.drop(while: { $0 == "." }))
        let name = [formatter.string(from: record.startedAt), visible]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return name + ".md"
    }

    /// The meeting as Markdown for DOWNLOAD MARKDOWN, laid out as minutes (`skills/meeting-minutes`):
    /// the header facts, then summary, decisions and action items — each present even when empty —
    /// then the discussion by topic, the pointers the notes were written from, and the transcript
    /// as `[mm:ss] You: …`.
    nonisolated public static func markdown(_ record: MeetingRecord) -> String {
        markdown(record, timeZone: .current)
    }

    nonisolated static func markdown(_ record: MeetingRecord, timeZone: TimeZone) -> String {
        func format(_ pattern: String, _ date: Date) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = pattern
            return formatter.string(from: date)
        }

        let title = record.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var out = "# \(title.isEmpty ? record.app.displayName : title)\n\n"
        out += "- **Date:** \(format("EEEE d MMMM yyyy", record.startedAt))\n"
        if let ended = record.endedAt, let duration = record.duration {
            out += "- **Time:** \(format("HH:mm", record.startedAt))–\(format("HH:mm", ended)) (\(durationText(duration)))\n"
        } else {
            out += "- **Time:** \(format("HH:mm", record.startedAt)), in progress\n"
        }
        out += "- **Held on:** \(record.app.displayName)\n"
        let present = MeetingMinutes.present(record)
        if !present.isEmpty { out += "- **Present:** \(present.joined(separator: ", "))\n" }
        var remarks: [String] = []
        if let basis = MeetingMinutes.basis(record) { remarks.append(basis) }
        // Minutes say what they could not hear. Notes from one side of a call read as the whole of it.
        if record.mySideMissing { remarks.append("Only the other side of the call was recorded.") }
        if !remarks.isEmpty { out += "\n" + remarks.joined(separator: " ") + "\n" }

        // What came of the meeting first, then the discussion it came out of.
        let notes = record.shownNotes
        let none = MeetingMinutes.none(finished: record.endedAt != nil) + "\n"
        if !notes.isEmpty {
            if !notes.highlights.isEmpty {
                out += "\n## \(MeetingMinutes.summary)\n\n" + notes.highlights.map { "- \($0)\n" }.joined()
            }
            out += "\n## \(MeetingMinutes.decisions)\n\n"
            out += notes.decisions.isEmpty ? none : notes.decisions.enumerated().map { "\($0.offset + 1). \($0.element)\n" }.joined()
            out += "\n## \(MeetingMinutes.actionItems)\n\n"
            out += notes.followUps.isEmpty ? none : notes.followUps.map { taskLine($0, in: record, timeZone: timeZone) }.joined()
            // Left out, not "None recorded", where nobody looked for them (notes from before
            // Edict did).
            if let questions = notes.openQuestions {
                out += "\n## \(MeetingMinutes.openQuestions)\n\n"
                out += questions.isEmpty ? none : questions.map { "- \($0)\n" }.joined()
            }
            if !notes.topics.isEmpty {
                out += "\n## \(MeetingMinutes.discussed)\n"
                for topic in notes.topics {
                    let times = "\(MeetingClock.string(topic.from))–\(MeetingClock.string(topic.to))"
                    out += "\n### " + (topic.title.isEmpty ? times : "\(topic.title) (\(times))") + "\n\n"
                    for point in topic.points { out += "- \(point)\n" }
                }
            }
        }

        let cards = record.cards.filter { !$0.isEmpty }
        if !cards.isEmpty {
            out += "\n## Pointers\n"
            for card in cards {
                out += "\n### \(MeetingClock.string(card.from))–\(MeetingClock.string(card.to))\n\n"
                for point in card.points { out += "- \(point)\n" }
                if !card.decisions.isEmpty {
                    out += "\n**\(MeetingMinutes.decisions)**\n\n"
                    for decision in card.decisions { out += "- \(decision)\n" }
                }
                if !card.actions.isEmpty {
                    out += "\n**\(MeetingMinutes.actionItems)**\n\n"
                    // No checkbox here: a task belongs on one list, and the one above is it.
                    for action in card.actions {
                        out += "- \(action.text) — \(action.detail(names: record.speakerNames, meetingDate: record.startedAt, timeZone: timeZone))\n"
                    }
                }
                if let questions = card.questions, !questions.isEmpty {
                    out += "\n**\(MeetingMinutes.openQuestions)**\n\n"
                    for question in questions { out += "- \(question)\n" }
                }
            }
        }

        // The after-call transcript when there is one: it has the voices apart, and their names.
        let lines = record.bestLines.sorted { $0.start < $1.start }
        if !lines.isEmpty {
            out += "\n## Transcript\n\n"
            if record.accurateLines != nil, lines.contains(where: { $0.note != nil }) {
                out += "Lines marked *(check)* are ones the two readers disagreed on.\n\n"
            }
            for line in lines {
                let label = MeetingVoices.label(for: line, names: record.speakerNames)
                out += "[\(MeetingClock.string(line.start))] \(label): \(line.text.trimmingCharacters(in: .whitespacesAndNewlines))"
                    + (line.note == nil ? "" : " *(check)*") + "\n"
            }
        }
        return out
    }

    /// An action item as a task-list line: the task, then whose it is and when it is due.
    nonisolated static func taskLine(_ action: MeetingAction, in record: MeetingRecord, timeZone: TimeZone) -> String {
        "- [ ] \(action.text) — \(action.detail(names: record.speakerNames, meetingDate: record.startedAt, timeZone: timeZone))\n"
    }

    /// "42 min", "1 h 05 min", or "under a minute".
    nonisolated static func durationText(_ seconds: TimeInterval) -> String {
        let minutes = Int((max(0, seconds) / 60).rounded())
        if minutes == 0 { return "under a minute" }
        if minutes < 60 { return "\(minutes) min" }
        return String(format: "%d h %02d min", minutes / 60, minutes % 60)
    }
}
