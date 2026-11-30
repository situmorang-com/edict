import Foundation

/// A key combination Edict registers system-wide for one discrete action.
///
/// A fixed list rather than a recorder, for the reason `RefineChord` is one: every chord here was
/// checked against a real machine before it was offered, and a free-form recorder would let the
/// user bind `⌘V`. Each case carries Control and Option, so none of them types a character on any
/// layout and none is a system-wide Apple shortcut.
///
/// **Checked on the author's Mac** with its shortcut inspector (RECON, "Global shortcuts"): all
/// eight were free. The three obvious alternatives were not, which is why they are absent —
/// `⌃⇧V` and `⌃⇧L` belong to an Alfred workflow, and `⌃⌘V`, `⌃⌘L` and `⌃⌘M` are menu items in
/// PowerPoint, Safari and WhatsApp that a global hot key would hide.
///
/// The key codes are virtual key codes for the physical key, as Carbon's hot-key API wants them —
/// the action follows the key's position, not the letter printed on it. On a Dvorak layout `⌃⌥V`
/// is still the key labelled V on a QWERTY board; the settings pane says so.
public enum GlobalChord: String, Codable, CaseIterable, Sendable, Identifiable {
    case controlOptionV
    case controlOptionCommandV
    case controlOptionP
    case controlOptionL
    case controlOptionCommandL
    case controlOptionR
    case controlOptionM
    case controlOptionCommandM

    public var id: String { rawValue }

    /// Carbon modifier bits (`cmdKey`, `shiftKey`, `optionKey`, `controlKey`), written out so the
    /// data layer does not import Carbon.
    public enum Modifier {
        public static let command: UInt32 = 1 << 8
        public static let shift: UInt32 = 1 << 9
        public static let option: UInt32 = 1 << 11
        public static let control: UInt32 = 1 << 12
    }

    /// `kVK_ANSI_V` 9, `kVK_ANSI_P` 35, `kVK_ANSI_L` 37, `kVK_ANSI_R` 15, `kVK_ANSI_M` 46.
    public var keyCode: UInt32 {
        switch self {
        case .controlOptionV, .controlOptionCommandV: 9
        case .controlOptionP: 35
        case .controlOptionL, .controlOptionCommandL: 37
        case .controlOptionR: 15
        case .controlOptionM, .controlOptionCommandM: 46
        }
    }

    public var carbonModifiers: UInt32 {
        switch self {
        case .controlOptionV, .controlOptionP, .controlOptionL, .controlOptionR, .controlOptionM:
            Modifier.control | Modifier.option
        case .controlOptionCommandV, .controlOptionCommandL, .controlOptionCommandM:
            Modifier.control | Modifier.option | Modifier.command
        }
    }

    public var glyphs: String {
        switch self {
        case .controlOptionV: "⌃⌥V"
        case .controlOptionCommandV: "⌃⌥⌘V"
        case .controlOptionP: "⌃⌥P"
        case .controlOptionL: "⌃⌥L"
        case .controlOptionCommandL: "⌃⌥⌘L"
        case .controlOptionR: "⌃⌥R"
        case .controlOptionM: "⌃⌥M"
        case .controlOptionCommandM: "⌃⌥⌘M"
        }
    }

    /// The chords offered for pasting the last transcript again.
    public static let pasteChoices: [GlobalChord] = [.controlOptionV, .controlOptionCommandV, .controlOptionP]
    /// The chords offered for re-reading the last dictation in the other language.
    public static let redoChoices: [GlobalChord] = [.controlOptionL, .controlOptionCommandL, .controlOptionR]
    /// The chords offered for starting and stopping a meeting recording.
    public static let meetingChoices: [GlobalChord] = [.controlOptionM, .controlOptionCommandM]
}

/// What Edict does to everything else that is playing while it records.
///
/// Lower or mute only, through Core Audio's public volume on the default output. Pausing the
/// player — what FluidVoice does — needs the private MediaRemote framework, and Edict links
/// nothing private.
public enum QuietAudioMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case off
    case lower
    case mute

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .off: "Leave it"
        case .lower: "Lower it"
        case .mute: "Mute it"
        }
    }
}

/// Which of the two dictation languages an app starts in.
///
/// The language modifier then means "the other one" in that app, so the rule a bilingual user
/// already knows — hold ⇧ to switch — does not change, only what it switches from.
public enum AppLanguage: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Whatever the dictation language is. The same as having no entry.
    case primary
    /// The second language, without holding the modifier.
    case secondary

    public var id: String { rawValue }
}
