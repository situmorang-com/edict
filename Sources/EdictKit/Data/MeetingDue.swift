import Foundation

// MARK: - MeetingDue

/// When an action item is due: found in the words that took the task on, and turned into a
/// calendar date for showing.
///
/// Mechanical, so it is Swift and not the model. The model was never asked for a date: a date it
/// supplied would have to be checked against the sentence anyway, and the sentence is all there is
/// to check it against. A date nobody said is never written (`skills/meeting-minutes`, "Action item").
public enum MeetingDue {

    private static let weekdays: [String: Int] = [
        "sunday": 1, "monday": 2, "tuesday": 3, "wednesday": 4, "thursday": 5, "friday": 6, "saturday": 7,
        "minggu": 1, "senin": 2, "selasa": 3, "rabu": 4, "kamis": 5, "jumat": 6, "sabtu": 7,
    ]

    /// Ways of naming a time to have a thing done by, the most exact first: the first that matches
    /// is the one kept. `NSRegularExpression` for the reason `MeetingNotesCheck.pattern` gives.
    private static let patterns: [NSRegularExpression] = [
        // "by Thursday", "before Friday", "on Monday", "next Tuesday"
        #"\b(by|before|until|on|this|next)\s+(monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b"#,
        // "sebelum hari Jumat", "paling lambat Kamis", "hari Senin"
        #"\b(sebelum|paling lambat|sampai)\s+(hari\s+)?(senin|selasa|rabu|kamis|jumat|sabtu|minggu)\b"#,
        #"\bhari\s+(senin|selasa|rabu|kamis|jumat|sabtu|minggu)\b"#,
        #"\b(by\s+|before\s+)?(tomorrow|tonight|today)\b"#,
        #"\b(besok|lusa|hari ini|nanti malam)\b"#,
        #"\b(by\s+|before\s+)?(the\s+)?end of (the\s+|this\s+|next\s+)?(day|week|month|year)\b"#,
        #"\b(this|next)\s+(week|month)\b"#,
        #"\b(akhir|awal)\s+(minggu|bulan|tahun)(\s+(ini|depan))?\b"#,
        #"\b(minggu|bulan)\s+(ini|depan)\b"#,
        #"\bafter\s+(this|the|today's|today’s)\s+(call|meeting|session)\b"#,
        #"\b(setelah|habis)\s+(rapat|meeting)(\s+ini)?\b"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    /// The time named in `sentence` to have something done by, in the words used, or `nil`.
    public static func said(in sentence: String) -> String? {
        let whole = NSRange(sentence.startIndex..., in: sentence)
        for pattern in patterns {
            guard let match = pattern.firstMatch(in: sentence, range: whole), let range = Range(match.range, in: sentence) else { continue }
            return sentence[range].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        return nil
    }

    /// The calendar day `said` means for a meeting held on `meetingDate`, where it means one.
    ///
    /// A weekday is the next one after the day of the meeting: "by Thursday", said on a Thursday,
    /// is a week away. "Next Friday" is left as said — people mean both the coming Friday and the
    /// one after — and so is anything that names a span rather than a day ("this week").
    public static func date(for said: String, meetingDate: Date, timeZone: TimeZone = .current) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = calendar.startOfDay(for: meetingDate)
        let words = said.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let phrase = words.joined(separator: " ")
        if phrase.hasSuffix("tomorrow") || phrase == "besok" { return calendar.date(byAdding: .day, value: 1, to: day) }
        if phrase == "lusa" { return calendar.date(byAdding: .day, value: 2, to: day) }
        if phrase.hasSuffix("today") || phrase.hasSuffix("tonight") || phrase == "hari ini" || phrase == "nanti malam" { return day }
        guard let last = words.last, let weekday = weekdays[last], words.first != "next", words.first != "this" else { return nil }
        // "minggu" is Sunday only as "hari Minggu"; "minggu ini" never reaches here.
        if last == "minggu", !words.contains("hari") { return nil }
        let today = calendar.component(.weekday, from: day)
        let ahead = (weekday - today + 7) % 7
        return calendar.date(byAdding: .day, value: ahead == 0 ? 7 : ahead, to: day)
    }

    /// What the board writes after the owner: "due Thu 4 Dec" when the words name a day, "before
    /// Thu 4 Dec" when they said before, and the words themselves when they name no day ("due this
    /// week"). `nil` for an empty phrase.
    public static func label(for said: String, meetingDate: Date, timeZone: TimeZone = .current) -> String? {
        let phrase = said.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty else { return nil }
        let lower = phrase.lowercased()
        if let date = date(for: phrase, meetingDate: meetingDate, timeZone: timeZone) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = "EEE d MMM"
            let before = lower.hasPrefix("before ") || lower.hasPrefix("sebelum ")
            return (before ? "before " : "due ") + formatter.string(from: date)
        }
        // "by the end of the week" → "due end of the week"; "after the call" stays as it is.
        if lower.hasPrefix("after ") || lower.hasPrefix("before ") || lower.hasPrefix("setelah ") || lower.hasPrefix("habis ")
            || lower.hasPrefix("sebelum ") {
            return phrase
        }
        var rest = phrase
        for lead in ["by ", "on ", "until ", "the "] where rest.lowercased().hasPrefix(lead) { rest = String(rest.dropFirst(lead.count)) }
        return "due " + rest
    }
}
