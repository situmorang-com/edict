import Foundation
import Observation

/// The push-to-talk key. Right Option is the default for a measured reason, not taste:
/// RECON §8 found this machine's Karabiner profile already claims `right_command`, `caps_lock` and
/// `fn`, that Siri holds a `.defaultTap` on `flagsChanged` ahead of us for `fn`, and that
/// `right_option` / `right_control` appear zero times in the active profile — but the only attached
/// keyboard (the internal one) has no Right Control key.
public enum HotkeyChoice: String, Codable, CaseIterable, Sendable, Identifiable {
    case rightOption, rightCommand, rightControl, fn, f13

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .rightOption: "Right Option (⌥)"
        case .rightCommand: "Right Command (⌘)"
        case .rightControl: "Right Control (⌃)"
        case .fn: "Fn / Globe (🌐)"
        case .f13: "F13"
        }
    }

    public var glyph: String {
        switch self {
        case .rightOption: "⌥"
        case .rightCommand: "⌘"
        case .rightControl: "⌃"
        case .fn: "🌐"
        case .f13: "F13"
        }
    }
}

/// A bare modifier that can be held *alongside* the push-to-talk key to change something about the
/// utterance. Edict uses exactly one of these, for the secondary dictation locale.
///
/// Deliberately locale-agnostic: `HotkeyMonitor` reports "this modifier was held" and nothing more,
/// and the mapping from that boolean to a language lives in `DictationController`. The bit masks and
/// keycodes are in `HotkeyMonitor.swift` next to the rest of the device-bit knowledge.
///
/// Why a modifier at all, rather than a second hotkey: RECON §8 found that the only keys this
/// machine's active Karabiner profile leaves alone are `right_option` and `right_control`, and the
/// only attached keyboard has no Right Control key — so there is no second key to give out. Shift
/// appears in the profile only as a *combination condition*, never as a `from` key, so it is not
/// swallowed by the remapper and its state is readable.
public enum HotkeyModifier: String, Codable, CaseIterable, Sendable, Identifiable {
    case shift, control, command, option

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .shift: "Shift (⇧)"
        case .control: "Control (⌃)"
        case .command: "Command (⌘)"
        case .option: "Option (⌥)"
        }
    }

    public var glyph: String {
        switch self {
        case .shift: "⇧"
        case .control: "⌃"
        case .command: "⌘"
        case .option: "⌥"
        }
    }
}

/// User preferences, persisted to `UserDefaults.standard` under the `edict.` prefix.
///
/// **"Open at login" is deliberately not here.** It used to be, as a `Bool` that nothing read: the
/// switch wrote a preference and no `SMAppService` call existed anywhere in the app, so the control
/// silently lied. The fix is not a better-behaved preference — it is having no preference at all.
/// `SMAppService.mainApp.status` is the only truth about whether macOS will launch Edict, it survives
/// reinstalls and it can be changed behind Edict's back in System Settings, so a mirror of it in
/// `UserDefaults` could only ever go stale. See `LoginItem` in `AppModel.swift`.
///
/// Every property writes through on `didSet`. That is deliberately eager: settings changes are rare,
/// human-paced events, and a lost preference after a crash is far more annoying than the write cost.
@MainActor @Observable
public final class Settings {
    public static let shared = Settings()

    // MARK: Defaults

