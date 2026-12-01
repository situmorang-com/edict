import Foundation

// MARK: - HistoryReader

/// Read-only access to what Edict has stored, for a script, an agent or a Shortcuts action.
///
/// **It never writes and never creates anything.** `HistoryStore.load()` repairs: it quarantines a
/// file it cannot read and reinstates a backup, which is right for the app and wrong for a command
/// somebody runs while the app is open — two writers on `history.json` is how history was once cut
/// from thirty transcripts to two. So this decodes the file as it stands and reports a file it
/// cannot read as an error. It also composes the directory by name instead of through
/// `AppPaths.supportDirectory`, which would create it.
public enum HistoryReader {

    /// Where the stores are, without creating the folder. `EDICT_SUPPORT_DIR` is honoured, so a
    /// test or a trial run reads its own copy.
    public static var directory: URL { AppPaths.overrideDirectory ?? AppPaths.defaultSupportDirectoryURL }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Every stored transcript, newest first. No file means no history, not an error.
    public static func transcripts(in directory: URL = directory) throws -> [Transcript] {
        let url = AppPaths.historyFile(in: directory)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let all = try decoder().decode([Transcript].self, from: Data(contentsOf: url))
        return all.sorted { $0.createdAt > $1.createdAt }
    }

    /// Every saved meeting, newest first. A folder whose `meeting.json` cannot be read is skipped.
    public static func meetings(in directory: URL = directory) -> [MeetingRecord] {
        let root = directory.appendingPathComponent("meetings", isDirectory: true)
        guard let folders = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        return folders.compactMap { folder -> MeetingRecord? in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(MeetingStore.recordFileName)) else { return nil }
            return try? MeetingStore.makeDecoder().decode(MeetingRecord.self, from: data)
        }
        .sorted { $0.startedAt > $1.startedAt }
    }

    // MARK: Queries

    /// The words that reached the cursor: the cleaned-up text when clean-up ran before inserting,
    /// otherwise the transcript.
    public static func inserted(_ transcript: Transcript) -> String {
        if let refined = transcript.refinement, refined.didInsertRefinedText, let text = refined.text { return text }
        return transcript.text
    }

    /// The newest transcript, optionally counting only dictations — "paste what I just said" does
    /// not mean an hour-long file that happened to finish importing since.
    public static func last(in transcripts: [Transcript], dictatedOnly: Bool = true) -> Transcript? {
        transcripts.filter { !dictatedOnly || !$0.isImported }.max { $0.createdAt < $1.createdAt }
    }

    /// Transcripts that contain every word of `query`, newest first, ignoring case and accents.
    /// Looks in the text, the text as heard, the file name and the app, as the history pane does.
    public static func search(_ query: String, in transcripts: [Transcript], limit: Int? = nil) -> [Transcript] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        let found = transcripts.filter { transcript in
            words.allSatisfy { word in
                transcript.text.containsLoosely(word)
                    || transcript.rawText.containsLoosely(word)
                    || (transcript.source.importedFilename?.containsLoosely(word) ?? false)
                    || (transcript.targetAppName?.containsLoosely(word) ?? false)
            }
        }
        .sorted { $0.createdAt > $1.createdAt }
        return limit.map { Array(found.prefix(max(0, $0))) } ?? found
    }

    /// The entries whose id starts with `prefix`, compared without case or hyphens.
    public static func matching<T: Identifiable>(idPrefix prefix: String, in items: [T]) -> [T] where T.ID == UUID {
        let wanted = prefix.lowercased().filter { $0 != "-" }
        guard !wanted.isEmpty else { return [] }
        return items.filter { $0.id.uuidString.lowercased().filter { $0 != "-" }.hasPrefix(wanted) }
    }
}
