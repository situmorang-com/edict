import Foundation

// MARK: - MeetingMinutes

/// The words and the header facts the notes are laid out with, so the board, the read-out and the
/// Markdown file say the same thing in the same order.
///
/// The order and what each section may hold are the minutes standard in `skills/meeting-minutes`:
/// summary, decisions, action items, open questions, then the discussion they came out of. A section with nothing
/// in it still appears and says so.
public enum MeetingMinutes {

    public static let summary = "Summary"
    public static let decisions = "Decisions"
    public static let actionItems = "Action items"
    public static let openQuestions = "Open questions"
    public static let discussed = "Discussed"

    /// What an empty section says. "Recorded", not "made": the notes can only vouch for what they
    /// heard, and on a call where one side is missing that is half of it.
    public static func none(finished: Bool) -> String {
        finished ? "None recorded." : "None so far."
    }

    /// Who was there, as far as anybody has said: the voices the user has named, the user first.
    /// Empty until a voice is named — an unnamed voice is not listed or counted, because the
    /// after-call pass has been measured splitting one person into four (RECON).
    public static func present(_ record: MeetingRecord) -> [String] {
        let names = record.speakerNames ?? [:]
        let voices = MeetingVoices.voices(in: record.bestLines)
        var mine: [String] = []
        var others: [String] = []
        for voice in voices {
            guard let name = names[voice.letter]?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { continue }
            if voice.isMine { if !mine.contains(name) { mine.append(name) } } else if !others.contains(name) { others.append(name) }
        }
        guard !mine.isEmpty || !others.isEmpty else { return [] }
        return (mine.isEmpty && record.lines.contains { $0.speaker == .me } ? [MeetingSpeaker.me.label] : mine) + others
    }

    /// What the notes were written from, for the line under the header.
    public static func basis(_ record: MeetingRecord) -> String? {
        switch record.notes?.stage {
        case .accurate: "Notes written on this Mac from the after-call transcript."
        case .closed, .live: "Notes written on this Mac from the live transcript."
        case nil: nil
        }
    }
}