    public enum Default {
        public static let hotkey = HotkeyChoice.rightOption
        /// RECON §7: never derive this from `Locale.current`. This machine's locale is `en_ID`, which
        /// resolves to the `en-IN` acoustic model — silently the wrong one. Always start from `en-US`.
        public static let localeIdentifier = "en-US"
        /// On by default. The user of this build is Indonesian, works bilingually, and the locale is
        /// fixed per utterance by the framework — `DictationTranscriber` takes one `Locale` and there
        /// is no multilingual model that covers Indonesian (`mul_IN` exists on `SpeechTranscriber`
        /// only, which does not support `id-ID` at all). Automatic detection is therefore impossible,
        /// and switching languages in Settings before every sentence is not a workflow.
        public static let secondaryLocaleEnabled = true
        public static let secondaryLocaleIdentifier = "id-ID"
        /// RECON §8: `right_option` survives Karabiner's DriverKit virtual keyboard with its device
        /// bit intact, and Shift is referenced in the active profile only as a combination condition,
        /// so it is neither remapped nor swallowed.
        public static let secondaryLocaleModifier = HotkeyModifier.shift
        public static let pushToTalk = true
        public static let autoInject = true
        public static let showHUD = true
        public static let playSounds = false
        public static let biasingEnabled = true
        /// RECON §5: cost is ~65 ms + ~1.5 ms/term at analyzer init and hit rate measurably *degrades*
        /// with list length (a 9-term list fixed terms a 200-term list did not). Hard cap, not advice.
        public static let biasingLimit = 50
        public static let correctionsEnabled = true
        public static let termCaseNormalisation = true
        /// RECON §22: pre-warming costs only 14–27 ms of captured speech but keeps the orange mic
        /// indicator lit for the whole session, which for a dictation tool reads as "always listening".
        public static let prewarmMicrophone = false
        /// Use `SpeechTranscriber` for file imports where it covers the locale. On by default
        /// because it is measurably better at the job — 4.2 % word error against 10.1 % and 66x
        /// realtime against 15x on the same 377 s file. See `SpeechEngine.build`.
        public static let importUsesGeneralModel = true
        /// **On**, and a no-op on any Mac without the `transcribe-meeting` tool installed.
        ///
        /// It trades speed for the recordings Apple's models cannot read at all (CONTRACTS
        /// amendment 37). Measured by the tool's author on a 2 h 19 min mixed Indonesian/English
        /// meeting, far-field: about 42 minutes, against under 3 for the model above. On by default
        /// because the user of this build asked for file imports to work this way; off returns every
        /// import to Apple's models.
        public static let importUsesMeetingMethod = true
        /// **Off**, and it stays off unless the user asks for it.
        ///
        /// Measured cost: **4.3–5.1x the wall clock** of a single pass (0.29 s → 1.25 s on a
        /// 17-second clip, 4.34 s → 22.31 s on a 377-second one — the per-utterance finalize latency
        /// is paid once per section per language, not once per file), plus the whole decoded file
        /// held in memory at 32 KB per second of audio, about 128 MB for a 70-minute meeting.
        ///
        /// Measured benefit: on clean bilingual audio it is large — 41.5 % word error down to 7.3 %
        /// on the 17-second four-turn fixture. On the real 70-minute far-field meeting this project
        /// was diagnosed against it is nil: the Indonesian model produced 18 words in 300 s where the
        /// English model produced 61, and choosing between two transcripts neither of which contains
        /// the speech is not a fix. On by default would present it as one.
        public static let importDualPass = false
        /// **Off**, because it changes what kind of tool Edict is.
        ///
        /// Measured on this machine: clean-up costs 1.0 s warm and 2.9 s cold, *added to every
        /// dictation* between the last word and the text appearing. Dictation's own end-to-end tail
        /// is 0.15–0.53 s, so this is not a percentage — it is several times the whole wait, on a
        /// key the user holds down expecting the text to be there when they let go. A user who
        /// wants that trade can have it; a user who never opens Settings must not be given it.
        public static let refineBeforeInsert = false
        /// **On.** Everything else that costs the user something is off by default; this is the
        /// feature they asked for by name, and a gesture nobody is told about is a gesture nobody
        /// uses. The chord is printed in Settings for the same reason.
        ///
        /// It costs one thing when unused, and it is worth naming: the trigger's consuming tap is
        /// alive whenever the monitor is (RECON amendment 50), so a keyDown-only callback runs in
        /// front of every keystroke and passes all but one shape straight through. The
        /// digit-suppressing tap still exists only while the popup is on screen.
        public static let refineSelectionEnabled = true
        /// `fn + /`, or `⌃⌘/` on a keyboard that hides `fn`. Named by `RefineChord` itself so the
        /// value and the measurements behind it (which slash chords type a character; `fn` invisible
        /// on non-Apple keyboards; no collision with Karabiner or Alfred) stay in one file.
        public static let refineSelectionChord = RefineChord.default
        /// **On.** It costs nothing anyone can notice — a handful of Accessibility reads in the twenty
        /// seconds after an insertion — and it stores only counts, never text. See `EditWatcher`.
        public static let measureEditRate = true
        /// **On.** It adds one key to a popup the user already opened on purpose, and does nothing
        /// until that key is pressed.
        public static let spokenCommandsEnabled = true
        public static let historyLimit = 5000

        // ── Added with the comparison work (docs/COMPARISON-dictation-apps.md) ──────────────────
        // Each of these is a switch because none has been through the measured edit rate yet. The
        // ones that are on add a capability or replace a guess with evidence; the ones that are
        // off press a key for the user, change system state, or read more than the field in focus.

        /// **On.** Adds a missing space and lowers a capital when a dictation continues a sentence
        /// already in the field. Changes nothing where the field cannot be read. See `CaretFit`.
        public static let fitToCaret = true
        /// **On.** Puts the user's clipboard back when the target app has read the dictation rather
        /// than 400 ms later, and stops calling it a paste when nothing read it. See `PasteReceipt`.
        public static let restoreClipboardOnRead = true
        /// **On.** Tap the dictation key twice to keep recording without holding it.
        public static let doubleTapLock = true
        /// **On.** Escape discards a recording in progress, from any app, and is swallowed only
        /// while one is open.
        public static let escapeCancels = true
        public static let pasteLastEnabled = true
        public static let pasteLastChord = GlobalChord.controlOptionV
        /// **On.** Keeps the samples of the last dictation in memory — never on disk — so it can be
        /// read again in the other language.
        public static let redoEnabled = true
        public static let redoChord = GlobalChord.controlOptionL
        /// **On.** Says so in the HUD when the microphone has delivered nothing but silence.
        public static let warnWhenMicSilent = true
        /// **Off.** Changes the volume of the whole Mac for the length of a recording.
        public static let quietOtherAudio = QuietAudioMode.off
        /// **On.** With the lid shut the built-in microphone is under it; skip it when something
        /// else is on the priority list.
        public static let skipBuiltInMicWhenLidClosed = true
        /// **Off.** A wrong Return sends a message.
        public static let sendPhraseEnabled = false
        public static let sendPhrases = ["send it", "kirim sekarang"]
        /// **On.** Offers a dictionary rule when the user replaces a word the engine was unsure of.
        /// Nothing is stored unless the offer is accepted.
        public static let suggestRulesFromEdits = true
        /// **Off.** Reads the names on screen in the focused window to bias the engine for one
        /// utterance. Off because it reads more than the field in focus.
        public static let screenBiasing = false
        /// **Off.** Reads each pause-separated stretch of a dictation in both languages and keeps
        /// the better one. Costs several times the usual wait after the key comes up.
        public static let mixedLanguageDictation = false
        /// **On.** After a Whisper import, re-read the stretches the tool marks as probably the
        /// second language, in that language.
        public static let importRereadsSecondLanguage = true
        /// **On.** Watch for a call starting in Zoom, Teams, Webex, WhatsApp or a browser meeting
        /// tab and *offer* to record it. Nothing is ever recorded without the user's click.
        public static let meetingDetection = true
        public static let meetingChord = GlobalChord.controlOptionM
        /// Which of the two dictation languages a meeting is transcribed in.
        public static let meetingLanguage = AppLanguage.primary
        /// **On.** After a meeting, run `transcribe-meeting` over the recording when it is installed.
        public static let meetingAccuratePass = true
        /// **On.** The spoken marks the engine was measured leaving as words: Indonesian "buka kutip" and "tutup kutip". See `SpokenMarks`.
        public static let extraSpokenMarks = true
        /// **Off.** "Literal comma" types the word "comma". Off because a clause that really ends in the word "literal" would be rewritten too. See `SpokenMarks`.
        public static let literalEscape = false
        /// **On.** Leave "uh", "um" and "hmm" out of meeting lines and imported transcripts. Never applied to a dictation: the dictation engine was measured emitting none. See `FillerFilter`.
        public static let removeFillers = true
    }

