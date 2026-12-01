import Foundation

// MARK: - EdictCommandLine

/// The `edict` command: read-only questions about what Edict has stored.
///
/// The whole command lives here, in the library, so it is tested like any other type; the
/// executable is three lines that pass it the arguments. It prints what it is asked for and nothing
/// else — no log, no file — because what it prints is the user's own words.
public enum EdictCommandLine {

    public static let usage = """
        edict — read what Edict has stored. It never changes anything.

          edict last [--imports] [--json]     the most recent dictation (--imports counts files too)
          edict list [-n N] [--json]          the newest N entries (default 10)
          edict search WORDS [-n N] [--json]  entries containing every word
          edict show ID [--json]              one entry in full, by the start of its id
          edict meetings [-n N] [--json]      saved meetings
          edict meeting ID                    one meeting as Markdown, by the start of its id
          edict help

        Reads ~/Library/Application Support/Edict, or EDICT_SUPPORT_DIR when it is set.

        """

    /// - Returns: the exit status: 0 done, 1 nothing matched, 2 a mistake in the arguments or a
    ///   store that could not be read.
    public static func run(
        _ arguments: [String],
        directory: URL = HistoryReader.directory,
        timeZone: TimeZone = .current,
        out: (String) -> Void,
        err: (String) -> Void
    ) -> Int32 {
        var arguments = arguments
        guard !arguments.isEmpty else { out(usage); return 0 }
        let command = arguments.removeFirst()

        var json = false, imports = false
        var limit: Int?
        var words: [String] = []
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--json": json = true
            case "--imports": imports = true
            case "-n", "--limit":
                index += 1
                guard index < arguments.count, let value = Int(arguments[index]), value > 0 else {
                    err("edict: \(argument) needs a number above zero\n")
                    return 2
                }
                limit = value
            default:
                if argument.hasPrefix("-"), argument.count > 1 {
                    err("edict: unknown option \(argument)\n")
                    return 2
                }
                words.append(argument)
            }
            index += 1
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"

        func history() -> [Transcript]? {
            do { return try HistoryReader.transcripts(in: directory) } catch {
                err("edict: history.json could not be read: \(error.localizedDescription)\n")
                return nil
            }
        }

        switch command {
        case "help", "--help", "-h":
            out(usage)
            return 0

        case "last":
            guard let all = history() else { return 2 }
            guard let transcript = HistoryReader.last(in: all, dictatedOnly: !imports) else {
                err("edict: no dictations yet\n")
                return 1
            }
            out(json ? encode([entry(transcript, full: true)]) : HistoryReader.inserted(transcript) + "\n")
            return 0

        case "list":
            guard let all = history() else { return 2 }
            return print(Array(all.prefix(limit ?? 10)), json: json, formatter: formatter, out: out)

        case "search":
            guard !words.isEmpty else { err("edict: search needs at least one word\n"); return 2 }
            guard let all = history() else { return 2 }
            let found = HistoryReader.search(words.joined(separator: " "), in: all, limit: limit ?? 10)
            return print(found, json: json, formatter: formatter, out: out)

        case "show":
            guard let prefix = words.first else { err("edict: show needs the start of an id\n"); return 2 }
            guard let all = history() else { return 2 }
            let found = HistoryReader.matching(idPrefix: prefix, in: all)
            guard found.count == 1, let transcript = found.first else {
                err(found.isEmpty ? "edict: no entry has an id starting \(prefix)\n"
                                  : "edict: \(found.count) entries have an id starting \(prefix); give more of it\n")
                return found.isEmpty ? 1 : 2
            }
            out(json ? encode([entry(transcript, full: true)]) : HistoryReader.inserted(transcript) + "\n")
            return 0

        case "meetings":
            let meetings = Array(HistoryReader.meetings(in: directory).prefix(limit ?? 10))
            if json {
                out(encode(meetings.map { meeting in
                    [
                        "id": meeting.id.uuidString.lowercased(),
                        "startedAt": ISO8601DateFormatter().string(from: meeting.startedAt),
                        "title": meeting.title,
                        "app": meeting.app.displayName,
                        "minutes": String(Int(((meeting.duration ?? 0) / 60).rounded())),
                        "lines": String(meeting.bestLines.count),
                    ]
                }))
            } else {
                for meeting in meetings {
                    let minutes = Int(((meeting.duration ?? 0) / 60).rounded())
                    out("\(MeetingStore.idPrefix(meeting.id))  \(formatter.string(from: meeting.startedAt))  "
                        + "\(minutes) min  \(meeting.title)\n")
                }
            }
            return meetings.isEmpty ? 1 : 0

        case "meeting":
            guard let prefix = words.first else { err("edict: meeting needs the start of an id\n"); return 2 }
            let found = HistoryReader.matching(idPrefix: prefix, in: HistoryReader.meetings(in: directory))
            guard found.count == 1, let meeting = found.first else {
                err(found.isEmpty ? "edict: no meeting has an id starting \(prefix)\n"
                                  : "edict: \(found.count) meetings have an id starting \(prefix); give more of it\n")
                return found.isEmpty ? 1 : 2
            }
            out(MeetingStore.markdown(meeting, timeZone: timeZone))
            return 0

        default:
            err("edict: unknown command \(command)\n\n" + usage)
            return 2
        }
    }

    // MARK: Output

    private static func print(
        _ transcripts: [Transcript], json: Bool, formatter: DateFormatter, out: (String) -> Void
    ) -> Int32 {
        if json {
            out(encode(transcripts.map { entry($0, full: true) }))
        } else {
            for transcript in transcripts { out(line(transcript, formatter: formatter) + "\n") }
        }
        return transcripts.isEmpty ? 1 : 0
    }

    /// `3f2a9c1b  2026-11-30 14:05  en-US  Slack  The first eighty characters…`
    static func line(_ transcript: Transcript, formatter: DateFormatter) -> String {
        let text = HistoryReader.inserted(transcript)
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        let shown = text.count > 80 ? String(text.prefix(79)) + "…" : text
        let from = transcript.source.importedFilename ?? transcript.targetAppName ?? "-"
        return [
            String(transcript.id.uuidString.lowercased().prefix(8)),
            formatter.string(from: transcript.createdAt),
            transcript.localeIdentifier,
            from,
            shown,
        ].joined(separator: "  ")
    }

    private static func entry(_ transcript: Transcript, full: Bool) -> [String: String] {
        var entry: [String: String] = [
            "id": transcript.id.uuidString.lowercased(),
            "createdAt": ISO8601DateFormatter().string(from: transcript.createdAt),
            "locale": transcript.localeIdentifier,
            "source": transcript.isImported ? "imported" : "dictated",
            "text": HistoryReader.inserted(transcript),
        ]
        if let filename = transcript.source.importedFilename { entry["filename"] = filename }
        if let app = transcript.targetAppName { entry["app"] = app }
        if transcript.rawText != transcript.text { entry["asHeard"] = transcript.rawText }
        return entry
    }

    private static func encode(_ entries: [[String: String]]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = (try? encoder.encode(entries)) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}
