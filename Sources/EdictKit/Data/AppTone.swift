import Foundation

/// How a dictation is cleaned up for the app it lands in.
///
/// Wispr Flow describes this as context awareness: email comes out polished, chat comes out casual.
/// In Edict it is a choice per app, seeded with sensible defaults and always the user's to change,
/// and it only matters when `Settings.refineBeforeInsert` is on — with refinement off, nothing is
/// rewritten and the tone has nothing to act on.
///
/// **In Indonesian, tone is register, never translation.** Formal means "saya" and "Anda" where the
/// speaker said "aku" and "kamu"; casual keeps "gue", "gak" and the particles. The refiner's rule
/// against translating holds in every tone.
public enum AppTone: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Today's clean-up: punctuation and filler, the speaker's own register kept.
    case neutral
    /// Professional register, as in a business email.
    case formal
    /// Conversational register, as in a chat message.
    case casual
    /// No clean-up at all, even with refinement on — for terminals and code editors, where a
    /// rewritten word is a broken command.
    case verbatim

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .neutral: "Neutral"
        case .formal: "Formal"
        case .casual: "Casual"
        case .verbatim: "Verbatim"
        }
    }

    /// Apps whose tone is set until the user says otherwise. Terminals share `InjectSeed`'s list, so a
    /// terminal that already gets its newlines collapsed also never gets its words rewritten.
    static let seeds: [String: AppTone] = {
        var map: [String: AppTone] = [
            "com.apple.mail": .formal,
            "com.microsoft.Outlook": .formal,
            "com.apple.MobileSMS": .casual,
            "net.whatsapp.WhatsApp": .casual,
            "com.tinyspeck.slackmacgap": .casual,
            "ru.keepcoder.Telegram": .casual,
            "com.hnc.Discord": .casual,
            "com.apple.dt.Xcode": .verbatim,
            "com.microsoft.VSCode": .verbatim,
        ]
        for terminal in InjectSeed.terminalBundles { map[terminal] = .verbatim }
        return map
    }()
}