    /// The hard ceiling on contextual strings handed to the analyzer. See `Default.biasingLimit`.
    public static let biasingLimitRange = 0...50
    public static let historyLimitRange = 10...100_000

    // MARK: Stored preferences

    public var hotkey: HotkeyChoice {
        didSet { write(hotkey.rawValue, .hotkey) }
    }

    public var localeIdentifier: String {
        didSet { write(localeIdentifier, .localeIdentifier) }
    }

    /// Hold the push-to-talk key *plus* `secondaryLocaleModifier` to dictate one utterance in
    /// `secondaryLocaleIdentifier` instead of `localeIdentifier`.
    ///
    /// A per-utterance modifier rather than a mode or a menu-bar toggle, and that is the whole design:
    /// a mode means discovering you dictated an entire paragraph in the wrong language. The modifier
    /// decides one utterance at a time, so the user cannot drift.
    public var secondaryLocaleEnabled: Bool {
        didSet { write(secondaryLocaleEnabled, .secondaryLocaleEnabled) }
    }

    /// The language of an utterance dictated with the modifier held. Validated against the framework's
    /// own list at launch — see `reconcileSecondaryLocale(supportedIdentifiers:)`.
    public var secondaryLocaleIdentifier: String {
        didSet { write(secondaryLocaleIdentifier, .secondaryLocaleIdentifier) }
    }

    public var secondaryLocaleModifier: HotkeyModifier {
        didSet { write(secondaryLocaleModifier.rawValue, .secondaryLocaleModifier) }
    }

    /// Hold-to-talk (release ends the utterance) vs press-once-to-start / press-again-to-stop.
    public var pushToTalk: Bool {
        didSet { write(pushToTalk, .pushToTalk) }
    }

    public var autoInject: Bool {
        didSet { write(autoInject, .autoInject) }
    }

    public var showHUD: Bool {
        didSet { write(showHUD, .showHUD) }
    }

    public var playSounds: Bool {
        didSet { write(playSounds, .playSounds) }
    }

    /// Feed dictionary terms to the engine as contextual strings (RECON §1: works on
    /// `DictationTranscriber`, a measured no-op on `SpeechTranscriber`).
    public var biasingEnabled: Bool {
        didSet { write(biasingEnabled, .biasingEnabled) }
    }

    /// Number of contextual strings sent to the analyzer. Clamped to `Settings.biasingLimitRange`
    /// on the way in — see `Default.biasingLimit` for why 50 is a ceiling and not a suggestion.
    public var biasingLimit: Int {
        didSet {
            // Assigning inside the observer does NOT re-enter it (Swift does not recurse into
            // willSet/didSet), so this converges in one step and the write below sees the clamped value.
            let clamped = Self.biasingLimitRange.clamped(to: biasingLimit)
            if clamped != biasingLimit { biasingLimit = clamped }
            write(biasingLimit, .biasingLimit)
        }
    }

    /// Run the guaranteed find-and-replace pass after transcription. This is layer 2 of the two-layer
    /// dictionary; RECON §5 is explicit that layer 1 (biasing) alone is not reliable.
    public var correctionsEnabled: Bool {
        didSet { write(correctionsEnabled, .correctionsEnabled) }
    }

    /// A `.term` entry also normalises the casing of that word in the output.
    public var termCaseNormalisation: Bool {
        didSet { write(termCaseNormalisation, .termCaseNormalisation) }
    }

    public var prewarmMicrophone: Bool {
        didSet { write(prewarmMicrophone, .prewarmMicrophone) }
    }

    /// Transcribe imported files with `SpeechTranscriber` rather than `DictationTranscriber`.
    ///
    /// The trade is real in both directions, which is why it is a switch and not a constant: the
    /// general model is far more accurate and much faster on a whole file, but contextual-string
    /// biasing is a measured no-op on it (RECON §1), so layer 1 of the dictionary does nothing for
    /// an import that uses it. Off puts imports on the same model as live dictation, biasing and
    /// all. Either way the correction pass still runs, and either way a locale the general model
    /// does not cover — Indonesian — falls back automatically.
    public var importUsesGeneralModel: Bool {
        didSet { write(importUsesGeneralModel, .importUsesGeneralModel) }
    }

    /// Hand imported files to the Whisper two-reader method when its tool is installed.
    ///
    /// When it runs it replaces both Apple routes — the general model and the dual pass — for that
    /// file. Live dictation is untouched: it stays on `DictationTranscriber`, which answers in
    /// milliseconds where this takes minutes. See `MeetingMethod.swift`.
    public var importUsesMeetingMethod: Bool {
        didSet { write(importUsesMeetingMethod, .importUsesMeetingMethod) }
    }

    /// Transcribe each section of an imported file in **both** configured languages and keep whichever
    /// transcript reads more like the language that produced it.
    ///
    /// This is a heuristic over two finished transcripts, not language detection. Apple's speech
    /// framework has no language identification at all: a `DictationTranscriber` is constructed for
    /// one `Locale` and will transcribe anything you feed it in that language, confidently and
    /// wrongly. So Edict transcribes twice and `LanguageScorer` reads the two results for function
    /// words and affixes. Where the margin is not decisive the primary language wins by default,
    /// which is the cheaper of the two mistakes.
    ///
    /// Only has any effect when `effectiveSecondaryLocaleIdentifier` is non-nil — there is nothing
    /// to compare against otherwise. See `Default.importDualPass` for the costs.
    public var importDualPass: Bool {
        didSet { write(importDualPass, .importDualPass) }
    }

    /// True when an import should actually run two passes: the switch is on *and* there is a second
    /// language configured to run the second pass in.
    public var dualPassIsActive: Bool {
        importDualPass && effectiveSecondaryLocaleIdentifier != nil
    }

    /// Clean up a dictation with the on-device language model before it reaches the cursor.
    ///
    /// The whole cost of this switch is latency, and it is a cost the user pays on *every* dictation
    /// rather than when they ask: measured 1.0 s warm and 2.9 s cold on top of a 0.15–0.53 s tail.
    /// That is why it is off by default and why the settings copy quotes the numbers instead of
    /// describing the feature. Refinement runs entirely on this Mac either way — the same
    /// `TextRefiner` the history pane uses, so nothing new leaves the machine.
    ///
    /// A refinement that fails or is declined never costs the dictation: what was said is inserted
    /// unchanged and `Transcript.refinement.failure` records why. See `DictationController.complete`.
    public var refineBeforeInsert: Bool {
        didSet { write(refineBeforeInsert, .refineBeforeInsert) }
    }

    /// Whether the chord opens the refine popup over a selection in another app.
    ///
    /// Read on every gesture rather than at start-up, so turning it off takes effect on the next
    /// press without a restart — and so an off switch cannot leave a chord armed.
    public var refineSelectionEnabled: Bool {
        didSet { write(refineSelectionEnabled, .refineSelectionEnabled) }
    }

    /// Which chord opens it. `HotkeyMonitor` watches this the same way it watches ``hotkey``, so
    /// writing it *is* the rebind; there is no Apply key.
    public var refineSelectionChord: RefineChord {
        didSet { write(refineSelectionChord.rawValue, .refineSelectionChord) }
    }

    /// The chord actually in force, or `nil` when the feature is off or the stored chord cannot be
    /// expressed with the current dictation key.
    ///
    /// The refusal case is not defensive: `fn` cannot qualify `fn`. Resolving it here — rather than
    /// in the monitor or in the view — means the picker, the status line and the event tap all get
    /// the same answer, and a user who changes the dictation key to Globe silently keeps a working
    /// popup instead of an armed chord that can never fire.
    public var effectiveRefineChord: RefineChord? {
        guard refineSelectionEnabled else { return nil }
        guard refineSelectionChord.refusal(dictationKey: hotkey) == nil else { return nil }
        return refineSelectionChord
    }

    /// After each insertion, watch the field briefly to learn whether the dictation was sent as
    /// inserted or edited first. Only the verdict and a count of changed words are kept.
    public var measureEditRate: Bool {
        didSet { write(measureEditRate, .measureEditRate) }
    }

    /// Offer key 4, SAY, in the refine popup: hold the dictation key and say what to do with the
    /// selected text.
    public var spokenCommandsEnabled: Bool {
        didSet { write(spokenCommandsEnabled, .spokenCommandsEnabled) }
    }

    /// The tones the user has chosen, one per bundle id. Seeds are not stored here: an app with no
    /// entry falls back to `AppTone.seeds`, then neutral. An explicit choice — even one equal to the
    /// seed — always wins, so a later change to the seed list never moves an app the user has set.
    public var appToneChoices: [String: AppTone] {
        didSet { write(appToneChoices.mapValues(\.rawValue), .appTones) }
    }

    /// The tone for the app a dictation lands in.
    public func tone(for bundleID: String?) -> AppTone {
        guard let bundleID else { return .neutral }
        return appToneChoices[bundleID] ?? AppTone.seeds[bundleID] ?? .neutral
    }

    // MARK: Comparison work

    /// Fit each dictation to the text before the caret: a leading space, and a lowercase first
    /// letter mid-sentence. See `CaretFit`.
    public var fitToCaret: Bool {
        didSet { write(fitToCaret, .fitToCaret) }
    }

    /// Restore the clipboard when the target has read the paste rather than on a timer.
    public var restoreClipboardOnRead: Bool {
        didSet { write(restoreClipboardOnRead, .restoreClipboardOnRead) }
    }

    /// Two quick taps of the dictation key lock recording on; one more press stops it. Only
    /// meaningful in hold-to-talk mode — press-to-toggle already stays on.
    public var doubleTapLock: Bool {
        didSet { write(doubleTapLock, .doubleTapLock) }
    }

    /// True when the monitor should watch for the double tap.
    public var effectiveDoubleTapLock: Bool { doubleTapLock && pushToTalk }

    /// Escape discards a recording in progress.
    public var escapeCancels: Bool {
        didSet { write(escapeCancels, .escapeCancels) }
    }

    public var pasteLastEnabled: Bool {
        didSet { write(pasteLastEnabled, .pasteLastEnabled) }
    }

    public var pasteLastChord: GlobalChord {
        didSet { write(pasteLastChord.rawValue, .pasteLastChord) }
    }

    /// Keep the last dictation's samples in memory so it can be re-read in the other language.
    public var redoEnabled: Bool {
        didSet { write(redoEnabled, .redoEnabled) }
    }

    public var redoChord: GlobalChord {
        didSet { write(redoChord.rawValue, .redoChord) }
    }

    public var warnWhenMicSilent: Bool {
        didSet { write(warnWhenMicSilent, .warnWhenMicSilent) }
    }

    public var quietOtherAudio: QuietAudioMode {
        didSet { write(quietOtherAudio.rawValue, .quietOtherAudio) }
    }

    /// Input devices in the order Edict should prefer them, by Core Audio UID. Empty means "use
    /// whatever the system default is", which is what Edict always did.
    public var microphonePriority: [String] {
        didSet { write(microphonePriority, .microphonePriority) }
    }

    public var skipBuiltInMicWhenLidClosed: Bool {
        didSet { write(skipBuiltInMicWhenLidClosed, .skipBuiltInMicWhenLidClosed) }
    }

    /// Which language each app starts in. No entry means the dictation language.
    public var appLanguageChoices: [String: AppLanguage] {
        didSet { write(appLanguageChoices.mapValues(\.rawValue), .appLanguages) }
    }

    /// The language an app starts in. `.primary` for an app with no entry.
    public func language(for bundleID: String?) -> AppLanguage {
        guard let bundleID else { return .primary }
        return appLanguageChoices[bundleID] ?? .primary
    }

    /// Apps where Return is pressed after every dictation. Opt-in per app; there are no seeds.
    public var appAutoSend: Set<String> {
        didSet { write(appAutoSend.sorted(), .appAutoSend) }
    }

    /// Ending a dictation with one of `sendPhrases` presses Return instead of typing the phrase.
    public var sendPhraseEnabled: Bool {
        didSet { write(sendPhraseEnabled, .sendPhraseEnabled) }
    }

    public var sendPhrases: [String] {
        didSet { write(sendPhrases, .sendPhrases) }
    }

    public var suggestRulesFromEdits: Bool {
        didSet { write(suggestRulesFromEdits, .suggestRulesFromEdits) }
    }

    public var screenBiasing: Bool {
        didSet { write(screenBiasing, .screenBiasing) }
    }

    public var mixedLanguageDictation: Bool {
        didSet { write(mixedLanguageDictation, .mixedLanguageDictation) }
    }

    public var importRereadsSecondLanguage: Bool {
        didSet { write(importRereadsSecondLanguage, .importRereadsSecondLanguage) }
    }

    /// A folder Edict watches for new recordings to transcribe, or `nil`. A path, not a bookmark:
    /// the app is not sandboxed.
    public var watchFolderPath: String? {
        didSet {
            if let watchFolderPath { write(watchFolderPath, .watchFolderPath) } else { remove(.watchFolderPath) }
        }
    }

    /// Files that arrived in the watch folder up to this moment are not transcribed: they were
    /// there when the watch began, or were queued in an earlier run. Set when the folder is chosen
    /// and moved forward as files are queued.
    public var watchFolderSince: Date {
        didSet { write(watchFolderSince.timeIntervalSinceReferenceDate, .watchFolderSince) }
    }

    /// Choose the folder to watch, or `nil` to stop. Files already in it are left alone.
    public func setWatchFolder(_ url: URL?, now: Date = Date()) {
        if let url {
            watchFolderSince = now
            watchFolderPath = url.path
        } else {
            watchFolderPath = nil
        }
    }

    // MARK: Meetings

    public var meetingDetection: Bool {
        didSet { write(meetingDetection, .meetingDetection) }
    }

    /// Apps the user said never to ask about ("Don't ask for Zoom").
    public var meetingIgnoredApps: Set<MeetingApp> {
        didSet { write(meetingIgnoredApps.map(\.rawValue).sorted(), .meetingIgnoredApps) }
    }

    public var meetingChord: GlobalChord {
        didSet { write(meetingChord.rawValue, .meetingChord) }
    }

    public var meetingLanguage: AppLanguage {
        didSet { write(meetingLanguage.rawValue, .meetingLanguage) }
    }

    /// The locale a meeting is transcribed in: the second language only when one is in force.
    public var meetingLocaleIdentifier: String {
        meetingLanguage == .secondary ? (effectiveSecondaryLocaleIdentifier ?? localeIdentifier) : localeIdentifier
    }

    public var meetingAccuratePass: Bool {
        didSet { write(meetingAccuratePass, .meetingAccuratePass) }
    }

    /// Whether hesitation sounds are left out of meeting lines and imported transcripts. See `FillerFilter`.
    public var removeFillers: Bool {
        didSet { write(removeFillers, .removeFillers) }
    }

    /// Whether saying "literal" before a punctuation mark's name types the name. See `SpokenMarks`.
    public var literalEscape: Bool {
        didSet { write(literalEscape, .literalEscape) }
    }

    /// Whether the spoken marks the engine leaves as words are turned into marks. See `SpokenMarks`.
    public var extraSpokenMarks: Bool {
        didSet { write(extraSpokenMarks, .extraSpokenMarks) }
    }

    public var historyLimit: Int {
        didSet {
            let clamped = Self.historyLimitRange.clamped(to: historyLimit)
            if clamped != historyLimit { historyLimit = clamped }
            write(historyLimit, .historyLimit)
        }
    }

    // MARK: Lifecycle

    /// `defaults` is injectable so tests can use a throwaway suite instead of the user's real prefs.
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        // Read straight from `defaults` here — the property observers are not active during `init`,
        // so this cannot accidentally write the defaults back out on first launch.
        func string(_ key: Key, _ fallback: String) -> String {
            defaults.string(forKey: key.storageKey) ?? fallback
        }
        func bool(_ key: Key, _ fallback: Bool) -> Bool {
            defaults.object(forKey: key.storageKey) as? Bool ?? fallback
        }
        func int(_ key: Key, _ fallback: Int) -> Int {
            defaults.object(forKey: key.storageKey) as? Int ?? fallback
        }

        hotkey = HotkeyChoice(rawValue: string(.hotkey, Default.hotkey.rawValue)) ?? Default.hotkey
        localeIdentifier = string(.localeIdentifier, Default.localeIdentifier)
        secondaryLocaleEnabled = bool(.secondaryLocaleEnabled, Default.secondaryLocaleEnabled)
        secondaryLocaleIdentifier = string(.secondaryLocaleIdentifier, Default.secondaryLocaleIdentifier)
        secondaryLocaleModifier = HotkeyModifier(
            rawValue: string(.secondaryLocaleModifier, Default.secondaryLocaleModifier.rawValue)
        ) ?? Default.secondaryLocaleModifier
        pushToTalk = bool(.pushToTalk, Default.pushToTalk)
        autoInject = bool(.autoInject, Default.autoInject)
        showHUD = bool(.showHUD, Default.showHUD)
        playSounds = bool(.playSounds, Default.playSounds)
        biasingEnabled = bool(.biasingEnabled, Default.biasingEnabled)
        biasingLimit = Self.biasingLimitRange.clamped(to: int(.biasingLimit, Default.biasingLimit))
        correctionsEnabled = bool(.correctionsEnabled, Default.correctionsEnabled)
        termCaseNormalisation = bool(.termCaseNormalisation, Default.termCaseNormalisation)
        prewarmMicrophone = bool(.prewarmMicrophone, Default.prewarmMicrophone)
        importUsesGeneralModel = bool(.importUsesGeneralModel, Default.importUsesGeneralModel)
        importUsesMeetingMethod = bool(.importUsesMeetingMethod, Default.importUsesMeetingMethod)
        importDualPass = bool(.importDualPass, Default.importDualPass)
        refineBeforeInsert = bool(.refineBeforeInsert, Default.refineBeforeInsert)
        refineSelectionEnabled = bool(.refineSelectionEnabled, Default.refineSelectionEnabled)
        refineSelectionChord = RefineChord(
            rawValue: string(.refineSelectionChord, Default.refineSelectionChord.rawValue)
        ) ?? Default.refineSelectionChord
        measureEditRate = bool(.measureEditRate, Default.measureEditRate)
        spokenCommandsEnabled = bool(.spokenCommandsEnabled, Default.spokenCommandsEnabled)
        appToneChoices = (defaults.object(forKey: Key.appTones.storageKey) as? [String: String] ?? [:])
            .compactMapValues(AppTone.init(rawValue:))
        historyLimit = Self.historyLimitRange.clamped(to: int(.historyLimit, Default.historyLimit))

        fitToCaret = bool(.fitToCaret, Default.fitToCaret)
        restoreClipboardOnRead = bool(.restoreClipboardOnRead, Default.restoreClipboardOnRead)
        doubleTapLock = bool(.doubleTapLock, Default.doubleTapLock)
        escapeCancels = bool(.escapeCancels, Default.escapeCancels)
        pasteLastEnabled = bool(.pasteLastEnabled, Default.pasteLastEnabled)
        pasteLastChord = GlobalChord(rawValue: string(.pasteLastChord, Default.pasteLastChord.rawValue))
            ?? Default.pasteLastChord
        redoEnabled = bool(.redoEnabled, Default.redoEnabled)
        redoChord = GlobalChord(rawValue: string(.redoChord, Default.redoChord.rawValue)) ?? Default.redoChord
        warnWhenMicSilent = bool(.warnWhenMicSilent, Default.warnWhenMicSilent)
        quietOtherAudio = QuietAudioMode(rawValue: string(.quietOtherAudio, Default.quietOtherAudio.rawValue))
            ?? Default.quietOtherAudio
        microphonePriority = defaults.object(forKey: Key.microphonePriority.storageKey) as? [String] ?? []
        skipBuiltInMicWhenLidClosed = bool(.skipBuiltInMicWhenLidClosed, Default.skipBuiltInMicWhenLidClosed)
        appLanguageChoices = (defaults.object(forKey: Key.appLanguages.storageKey) as? [String: String] ?? [:])
            .compactMapValues(AppLanguage.init(rawValue:))
        appAutoSend = Set(defaults.object(forKey: Key.appAutoSend.storageKey) as? [String] ?? [])
        sendPhraseEnabled = bool(.sendPhraseEnabled, Default.sendPhraseEnabled)
        extraSpokenMarks = bool(.extraSpokenMarks, Default.extraSpokenMarks)
        literalEscape = bool(.literalEscape, Default.literalEscape)
        removeFillers = bool(.removeFillers, Default.removeFillers)
        sendPhrases = defaults.object(forKey: Key.sendPhrases.storageKey) as? [String] ?? Default.sendPhrases
        suggestRulesFromEdits = bool(.suggestRulesFromEdits, Default.suggestRulesFromEdits)
        screenBiasing = bool(.screenBiasing, Default.screenBiasing)
        mixedLanguageDictation = bool(.mixedLanguageDictation, Default.mixedLanguageDictation)
        importRereadsSecondLanguage = bool(.importRereadsSecondLanguage, Default.importRereadsSecondLanguage)
        watchFolderPath = defaults.string(forKey: Key.watchFolderPath.storageKey)
        watchFolderSince = (defaults.object(forKey: Key.watchFolderSince.storageKey) as? Double)
            .map(Date.init(timeIntervalSinceReferenceDate:)) ?? Date()
        meetingDetection = bool(.meetingDetection, Default.meetingDetection)
        meetingIgnoredApps = Set((defaults.object(forKey: Key.meetingIgnoredApps.storageKey) as? [String] ?? [])
            .compactMap(MeetingApp.init(rawValue:)))
        meetingChord = GlobalChord(rawValue: string(.meetingChord, Default.meetingChord.rawValue)) ?? Default.meetingChord
        meetingLanguage = AppLanguage(rawValue: string(.meetingLanguage, Default.meetingLanguage.rawValue))
            ?? Default.meetingLanguage
        meetingAccuratePass = bool(.meetingAccuratePass, Default.meetingAccuratePass)
    }

    public func resetToDefaults() {
        hotkey = Default.hotkey
        localeIdentifier = Default.localeIdentifier
        secondaryLocaleEnabled = Default.secondaryLocaleEnabled
        secondaryLocaleIdentifier = Default.secondaryLocaleIdentifier
        secondaryLocaleModifier = Default.secondaryLocaleModifier
        pushToTalk = Default.pushToTalk
        autoInject = Default.autoInject
        showHUD = Default.showHUD
        playSounds = Default.playSounds
        biasingEnabled = Default.biasingEnabled
        biasingLimit = Default.biasingLimit
        correctionsEnabled = Default.correctionsEnabled
        termCaseNormalisation = Default.termCaseNormalisation
        prewarmMicrophone = Default.prewarmMicrophone
        importUsesGeneralModel = Default.importUsesGeneralModel
        importUsesMeetingMethod = Default.importUsesMeetingMethod
        importDualPass = Default.importDualPass
        refineBeforeInsert = Default.refineBeforeInsert
        refineSelectionEnabled = Default.refineSelectionEnabled
        refineSelectionChord = Default.refineSelectionChord
        measureEditRate = Default.measureEditRate
        spokenCommandsEnabled = Default.spokenCommandsEnabled
        appToneChoices = [:]
        historyLimit = Default.historyLimit
        fitToCaret = Default.fitToCaret
        restoreClipboardOnRead = Default.restoreClipboardOnRead
        doubleTapLock = Default.doubleTapLock
        escapeCancels = Default.escapeCancels
        pasteLastEnabled = Default.pasteLastEnabled
        pasteLastChord = Default.pasteLastChord
        redoEnabled = Default.redoEnabled
        redoChord = Default.redoChord
        warnWhenMicSilent = Default.warnWhenMicSilent
        quietOtherAudio = Default.quietOtherAudio
        microphonePriority = []
        skipBuiltInMicWhenLidClosed = Default.skipBuiltInMicWhenLidClosed
        appLanguageChoices = [:]
        appAutoSend = []
        sendPhraseEnabled = Default.sendPhraseEnabled
        extraSpokenMarks = Default.extraSpokenMarks
        literalEscape = Default.literalEscape
        removeFillers = Default.removeFillers
        sendPhrases = Default.sendPhrases
        suggestRulesFromEdits = Default.suggestRulesFromEdits
        screenBiasing = Default.screenBiasing
        mixedLanguageDictation = Default.mixedLanguageDictation
        importRereadsSecondLanguage = Default.importRereadsSecondLanguage
        watchFolderPath = nil
        watchFolderSince = Date()
        meetingDetection = Default.meetingDetection
        meetingIgnoredApps = []
        meetingChord = Default.meetingChord
        meetingLanguage = Default.meetingLanguage
        meetingAccuratePass = Default.meetingAccuratePass
        Log.data.info("Settings reset to defaults")
    }

    /// The effective biasing list length: zero when biasing is off, so callers do not have to check both.
    public var effectiveBiasingLimit: Int { biasingEnabled ? biasingLimit : 0 }

    // MARK: Secondary locale validation

    /// The identifier a secondary-locale utterance should actually use, or `nil` when the shortcut is
    /// off or points at the primary language anyway (in which case the modifier is a no-op and the
    /// utterance is just an ordinary one).
    public var effectiveSecondaryLocaleIdentifier: String? {
        guard secondaryLocaleEnabled else { return nil }
        let trimmed = secondaryLocaleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard Self.localeKey(trimmed) != Self.localeKey(localeIdentifier) else { return nil }
        return trimmed
    }

    /// Compare `en-US`, `en_US` and `EN-us` as the same thing.
    ///
    /// Load-bearing rather than tidy: `DictationTranscriber.supportedLocales` reports **underscored**
    /// identifiers (`id_ID`), Edict stores hyphenated ones (`id-ID`), and RECON §6 records that
    /// `AssetInventory.release` matches on the raw identifier string — so anything comparing these two
    /// forms naively concludes the locale is unsupported and silently disables the feature.
    public static func localeKey(_ identifier: String) -> String {
        identifier.replacingOccurrences(of: "-", with: "_").lowercased()
    }

    /// Drop a secondary locale the speech framework cannot actually serve.
    ///
    /// Called once at launch with `DictationTranscriber.supportedLocales`. A stale value — a locale
    /// that was removed by an OS update, or a hand-edited `defaults write` — must not be able to wedge
    /// dictation: the modifier would then throw on every press with nothing the user could do from the
    /// UI. Falling back to the default identifier, and turning the shortcut off if that is unsupported
    /// too, keeps the primary language working no matter what is in the preference.
    ///
    /// Takes the list as a parameter rather than importing `Speech` here so it stays a pure function
    /// the tests can drive. The caller (`DictationController.prewarm`) has the framework's answer.
    ///
    /// - Returns: true when something had to be changed.
    @discardableResult
    public func reconcileSecondaryLocale(supportedIdentifiers: [String]) -> Bool {
        guard secondaryLocaleEnabled else { return false }
        let supported = Set(supportedIdentifiers.map(Self.localeKey))
        guard !supported.isEmpty else { return false }   // nothing to validate against; leave it alone

        if supported.contains(Self.localeKey(secondaryLocaleIdentifier)) { return false }

        let previous = secondaryLocaleIdentifier
        if supported.contains(Self.localeKey(Default.secondaryLocaleIdentifier)) {
            secondaryLocaleIdentifier = Default.secondaryLocaleIdentifier
            Log.data.error("""
                secondary locale \(previous, privacy: .public) is not supported; \
                reset to \(Default.secondaryLocaleIdentifier, privacy: .public)
                """)
        } else {
            secondaryLocaleEnabled = false
            Log.data.error("""
                secondary locale \(previous, privacy: .public) is not supported and neither is the \
                default; the language shortcut is off
                """)
        }
        return true
    }

    // MARK: Storage

    private enum Key: String {
        case hotkey, localeIdentifier, pushToTalk, autoInject, showHUD, playSounds
        case secondaryLocaleEnabled, secondaryLocaleIdentifier, secondaryLocaleModifier
        case biasingEnabled, biasingLimit, correctionsEnabled, termCaseNormalisation
        case prewarmMicrophone, importUsesGeneralModel, importDualPass, historyLimit
        case importUsesMeetingMethod
        case refineBeforeInsert
        case refineSelectionEnabled, refineSelectionChord
        case measureEditRate, appTones, spokenCommandsEnabled
        case fitToCaret, restoreClipboardOnRead, doubleTapLock, escapeCancels
        case pasteLastEnabled, pasteLastChord, redoEnabled, redoChord
        case warnWhenMicSilent, quietOtherAudio, microphonePriority, skipBuiltInMicWhenLidClosed
        case appLanguages, appAutoSend, sendPhraseEnabled, sendPhrases
        case suggestRulesFromEdits, screenBiasing, mixedLanguageDictation
        case importRereadsSecondLanguage, watchFolderPath, watchFolderSince
        case extraSpokenMarks
        case literalEscape
        case removeFillers
        case meetingDetection, meetingIgnoredApps, meetingChord, meetingLanguage, meetingAccuratePass

        var storageKey: String { "edict.\(rawValue)" }
    }

    private func write(_ value: Any, _ key: Key) {
        defaults.set(value, forKey: key.storageKey)
    }

    private func remove(_ key: Key) {
        defaults.removeObject(forKey: key.storageKey)
    }
}

private extension ClosedRange where Bound == Int {
    func clamped(to value: Int) -> Int { Swift.min(Swift.max(value, lowerBound), upperBound) }
}

// MARK: - Ephemeral defaults

/// A `UserDefaults` that keeps every key in memory and never reaches `~/Library/Preferences`.
///
/// This is what tests, `#Preview` blocks and the offline render harness pass to
/// `Settings(defaults:)`. It exists instead of the obvious `UserDefaults(suiteName:)` plus a
/// `removePersistentDomain(forName:)` teardown because that pattern provably cannot clean up after
/// itself. Measured on this machine, for a suite that has had a single key written to it:
///
/// | teardown                                                        | `~/Library/Preferences/<suite>.plist` |
/// |-----------------------------------------------------------------|---------------------------------------|
/// | `removePersistentDomain(forName:)`                              | present, 42 bytes (`{ }`)             |
/// | + `synchronize()` + `removeSuite(named:)`                       | present, 42 bytes                     |
/// | + `FileManager.removeItem`                                      | gone for ~4 s, then **rewritten**     |
/// | never write to a suite at all                                   | never created                         |
///
/// Once anything has been written to a suite domain, cfprefsd owns it and re-persists an empty
/// dictionary on its own schedule, so no in-process cleanup wins the race. 85 stale
/// `com.edict.tests.<UUID>.plist` files had accumulated from a test suite that *did* call
/// `removePersistentDomain` from a `defer`. A domain that is never created cannot leak, so this
/// subclass is the fix rather than a more diligent teardown.
///
/// Only the four accessors `Settings` and its tests use had to be overridden: the typed getters
/// (`string(forKey:)`, `integer(forKey:)`, `bool(forKey:)`) are documented to funnel through
/// `object(forKey:)`, and a probe confirmed they do here.
///
/// `@unchecked Sendable`: `UserDefaults` is already `Sendable`, so the dictionary underneath has to
/// be guarded rather than merely main-actor-confined — a caller outside this module could hold this
/// as a plain `UserDefaults` and touch it from anywhere.
public final class EphemeralDefaults: UserDefaults, @unchecked Sendable {

    private let lock = NSLock()
    nonisolated(unsafe) private var store: [String: Any] = [:]

    /// `init(suiteName:)` is `UserDefaults`' only designated initializer and `nil` means "the default
    /// search list", which is the cheapest thing to hand the superclass. It never gets written to:
    /// every read and write below is answered out of `store` without reaching `super`.
    public init() {
        super.init(suiteName: nil)!
    }

    public override func object(forKey key: String) -> Any? {
        lock.withLock { store[key] }
    }

    public override func set(_ value: Any?, forKey key: String) {
        lock.withLock {
            if let value { store[key] = value } else { _ = store.removeValue(forKey: key) }
        }
    }

    public override func set(_ value: Int, forKey key: String) { set(value as Any, forKey: key) }
    public override func set(_ value: Bool, forKey key: String) { set(value as Any, forKey: key) }
    public override func set(_ value: Double, forKey key: String) { set(value as Any, forKey: key) }
    public override func set(_ value: Float, forKey key: String) { set(value as Any, forKey: key) }

    public override func removeObject(forKey key: String) {
        lock.withLock { _ = store.removeValue(forKey: key) }
    }
}
