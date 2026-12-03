import Speech
import SwiftUI

// MARK: - Column metrics

/// The settings column's own geometry, derived from the tokens it is measured against.
private enum S {
    /// A fixed column: every panel's seams line up, and the window never reflows.
    static let column = D.size.windowMin.width * 0.62                       // 558
    /// Full-bleed key width inside a panel inside the column. `TapeButton`'s legend is `fixedSize`d,
    /// so a key only fills its row if it is given a `minWidth`.
    static let keyWidth = column - (D.space.md + D.space.panelInset) * 2     // 510
    /// A key inside a sunken tray: the same width less the cap's 1pt seat on each side and room
    /// for an overlay scroller.
    static let trayKeyWidth = keyWidth - D.space.sm                         // 502
    /// The lit window holding a key chord. Wide enough for the longest chord Edict can produce
    /// (`⇧F13`) so the two chord rows line their language names up on one edge.
    static let chordWidth = D.size.buttonHeight * 1.6                       // 48
}

// MARK: - SettingsWindow

/// The settings surface, presented by the `SwiftUI.Settings` scene on `Cmd+,`.
///
/// One column of panels in a scroll view rather than a `TabView`: every group here is short, and a
/// tab bar would hide the permissions list behind a click at exactly the moment the user is looking
/// for it.
public struct SettingsWindow: View {

    private let model: AppModel

    /// Render-harness escape hatch: drops the scroll view and the height cap so the whole column
    /// can be rasterised in one image. Never true in the app.
    private let unbounded: Bool

    /// Defaulted so the shell's `Settings` scene can spell this `SettingsWindow()`.
    public init(model: AppModel = .shared) {
        self.model = model
        self.unbounded = false
    }

    init(model: AppModel, unbounded: Bool, locales: [Locale] = [], devices: [MicrophoneDevice] = []) {
        self.model = model
        self.unbounded = unbounded
        self.preloadedLocales = locales
        self.preloadedDevices = devices
    }

    /// Render-harness seam, like `preloadedLocales`: placeholder microphones, so a proof sheet never
    /// shows the names of the devices on the machine that rendered it.
    private var preloadedDevices: [MicrophoneDevice] = []

    /// Render-harness seam: the locale list normally arrives from an `await` in a `.task`, which the
    /// offscreen rasteriser cannot wait for. Empty in the app.
    private var preloadedLocales: [Locale] = []

    /// Fetched once, here, and handed to both language sections.
    ///
    /// Two sections pick from the same 54 entries, and asking the framework twice would be two
    /// awaits, two sort orders to keep in step, and two ways for the trays to disagree about what is
    /// supported — which is exactly the class of bug that silently disables the language shortcut.
    @State private var locales: [Locale] = []

    public var body: some View {
        Group {
            if unbounded { column } else { scrolling }
        }
        .frame(width: S.column)
        .background(D.surface.deckPaint)
        .task {
            guard preloadedLocales.isEmpty else {
                locales = preloadedLocales
                return
            }
            // Asked directly of the framework because neither `AppModel` nor `DictationController`
            // exposes the engine's `supportedLocales` yet; see the handover note. Read-only and
            // cheap — it takes no locale reservation.
            let supported = await DictationTranscriber.supportedLocales
            locales = supported.sorted { $0.identifier(.bcp47) < $1.identifier(.bcp47) }
        }
    }

    private var scrolling: some View {
        ScrollView { column }
            // A settings window is not resizable content: a fixed column keeps every panel's seams
            // lined up, and the height is capped so it never grows taller than a laptop screen.
            .frame(minHeight: D.size.windowMin.height * 0.66,
                   maxHeight: D.size.windowMin.height * 1.1)
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: D.space.md) {
                HotkeySection(settings: model.settings, hotkeyLive: model.hotkeyLive)
                SpeechModelSection(model: model, locales: locales)
                SecondLanguageSection(model: model, locales: locales)
                BehaviourSection(model: model)
                ShortcutsSection(settings: model.settings)
                MicrophoneSection(settings: model.settings, preloadedDevices: preloadedDevices)
                SendingSection(settings: model.settings, history: model.history)
                MeetingsSection(settings: model.settings)
                RefineSection(model: model)
                RefineSelectionSection(settings: model.settings)
                ImportSection(settings: model.settings, onWatchFolderChange: { model.refreshWatchFolder() })
                DictionarySection(settings: model.settings, dictionary: model.dictionary)
                LimitsSection(settings: model.settings, history: model.history)
                EditRateSection(settings: model.settings, history: model.history)
                PermissionsPane(model: model, showsHeading: false)
            }
        .padding(D.space.md)
    }
}

// MARK: - Hotkey

/// Live-updating: `DictationController` watches `Settings.hotkey` and re-arms the event tap, so
/// writing the setting *is* the rebind. There is no Apply key and there must not be one.
private struct HotkeySection: View {

    let settings: Settings
    let hotkeyLive: Bool

    var body: some View {
        PanelSurface("Dictation key") {
            VStack(alignment: .leading, spacing: D.space.sm) {
                ForEach(HotkeyChoice.allCases) { choice in
                    key(choice)
                }

                Text(rationale)
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func key(_ choice: HotkeyChoice) -> some View {
        TapeButton(
            role: .neutral,
            isLatched: choice == settings.hotkey,
            minWidth: S.keyWidth,
            action: { settings.hotkey = choice }
        ) {
            HStack(spacing: D.space.sm) {
                // `displayName` already carries the glyph ("Right Option (⌥)"), so printing
                // `choice.glyph` beside it would double it.
                Text(choice.displayName)
                if choice == settings.hotkey {
                    Text(hotkeyLive ? "Live" : "Inactive")
                        .typeStyle(D.type.silkscreenTiny)
                }
            }
        }
        .accessibilityLabel(choice.displayName)
        .accessibilityAddTraits(choice == settings.hotkey ? .isSelected : [])
    }

    /// Straight out of RECON §8, because it is the question every user will ask first.
    private var rationale: String {
        """
        Right Option is the default because it is the only modifier left. This machine runs \
        Karabiner-Elements, whose active profile already claims Right Command, Caps Lock and Fn, and \
        Siri holds a tap on Fn ahead of Edict. Right Control exists on external keyboards but not on \
        the built-in one. Edict only listens — it never swallows the key — so Right Option still \
        works as AltGr for typing accented characters.
        """
    }
}

// MARK: - Speech model

/// Locale and on-device asset state.
///
/// The list comes from the transcriber itself, never from `Locale.current`: RECON §7 measured
/// `Locale.current` on this machine resolving to `en-IN` — silently the wrong acoustic model — which
/// is why the default is an explicit `en-US` and why this is a fixed list rather than a text field.
/// `DictationTranscriber` reports 54 locales, so they live in a scrollable tray with the current one
/// pinned to the top.
private struct SpeechModelSection: View {

    let model: AppModel
    let locales: [Locale]

    var body: some View {
        PanelSurface("Speech model") {
            VStack(alignment: .leading, spacing: D.space.sm) {
                stateRow

                LanguageTray(
                    identifiers: locales.map { $0.identifier(.bcp47) },
                    selected: model.settings.localeIdentifier,
                    keyMinWidth: S.trayKeyWidth,
                    onPick: { model.settings.localeIdentifier = $0 }
                )

                Text("The model runs entirely on this Mac; nothing you dictate leaves it. "
                     + "Changing the language takes effect on your next dictation.")
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var stateRow: some View {
        HStack(spacing: D.space.md) {
            // Fault ink goes on the chassis, never inside the window: `D.color.alert` is a dark
            // brown in the light appearance and `wellFill` is near-black in both, so the word
            // itself stays `displayInk` and the tell-tale carries the alarm.
            Rectangle()
                .strokeBorder(D.color.alert, lineWidth: D.border.thin)
                .frame(width: D.size.troughHeight, height: D.size.troughHeight)
                .opacity(isFault ? 1 : 0)
            RecessedWell(fill: .display, radius: D.radius.tight, inset: D.space.xs) {
                Text(stateText)
                    .typeStyle(D.type.silkscreen)
                    .foregroundStyle(D.color.displayInk)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: D.size.railWidth)

            if case .downloading(let fraction) = model.modelState {
                SegmentCounter(.count(Int((fraction * 100).rounded()), unit: "pct"), scale: .small)
            }

            Spacer(minLength: D.space.sm)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Model state")
        .accessibilityValue(stateText)
    }

    private var stateText: String {
        switch model.modelState {
        case .ready: "Installed"
        case .needsDownload: "Not installed"
        case .downloading(let fraction): "Downloading \(Int((fraction * 100).rounded()))%"
        case .unavailable(let why): why
        }
    }

    private var isFault: Bool {
        switch model.modelState {
        case .ready, .downloading: false
        case .needsDownload, .unavailable: true
        }
    }

}

// MARK: - Second language

/// Whether a modifier can qualify a given dictation key, and why not when it cannot.
///
/// A free function rather than a `private` helper inside the view, so the refusal is testable
/// without a rendered view: the consequence of getting it wrong is not cosmetic. If Option were
/// accepted alongside Right Option, `HotkeyBinding` would keep only the *left* Option bit and every
/// two-handed press would look like an English one — the feature would appear to work and silently
/// dictate every Indonesian sentence with the English model.
enum SecondLanguageRule {

    /// The modifier the dictation key is *itself* holding down while it is held.
    ///
    /// `fn` and `f13` hold nothing: `fn` has no device-dependent bit at all (RECON §9 — there is no
    /// `NX_DEVICEFN`), and F13 is an ordinary key, so any of the four modifiers is a real chord
    /// alongside either of them.
    static func conflicting(hotkey: HotkeyChoice) -> HotkeyModifier? {
        switch hotkey {
        case .rightOption: .option
        case .rightCommand: .command
        case .rightControl: .control
        case .fn, .f13: nil
        }
    }

    /// A sentence to print, or `nil` when the pair is usable.
    static func refusal(hotkey: HotkeyChoice, modifier: HotkeyModifier) -> String? {
        guard conflicting(hotkey: hotkey) == modifier else { return nil }
        return """
            \(modifier.glyph) is the dictation key itself, so holding it cannot also mean \
            "the other language". Only the left \(modifier.glyph) would count, and remembering to \
            use the left one every time is not something you can feel. Choose a different key.
            """
    }
}

/// The second dictation language and the key that selects it.
///
/// Below the primary picker because it is read in that order: this panel means nothing until you
/// know what the first language is. The controls are deliberately the same two the panel above
/// uses — a tray of languages and a row of keys — so the gesture reads as a variation on something
/// already understood rather than a new mode.
private struct SecondLanguageSection: View {

    let model: AppModel
    let locales: [Locale]

    private var settings: Settings { model.settings }

    var body: some View {
        PanelSurface("Second language") {
            VStack(alignment: .leading, spacing: D.space.md) {
                RockerSwitch(
                    "Use a second language",
                    isOn: Binding(get: { settings.secondaryLocaleEnabled },
                                  set: { settings.secondaryLocaleEnabled = $0 }),
                    caption: "One phrase at a time. Hold an extra key while you speak and just that "
                           + "phrase is dictated in the other language."
                )

                if settings.secondaryLocaleEnabled {
                    gesture
                    modifierRow
                    languageTray
                    explanation
                    SeamDivider(.horizontal)
                    dualPass
                }
            }
        }
    }

    // MARK: The gesture, spelled out

    /// The two chords, printed with the keys the user has actually chosen.
    ///
    /// Hardcoding "⌥" and "⇧⌥" here would be a lie the moment anyone changed either picker, and it
    /// is the one thing on this panel that has to be literally true — it is an instruction for the
    /// hands, not a description.
    private var gesture: some View {
        VStack(alignment: .leading, spacing: D.space.xs) {
            SilkscreenLabel("Hold", weight: .tiny)
                .silkscreenDecorative()
            chord(settings.hotkey.glyph, identifier: settings.localeIdentifier)
            if let refusal {
                notice(refusal)
            } else if let secondary = settings.effectiveSecondaryLocaleIdentifier {
                chord(settings.secondaryLocaleModifier.glyph + settings.hotkey.glyph,
                      identifier: secondary)
            } else {
                notice(sameLanguageRefusal)
            }
        }
    }

    private func chord(_ keys: String, identifier: String) -> some View {
        HStack(spacing: D.space.sm) {
            // The chord sits in a lit window and the language is printed on the panel beside it:
            // the keys are the machine's state, the language is the label for it.
            RecessedWell(fill: .display, radius: D.radius.tight, inset: D.space.xs) {
                Text(keys)
                    .typeStyle(D.type.silkscreen)
                    .foregroundStyle(D.color.displayInk)
                    .lineLimit(1)
                    .fixedSize()
                    // Widened *inside* the opening, not outside it: a `minWidth` on the well itself
                    // sizes the frame without sizing the cut, so `⌥` and `⇧⌥` came out as two
                    // different-sized windows one above the other.
                    .frame(minWidth: S.chordWidth)
            }
            Text(Self.name(identifier))
                .typeStyle(D.type.body)
                .foregroundStyle(D.color.textPrimary)
                .lineLimit(1)
            Text(identifier)
                .typeStyle(D.type.silkscreenTiny)
                .foregroundStyle(D.color.textSilkscreen)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hold \(keys)")
        .accessibilityValue(Self.name(identifier))
    }

    // MARK: Extra key

    private var modifierRow: some View {
        VStack(alignment: .leading, spacing: D.space.xs) {
            SilkscreenLabel("Extra key", weight: .tiny)
                .silkscreenDecorative()
            HStack(spacing: D.space.sm) {
                ForEach(HotkeyModifier.allCases) { modifier in
                    modifierKey(modifier)
                }
                Spacer(minLength: 0)
            }
            // A dead key with no explanation reads as a bug. Printed in ordinary secondary ink
            // rather than alert ink, because for the default configuration this is simply how the
            // panel looks — nothing has gone wrong, one key is just already in use. It escalates to
            // the alert notice above only when the refused key is the one currently selected.
            if let deadKey {
                Text(deadKey)
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Why one of the four keys is greyed out, when one is.
    private var deadKey: String? {
        guard let conflicting = SecondLanguageRule.conflicting(hotkey: settings.hotkey) else {
            return nil
        }
        return "\(conflicting.glyph) cannot be used: it is part of \(settings.hotkey.displayName), "
            + "the dictation key itself."
    }

    private func modifierKey(_ modifier: HotkeyModifier) -> some View {
        let refused = SecondLanguageRule.refusal(hotkey: settings.hotkey, modifier: modifier)
        return TapeButton(
            role: .neutral,
            isLatched: modifier == settings.secondaryLocaleModifier,
            action: { settings.secondaryLocaleModifier = modifier }
        ) {
            Text(modifier.glyph)
        }
        // Refused, not merely unselected: the key is still shown, because a choice that silently
        // vanished would send the user hunting for it.
        .disabled(refused != nil)
        .help(refused ?? modifier.displayName)
        .accessibilityLabel(modifier.displayName)
        .accessibilityAddTraits(modifier == settings.secondaryLocaleModifier ? .isSelected : [])
    }

    // MARK: Language

    private var languageTray: some View {
        VStack(alignment: .leading, spacing: D.space.xs) {
            // Not "Second language" again: the panel above it already says that, and two identical
            // legends on one panel make the reader check whether they are looking at the same
            // control twice. This one names what the tray *does* to the key row above it.
            SilkscreenLabel("Switches to", weight: .tiny)
                .silkscreenDecorative()
            LanguageTray(
                identifiers: locales.map { $0.identifier(.bcp47) },
                selected: settings.secondaryLocaleIdentifier,
                keyMinWidth: S.trayKeyWidth,
                onPick: { settings.secondaryLocaleIdentifier = $0 }
            )
        }
    }

    // MARK: Prose

    private var explanation: some View {
        VStack(alignment: .leading, spacing: D.space.sm) {
            Text("""
                Edict cannot tell which language you are speaking — Apple's dictation model is given \
                one language before it hears a word, and it never guesses. So you choose, with your \
                hands, one phrase at a time: hold the dictation key on its own for \
                \(Self.name(settings.localeIdentifier)), or add the extra key for the second \
                language. Let go and the next phrase is back to normal.
                """)
                .typeStyle(D.type.explain)
                .foregroundStyle(D.color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("""
                The language is fixed the moment recording starts, so press both keys before you \
                speak. While you are speaking, the two letters beside the record lamp say which \
                language Edict is actually using — check it there if a phrase comes back wrong.
                """)
                .typeStyle(D.type.explain)
                .foregroundStyle(D.color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if let unavailable {
                notice(unavailable)
            }
        }
    }

    // MARK: Dual pass, for files only

    /// The one place the two languages can be used without the user's hands.
    ///
    /// It sits on *this* panel and not on the import panel because it is only meaningful once a
    /// second language exists — it is the file counterpart of the extra key above, and the sentence
    /// immediately above it ("Edict cannot tell which language you are speaking") is exactly the fact
    /// this control has to be read against.
    ///
    /// **The wording is the feature.** There is no language identification anywhere in Apple's speech
    /// framework, and a switch called anything like "detect language automatically" would be a claim
    /// about the operating system that is not true. What actually happens is mechanical and worth
    /// saying: the file is cut at its silences, every section is transcribed twice, and the two
    /// transcripts are compared for the function words and affixes of the language each one claims.
    /// So the label names what it does and the caption names its nature — a comparison of two
    /// transcripts, with a stated fallback for when the comparison is not decisive.
    private var dualPass: some View {
        VStack(alignment: .leading, spacing: D.space.sm) {
            RockerSwitch(
                "Try both languages on imported files",
                isOn: Binding(get: { settings.importDualPass },
                              set: { settings.importDualPass = $0 }),
                caption: "Transcribes each section of a file twice and keeps the closer match. "
                       + "A comparison of two transcripts, not the model recognising a language."
            )

            Text("""
                Live dictation is untouched by this — there, your hands choose. A file has no hands, \
                so Edict cuts the recording at its pauses, transcribes every section in \
                \(Self.name(settings.localeIdentifier)) and in \
                \(Self.name(settings.effectiveSecondaryLocaleIdentifier ?? settings.secondaryLocaleIdentifier)), \
                then keeps whichever transcript reads more like the language that produced it. Where \
                the two are too close to call it keeps \(Self.name(settings.localeIdentifier)).
                """)
                .typeStyle(D.type.explain)
                .foregroundStyle(D.color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if settings.importDualPass {
                Text("""
                    It makes a file take about five times as long — measured 4.3x on a 17-second \
                    clip and 5.1x on a 6-minute one — and holds the whole recording in memory \
                    while it works — about 130 MB for an hour. It helps on clean bilingual audio: a \
                    call, a voice memo, one person switching languages. On a distant or crowded \
                    recording it does not help at all, because there neither model transcribes much \
                    to choose between — the transcript itself will say so when that happens.
                    """)
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The honest version of "it is configured": `secondaryLocaleReady` is false when the engine
    /// could not prepare the language — assets not downloaded, or all five of this Mac's locale
    /// reservations already spent (RECON §6). The modifier then does nothing at all, and saying so
    /// here is the only place the user could ever find out.
    private var unavailable: String? {
        guard let secondary = settings.effectiveSecondaryLocaleIdentifier,
              refusal == nil,
              !model.secondaryLocaleReady
        else { return nil }
        return """
            \(Self.name(secondary)) is not ready yet. Its speech model may still be downloading, or \
            this Mac already has as many languages reserved as it allows. Until it is ready, \
            holding \(settings.secondaryLocaleModifier.glyph) dictates in \
            \(Self.name(settings.localeIdentifier)) like an ordinary phrase.
            """
    }

    private var refusal: String? {
        SecondLanguageRule.refusal(hotkey: settings.hotkey,
                                   modifier: settings.secondaryLocaleModifier)
    }

    /// The other way the shortcut can be inert: both trays pointing at the same language, which is
    /// what `Settings.effectiveSecondaryLocaleIdentifier` returns `nil` for.
    private var sameLanguageRefusal: String {
        """
        Both languages are set to \(Self.name(settings.localeIdentifier)), so the extra key has \
        nothing to switch to. Pick a different second language below.
        """
    }

    /// Alert ink on the panel, with the same stroked square the speech-model fault uses, so a
    /// problem here looks like the other problems in this window rather than like a new kind.
    private func notice(_ text: String) -> some View {
        HStack(alignment: .top, spacing: D.space.sm) {
            Rectangle()
                .strokeBorder(D.color.alert, lineWidth: D.border.thin)
                .frame(width: D.size.troughHeight, height: D.size.troughHeight)
                // Optically aligned to the first line of `explain` type rather than its box.
                .padding(.top, D.space.xs)
            Text(text)
                .typeStyle(D.type.explain)
                .foregroundStyle(D.color.alert)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private static func name(_ identifier: String) -> String {
        Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    }
}

// MARK: - Behaviour

private struct BehaviourSection: View {

    let model: AppModel

    private var settings: Settings { model.settings }

    var body: some View {
        PanelSurface("Behaviour") {
            VStack(alignment: .leading, spacing: D.space.md) {
                RockerSwitch("Hold to talk", isOn: bind(\.pushToTalk),
                             caption: "Hold the key while you speak. Off means press once to start "
                                    + "and again to stop.")
                RockerSwitch("Double-tap to lock", isOn: bind(\.doubleTapLock),
                             caption: "Two quick taps keep recording on without holding the key; one "
                                    + "more press stops it.")
                    .disabled(!settings.pushToTalk)
                    .opacity(settings.pushToTalk ? 1 : D.opacity.disabled)
                RockerSwitch("Esc cancels a recording", isOn: bind(\.escapeCancels),
                             caption: "Escape throws away the dictation in progress. Edict takes Esc "
                                    + "only while it is recording.")
                RockerSwitch("Insert text automatically", isOn: bind(\.autoInject),
                             caption: "Puts the text at your cursor. Off leaves it on the clipboard.")
                RockerSwitch("Fit to the text around the cursor", isOn: bind(\.fitToCaret),
                             caption: "Adds a space after a word and starts lowercase mid-sentence. "
                                    + "Names in your dictionary keep their capitals.")
                    .disabled(!settings.autoInject)
                    .opacity(settings.autoInject ? 1 : D.opacity.disabled)
                RockerSwitch("Indonesian quote commands", isOn: bind(\.extraSpokenMarks),
                             caption: "\"Buka kutip\" and \"tutup kutip\" become quotation marks. "
                                    + "Commas, full stops and line breaks already work without a switch.")
                RockerSwitch("Say \"literal\" to type a mark's name", isOn: bind(\.literalEscape),
                             caption: "\"Literal comma\" types the word comma, not the mark. A phrase "
                                    + "that really ends in the word \"literal\" is rewritten too, so "
                                    + "this is off unless you need it.")
                RockerSwitch("Wait for the app to read the paste", isOn: bind(\.restoreClipboardOnRead),
                             caption: "Puts your clipboard back once the app has taken the text, not "
                                    + "after a fixed delay. Slow apps then cannot paste the old clipboard.")
                    .disabled(!settings.autoInject)
                    .opacity(settings.autoInject ? 1 : D.opacity.disabled)
                RockerSwitch("Show recording HUD", isOn: bind(\.showHUD),
                             caption: "A small floating panel while you dictate.")
                RockerSwitch("Play sounds", isOn: bind(\.playSounds),
                             caption: "A short tone when recording starts and stops.")
                RockerSwitch("Keep the microphone warm", isOn: bind(\.prewarmMicrophone),
                             caption: "Loses nothing at the start of a phrase, but leaves the orange "
                                    + "microphone indicator lit the whole time Edict is running.")
                SeamDivider(.horizontal)
                LoginItemRow(loginItem: model.loginItem)
            }
        }
    }

    /// `Settings` is `@Observable`, not `ObservableObject`, so there is no projected `$` binding.
    private func bind(_ path: ReferenceWritableKeyPath<Settings, Bool>) -> Binding<Bool> {
        Binding(get: { settings[keyPath: path] }, set: { settings[keyPath: path] = $0 })
    }
}

// MARK: - Shortcuts

/// The system-wide chords for acting on the last dictation, and the opt-in both-language reading.
///
/// Each chord is picked from a short fixed list (`GlobalChord`), for the reason the refine chord is:
/// every one was checked free on a real machine, and a recorder would let the user bind `⌘V`.
private struct ShortcutsSection: View {

    let settings: Settings

    private var hasSecondLanguage: Bool { settings.effectiveSecondaryLocaleIdentifier != nil }

    var body: some View {
        PanelSurface("Last dictation") {
            VStack(alignment: .leading, spacing: D.space.md) {
                RockerSwitch("Paste the last dictation again", isOn: bind(\.pasteLastEnabled),
                             caption: "Types the newest dictation into whatever has focus — for when "
                                    + "it landed on the clipboard or in the wrong field.")
                chords(GlobalChord.pasteChoices, live: settings.pasteLastChord,
                       enabled: settings.pasteLastEnabled) { settings.pasteLastChord = $0 }

                SeamDivider(.horizontal)

                RockerSwitch("Redo in the other language", isOn: bind(\.redoEnabled),
                             caption: "Reads the last dictation again in your other language and "
                                    + "replaces it where it landed. The audio is kept in memory only, "
                                    + "until the next dictation.")
                    .disabled(!hasSecondLanguage)
                    .opacity(hasSecondLanguage ? 1 : D.opacity.disabled)
                chords(GlobalChord.redoChoices, live: settings.redoChord,
                       enabled: settings.redoEnabled && hasSecondLanguage) { settings.redoChord = $0 }

                RockerSwitch("Listen for both languages", isOn: bind(\.mixedLanguageDictation),
                             caption: "Dictations of \(Int(DictationController.mixedMinimumSeconds)) s or "
                                    + "more are also read pause by pause in the other language. Slower, "
                                    + "and a word at a pause can be cut.")
                    .disabled(!hasSecondLanguage)
                    .opacity(hasSecondLanguage ? 1 : D.opacity.disabled)

                if !hasSecondLanguage {
                    Text("Both need a second language, set above.")
                        .typeStyle(D.type.explain)
                        .foregroundStyle(D.color.textSecondary)
                }
            }
        }
    }

    private func chords(_ choices: [GlobalChord], live: GlobalChord, enabled: Bool,
                        choose: @escaping (GlobalChord) -> Void) -> some View {
        HStack(spacing: D.space.sm) {
            ForEach(choices) { chord in
                TapeButton(role: .neutral, isLatched: chord == live, action: { choose(chord) }) {
                    Text(chord.glyphs)
                }
                .accessibilityLabel(chord.glyphs)
                .accessibilityAddTraits(chord == live ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : D.opacity.disabled)
    }

    private func bind(_ path: ReferenceWritableKeyPath<Settings, Bool>) -> Binding<Bool> {
        Binding(get: { settings[keyPath: path] }, set: { settings[keyPath: path] = $0 })
    }
}

// MARK: - Microphone

/// Which microphone, what happens to other audio, and the silent-microphone warning.
///
/// The priority list is a list of Core Audio UIDs. Edict sets the *system* default input to the
/// first connected one, so the choice is visible in Sound settings too. Empty means Edict leaves
/// the system alone, which is what it always did.
private struct MicrophoneSection: View {

    let settings: Settings

    /// Render-harness seam: the device list normally comes from Core Audio in a `.task`, which the
    /// offscreen rasteriser does not run.
    private let preloadedDevices: [MicrophoneDevice]

    @State private var devices: [MicrophoneDevice]

    init(settings: Settings, preloadedDevices: [MicrophoneDevice] = []) {
        self.settings = settings
        self.preloadedDevices = preloadedDevices
        self._devices = State(initialValue: preloadedDevices)
    }

    var body: some View {
        PanelSurface("Microphone") {
            VStack(alignment: .leading, spacing: D.space.md) {
                RockerSwitch("Warn when the microphone is silent", isOn: bind(\.warnWhenMicSilent),
                             caption: "Says so on the HUD when a recording gets no sound at all — a "
                                    + "muted headset, or the wrong input.")

                VStack(alignment: .leading, spacing: D.space.sm) {
                    SilkscreenLabel("Other audio while recording", weight: .tiny)
                        .silkscreenDecorative()
                    HStack(spacing: D.space.sm) {
                        ForEach(QuietAudioMode.allCases) { mode in
                            TapeButton(role: .neutral, isLatched: settings.quietOtherAudio == mode,
                                       action: { settings.quietOtherAudio = mode }) {
                                Text(mode.label)
                            }
                            .accessibilityAddTraits(settings.quietOtherAudio == mode ? .isSelected : [])
                        }
                        Spacer(minLength: 0)
                    }
                }

                SeamDivider(.horizontal)

                priority

                RockerSwitch("Skip the built-in mic with the lid shut", isOn: bind(\.skipBuiltInMicWhenLidClosed),
                             caption: "A closed MacBook hears mostly its own keyboard. Passed over only "
                                    + "when another microphone on the list is connected.")
                    .disabled(settings.microphonePriority.isEmpty)
                    .opacity(settings.microphonePriority.isEmpty ? D.opacity.disabled : 1)
            }
        }
        .task {
            guard preloadedDevices.isEmpty else { return }
            devices = MicrophoneCatalog.inputDevices()
        }
    }

    @ViewBuilder private var priority: some View {
        VStack(alignment: .leading, spacing: D.space.sm) {
            SilkscreenLabel("Preferred microphones", weight: .tiny)
                .silkscreenDecorative()
            if settings.microphonePriority.isEmpty {
                Text("None chosen: Edict uses the system's input, as set in Sound settings.")
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.textSecondary)
            }
            ForEach(Array(settings.microphonePriority.enumerated()), id: \.element) { index, uid in
                HStack(spacing: D.space.sm) {
                    Text("\(index + 1).")
                        .typeStyle(D.type.explain)
                        .foregroundStyle(D.color.textSecondary)
                    Text(name(uid))
                        .typeStyle(D.type.explain)
                        .foregroundStyle(connected(uid) ? D.color.textPrimary : D.color.textSecondary)
                        .lineLimit(1)
                    if !connected(uid) {
                        Text("Not connected")
                            .typeStyle(D.type.silkscreenTiny)
                            .foregroundStyle(D.color.textSecondary)
                    }
                    Spacer(minLength: D.space.sm)
                    TapeButton(role: .neutral, size: .icon, action: { move(uid, by: -1) }) { Text("\u{2191}") }
                        .disabled(index == 0)
                        .accessibilityLabel("Move \(name(uid)) up")
                    TapeButton(role: .neutral, size: .icon, action: { move(uid, by: 1) }) { Text("\u{2193}") }
                        .disabled(index == settings.microphonePriority.count - 1)
                        .accessibilityLabel("Move \(name(uid)) down")
                    TapeButton(role: .neutral, size: .icon, action: {
                        settings.microphonePriority.removeAll { $0 == uid }
                    }) { Text("\u{2212}") }
                        .accessibilityLabel("Remove \(name(uid))")
                }
            }
            let unlisted = devices.filter { !settings.microphonePriority.contains($0.uid) }
            if !unlisted.isEmpty {
                HStack(spacing: D.space.sm) {
                    ForEach(unlisted) { device in
                        TapeButton(role: .neutral, action: { settings.microphonePriority.append(device.uid) }) {
                            Text("+ " + device.name)
                        }
                        .accessibilityLabel("Add \(device.name)")
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func connected(_ uid: String) -> Bool { devices.contains { $0.uid == uid } }

    /// A device that is not plugged in is shown by its UID, which is all Edict stored.
    private func name(_ uid: String) -> String { devices.first { $0.uid == uid }?.name ?? uid }

    private func move(_ uid: String, by delta: Int) {
        var list = settings.microphonePriority
        guard let from = list.firstIndex(of: uid) else { return }
        let to = from + delta
        guard list.indices.contains(to) else { return }
        list.swapAt(from, to)
        settings.microphonePriority = list
    }

    private func bind(_ path: ReferenceWritableKeyPath<Settings, Bool>) -> Binding<Bool> {
        Binding(get: { settings[keyPath: path] }, set: { settings[keyPath: path] = $0 })
    }
}

// MARK: - Sending

/// Pressing Return after a dictation: by phrase, or always in chosen apps.
///
/// Return is pressed only when Edict has evidence the text landed (the field changed, or the app
/// read the paste) — otherwise it would send whatever was in the field before.
private struct SendingSection: View {

    let settings: Settings
    let history: HistoryStore

    @State private var phrasesDraft: String = ""

    var body: some View {
        PanelSurface("Sending") {
            VStack(alignment: .leading, spacing: D.space.md) {
                RockerSwitch("End with a phrase to send", isOn: Binding(
                    get: { settings.sendPhraseEnabled }, set: { settings.sendPhraseEnabled = $0 }),
                             caption: "Finish a dictation with one of these and Edict types the rest, "
                                    + "then presses Return. Never in a terminal.")
                VStack(alignment: .leading, spacing: D.space.xs) {
                    SilkscreenLabel("Phrases, separated by commas", weight: .tiny)
                        .silkscreenDecorative()
                    RecessedWell(fill: .display, radius: D.radius.tight, inset: D.space.xs) {
                        TextField("", text: $phrasesDraft)
                            .textFieldStyle(.plain)
                            .typeStyle(D.type.body)
                            .foregroundStyle(D.color.displayInk)
                            .onSubmit(commitPhrases)
                            .accessibilityLabel("Send phrases")
                    }
                }
                .disabled(!settings.sendPhraseEnabled)
                .opacity(settings.sendPhraseEnabled ? 1 : D.opacity.disabled)

                SeamDivider(.horizontal)

                VStack(alignment: .leading, spacing: D.space.sm) {
                    SilkscreenLabel("Always press Return in")
                    let apps = AppToneRows.apps(from: history.transcripts, choices: [:])
                    let rows = apps + settings.appAutoSend.sorted()
                        .filter { id in !apps.contains { $0.bundleID == id } }
                        .map { (bundleID: $0, name: $0) }
                    if rows.isEmpty {
                        Text("Apps appear here once you have dictated into them.")
                            .typeStyle(D.type.explain)
                            .foregroundStyle(D.color.textSecondary)
                    }
                    ForEach(rows, id: \.bundleID) { app in
                        RockerSwitch(app.name, isOn: Binding(
                            get: { settings.appAutoSend.contains(app.bundleID) },
                            set: { on in
                                if on { settings.appAutoSend.insert(app.bundleID) }
                                else { settings.appAutoSend.remove(app.bundleID) }
                            }))
                    }
                }
                .disabled(!settings.autoInject)
                .opacity(settings.autoInject ? 1 : D.opacity.disabled)
            }
        }
        .onAppear { phrasesDraft = settings.sendPhrases.joined(separator: ", ") }
        // Committed as typed: a settings window can be closed without any field losing focus.
        .onChange(of: phrasesDraft) { commitPhrases() }
    }

    private func commitPhrases() {
        let phrases = phrasesDraft.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if phrases != settings.sendPhrases { settings.sendPhrases = phrases }
    }
}

// MARK: - Meetings

/// Meeting recording: whether Edict watches for calls, the shortcut, and the language.
private struct MeetingsSection: View {

    let settings: Settings

    var body: some View {
        PanelSurface("Meetings") {
            VStack(alignment: .leading, spacing: D.space.md) {
                RockerSwitch("Offer to record calls", isOn: Binding(
                    get: { settings.meetingDetection }, set: { settings.meetingDetection = $0 }),
                             caption: "When a call starts in Zoom, Teams, Webex, WhatsApp or a browser "
                                    + "meeting, Edict asks whether to record it. It never starts on its own.")

                if !settings.meetingIgnoredApps.isEmpty {
                    VStack(alignment: .leading, spacing: D.space.sm) {
                        SilkscreenLabel("Not asked about", weight: .tiny)
                            .silkscreenDecorative()
                        HStack(spacing: D.space.sm) {
                            ForEach(settings.meetingIgnoredApps.sorted { $0.rawValue < $1.rawValue }, id: \.self) { app in
                                TapeButton(role: .neutral, action: { settings.meetingIgnoredApps.remove(app) }) {
                                    Text("Ask again: " + app.displayName)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    .disabled(!settings.meetingDetection)
                    .opacity(settings.meetingDetection ? 1 : D.opacity.disabled)
                }

                VStack(alignment: .leading, spacing: D.space.sm) {
                    SilkscreenLabel("Start or stop a meeting by hand", weight: .tiny)
                        .silkscreenDecorative()
                    HStack(spacing: D.space.sm) {
                        ForEach(GlobalChord.meetingChoices) { chord in
                            TapeButton(role: .neutral, isLatched: settings.meetingChord == chord,
                                       action: { settings.meetingChord = chord }) {
                                Text(chord.glyphs)
                            }
                            .accessibilityAddTraits(settings.meetingChord == chord ? .isSelected : [])
                        }
                        Spacer(minLength: 0)
                    }
                }

                if let second = settings.effectiveSecondaryLocaleIdentifier {
                    VStack(alignment: .leading, spacing: D.space.sm) {
                        SilkscreenLabel("Meeting language", weight: .tiny)
                            .silkscreenDecorative()
                        HStack(spacing: D.space.sm) {
                            TapeButton(role: .neutral, isLatched: settings.meetingLanguage == .primary,
                                       action: { settings.meetingLanguage = .primary }) {
                                Text(Locale.current.localizedString(forIdentifier: settings.localeIdentifier)
                                     ?? settings.localeIdentifier)
                            }
                            TapeButton(role: .neutral, isLatched: settings.meetingLanguage == .secondary,
                                       action: { settings.meetingLanguage = .secondary }) {
                                Text(Locale.current.localizedString(forIdentifier: second) ?? second)
                            }
                            Spacer(minLength: 0)
                        }
                        Text("The language a meeting starts in. Edict reads the opening in both and changes "
                             + "by itself if the other one is being spoken. A call that mixes the two is "
                             + "written in whichever it opened with, live and after the call.")
                            .typeStyle(D.type.explain)
                            .foregroundStyle(D.color.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                RockerSwitch("Leave out uh and um", isOn: Binding(
                    get: { settings.removeFillers }, set: { settings.removeFillers = $0 }),
                             caption: "Takes \"uh\", \"um\" and \"hmm\" out of meeting lines and imported "
                                    + "transcripts. Dictation never has them.")

                RockerSwitch("Accurate transcript after the call", isOn: Binding(
                    get: { settings.meetingAccuratePass }, set: { settings.meetingAccuratePass = $0 }),
                             caption: "Runs transcribe-meeting over the recording, with speaker labels, "
                                    + "when it is installed. Slow: about 1.5 minutes per 5 of audio.")
            }
        }
    }
}

// MARK: - Login item

/// "Open at login", showing what `SMAppService` reports rather than what the user asked for.
///
/// The switch used to be bound to a `Settings.launchAtLogin` boolean that nothing read — no
/// `SMAppService` call existed anywhere in the app — so it flipped, persisted, and did nothing. What
/// replaces it is not just the missing call: the plate is bound to a getter that reads
/// `SMAppService.mainApp.status`, so if `register()` throws or macOS parks the job in
/// `.requiresApproval`, the plate is already showing the truth on the next frame and the row says why.
///
/// The lit window beside the plate exists because "on" is three states, not two: enabled, registered
/// but awaiting the user's approval in Login Items, and unavailable. A rocker can only be down or up.
struct LoginItemRow: View {

    let loginItem: LoginItem

    var body: some View {
        VStack(alignment: .leading, spacing: D.space.sm) {
            HStack(spacing: D.space.md) {
                Toggle(isOn: binding) {
                    VStack(alignment: .leading, spacing: D.space.xxs) {
                        SilkscreenLabel("Open at login")
                        Text(caption)
                            .typeStyle(D.type.explain)
                            .foregroundStyle(D.color.textSecondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityHidden(true)
                    }
                }
                .toggleStyle(RockerSwitchStyle())
                .disabled(loginItem.isBusy || isUnavailable)
                .accessibilityHint(caption)

                Spacer(minLength: D.space.sm)

                // Fault ink on the chassis, never inside the window: `D.color.alert` is a dark brown in
                // the light appearance and `wellFill` is near-black in both.
                Rectangle()
                    .strokeBorder(D.color.alert, lineWidth: D.border.thin)
                    .frame(width: D.size.troughHeight, height: D.size.troughHeight)
                    .opacity(loginItem.state.isFault ? 1 : 0)
                RecessedWell(fill: .display, radius: D.radius.tight, inset: D.space.xs) {
                    Text(loginItem.state.displayName)
                        .typeStyle(D.type.silkscreen)
                        .foregroundStyle(D.color.displayInk)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(width: D.size.railWidth * 0.62)
                .accessibilityHidden(true)
            }

            if let notice { self.notice(notice) }

            if case .requiresApproval = loginItem.state {
                // The one state Edict cannot resolve on its own: macOS has the job registered and is
                // waiting for the user to switch it on. Saying "on" here would be the old lie again.
                TapeButton("Open Login Items", minWidth: S.keyWidth) {
                    loginItem.openLoginItemsSettings()
                }
                .accessibilityLabel("Open Login Items in System Settings")
            }
        }
        // The user can change this in System Settings while the window is open, so it is re-read every
        // time the pane appears rather than trusted from launch.
        .onAppear { loginItem.refresh() }
    }

    private var binding: Binding<Bool> {
        // The getter reads the *service*, so the plate can only ever show what macOS reports. There is
        // no stored intent anywhere in this row for the two to drift apart.
        Binding(get: { loginItem.state.isOn }, set: { loginItem.set($0) })
    }

    private var isUnavailable: Bool {
        if case .unavailable = loginItem.state { return true }
        return false
    }

    private var caption: String {
        switch loginItem.state {
        case .enabled: "macOS starts Edict when you log in."
        case .disabled: "Start Edict automatically when you log in."
        case .requiresApproval: "Registered, but macOS is waiting for you to switch it on in Login Items."
        case .unavailable(let why): why + "."
        }
    }

    private var notice: String? {
        if let failure = loginItem.failure { return failure }
        if case .unavailable(let why) = loginItem.state {
            return "\(why), so macOS will not manage a login item for it."
        }
        return nil
    }

    private func notice(_ text: String) -> some View {
        HStack(alignment: .top, spacing: D.space.sm) {
            Rectangle()
                .strokeBorder(D.color.alert, lineWidth: D.border.thin)
                .frame(width: D.size.troughHeight, height: D.size.troughHeight)
            Text(text)
                .typeStyle(D.type.explain)
                .foregroundStyle(D.color.alert)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Refine

/// One switch, and the numbers that are the whole reason it is a switch.
///
/// **The copy quotes latency before it describes the feature.** Clean-up is genuinely good — measured
/// excellent on both English and Indonesian — so a section that led with what it does would read as an
/// unqualified improvement, and the user would turn it on and then find that Edict had stopped feeling
/// instant without knowing which setting did it. The cost is 1.0 s warm and 2.9 s cold on a tail that
/// is otherwise 0.15–0.53 s, paid on *every* dictation. That belongs in the first sentence.
///
/// The availability line below the switch is not decoration either: refinement runs on Apple's
/// on-device model, which can be switched off in System Settings or still downloading, and a switch
/// that flips happily while the model it needs is unavailable is the inert-control failure this
/// codebase has already paid for once (see `LoginItemRow`).
private struct RefineSection: View {

    let model: AppModel

    private var settings: Settings { model.settings }

    /// The answer for the *primary* dictation language. The secondary language gets its own answer
    /// when a transcript in it is refined; this line is about the switch, and the switch's common case
    /// is the language the user dictates in by default.
    @State private var availability: RefinerAvailability?

    var body: some View {
        PanelSurface("Refine") {
            VStack(alignment: .leading, spacing: D.space.md) {
                RockerSwitch(
                    "Clean up before inserting",
                    isOn: Binding(
                        get: { settings.refineBeforeInsert },
                        set: { settings.refineBeforeInsert = $0 }
                    ),
                    // `RockerSwitch` truncates its caption at two lines, so the number that decides
                    // this lives there and the rest of the trade is printed below.
                    caption: "Measured on this Mac: 1.0 s once warm, 2.9 s cold — added to every "
                           + "dictation, on top of a wait that is normally under half a second."
                )
                Text("On, a dictation is punctuated and stripped of filler before it reaches your "
                     + "cursor, and Edict stops feeling instant. Off, you can still clean up, "
                     + "bullet-point or summarise any transcript from the log whenever you want it, "
                     + "at no cost to dictation itself.")
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Refinement runs on Apple's on-device model. Nothing is sent anywhere, there is "
                     + "no account and no key, and it works with no network at all — the same as the "
                     + "rest of Edict. It only ever rewrites words you said: it will not add a fact, "
                     + "answer a question in your dictation, or translate.")
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let sentence = availabilitySentence {
                    Text(sentence)
                        .typeStyle(D.type.explain)
                        .foregroundStyle(availabilityIsFault ? D.color.alert : D.color.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                AppToneRows(settings: settings, history: model.history)
            }
        }
        .task(id: settings.localeIdentifier) {
            availability = await model.refinement.refiner.availability(for: settings.localeIdentifier)
        }
    }

    /// Only says something when there is something to say: a supported language on a working model
    /// needs no line, and printing "available" would be a control reporting its own health at the
    /// user for no reason.
    private var availabilitySentence: String? {
        switch availability {
        case .ready, .none: return nil
        case .localeUnsupported(let why), .unavailable(let why): return why
        }
    }

    private var availabilityIsFault: Bool {
        if case .unavailable = availability { return true }
        return false
    }
}

// MARK: - Tone per app

/// One row per app the user actually dictates into, with the tone clean-up uses there.
///
/// Built from history rather than from a list of installed apps: the apps worth a decision are the
/// ones the user dictates into, and the history already knows them, most-used first. An app with a
/// seeded tone that the user never dictates into has nothing to decide, so it is not listed.
struct AppToneRows: View {

    let settings: Settings
    let history: HistoryStore

    static let rowLimit = 8

    var body: some View {
        VStack(alignment: .leading, spacing: D.space.sm) {
            SilkscreenLabel("Tone per app")
            let apps = Self.apps(from: history.transcripts, choices: settings.appToneChoices)
            if apps.isEmpty {
                Text("Apps appear here once you have dictated into them.")
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.textSecondary)
            }
            ForEach(apps, id: \.bundleID) { app in
                HStack(spacing: D.space.sm) {
                    Text(app.name)
                        .typeStyle(D.type.explain)
                        .foregroundStyle(D.color.textPrimary)
                        .frame(width: 140, alignment: .leading)
                        .lineLimit(1)
                    ForEach(AppTone.allCases) { tone in
                        TapeButton(
                            role: .neutral,
                            isLatched: settings.tone(for: app.bundleID) == tone,
                            action: { settings.appToneChoices[app.bundleID] = tone }
                        ) {
                            Text(tone.label)
                        }
                        .accessibilityLabel("\(app.name): \(tone.label)")
                    }
                    Spacer(minLength: 0)
                }
            }
            Text("Formal tidies register for email — in Indonesian, saya and Anda for aku and kamu. "
                 + "Casual keeps chat as spoken. Verbatim never rewrites, even with clean-up on; "
                 + "terminals and code editors start there. Tone only applies while clean-up is on, "
                 + "and it never translates.")
                .typeStyle(D.type.explain)
                .foregroundStyle(D.color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(!settings.refineBeforeInsert)
        .opacity(settings.refineBeforeInsert ? 1 : D.opacity.disabled)
    }

    /// Apps from history, most dictations first, plus any app the user has chosen a tone for.
    static func apps(from transcripts: [Transcript], choices: [String: AppTone]) -> [(bundleID: String, name: String)] {
        var counts: [String: (name: String, count: Int)] = [:]
        for t in transcripts where !t.isImported {
            guard let id = t.targetBundleID else { continue }
            counts[id, default: (t.targetAppName ?? id, 0)].count += 1
        }
        var ordered = counts.sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }
            .prefix(rowLimit)
            .map { (bundleID: $0.key, name: $0.value.name) }
        for id in choices.keys.sorted() where !ordered.contains(where: { $0.bundleID == id }) {
            ordered.append((bundleID: id, name: counts[id]?.name ?? id))
        }
        return ordered
    }
}

// MARK: - Refine a selection

/// The chord that opens the refine popup over text selected in *another* app.
///
/// This section exists as much for discoverability as for configuration. The gesture has no other
/// surface — the popup is summoned from inside somebody else's window, and the menu-bar item cannot
/// offer it, because clicking the menu bar activates Edict and loses the selection the popup is about
/// to replace. So the chord is printed here, in the same keys it is pressed in.
///
/// Live-updating like the dictation key: `DictationController` watches both settings and re-binds the
/// tap, so writing them *is* the change. There is no Apply key.
private struct RefineSelectionSection: View {

    let settings: Settings

    var body: some View {
        PanelSurface("Refine a selection") {
            VStack(alignment: .leading, spacing: D.space.md) {
                RockerSwitch(
                    "Refine selected text",
                    isOn: Binding(
                        get: { settings.refineSelectionEnabled },
                        set: { settings.refineSelectionEnabled = $0 }
                    ),
                    caption: "Select text in any app, press the keys shown below, and pick "
                           + "CLEAN UP, BULLETS or SUMMARY. The selection is replaced in place."
                )
                RockerSwitch(
                    "Spoken commands",
                    isOn: Binding(
                        get: { settings.spokenCommandsEnabled },
                        set: { settings.spokenCommandsEnabled = $0 }
                    ),
                    caption: "Adds key 4, SAY: hold \(settings.hotkey.glyph) and say what to do — "
                           + "\u{201C}make it shorter\u{201D}, \u{201C}terjemahkan ke bahasa Inggris\u{201D}."
                )
                .disabled(!settings.refineSelectionEnabled)
                .opacity(settings.refineSelectionEnabled ? 1 : D.opacity.disabled)

                gesture
                    .disabled(!settings.refineSelectionEnabled)
                    .opacity(settings.refineSelectionEnabled ? 1 : D.opacity.disabled)

                VStack(alignment: .leading, spacing: D.space.sm) {
                    SilkscreenLabel("Choose the keys", weight: .tiny)
                        .silkscreenDecorative()
                    ForEach(RefineChord.allCases) { chord in
                        key(chord)
                    }
                }
                .disabled(!settings.refineSelectionEnabled)
                .opacity(settings.refineSelectionEnabled ? 1 : D.opacity.disabled)

                if let refusal = settings.refineSelectionChord.refusal(dictationKey: settings.hotkey) {
                    Text(refusal)
                        .typeStyle(D.type.explain)
                        .foregroundStyle(D.color.alert)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text(settings.refineSelectionChord.explanation)
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(caveat)
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The live gesture, printed before the picker that sets it: the one thing on this panel that
    /// has to be answerable at a glance.
    ///
    /// It is the same readout the second-language panel uses, for the same reason — keys in a lit
    /// window are the machine's state, and the words beside them are the label for it. The picker
    /// below could not do this job: five latched-or-not rows of key caps read as a menu of five
    /// shortcuts, and the one tell that says which is in force (``TapeButton``'s latch, plus a
    /// three-letter tag) lands in the same glance as the row's own caveat. A user looking straight
    /// at the panel asked what the real shortcut was.
    ///
    /// Empty for a refused chord, which is not a gap: `refusal` is printed below the picker and the
    /// honest readout of a gesture that cannot fire is no keys at all.
    @ViewBuilder private var gesture: some View {
        let presses = settings.refineSelectionChord.presses(dictationKey: settings.hotkey)
        if !presses.isEmpty {
            VStack(alignment: .leading, spacing: D.space.xs) {
                SilkscreenLabel("Press", weight: .tiny)
                    .silkscreenDecorative()
                ForEach(presses) { press in
                    HStack(spacing: D.space.sm) {
                        RecessedWell(fill: .display, radius: D.radius.tight, inset: D.space.xs) {
                            Text(press.keys)
                                .typeStyle(D.type.silkscreen)
                                .foregroundStyle(D.color.displayInk)
                                .lineLimit(1)
                                .fixedSize()
                                // Widened inside the opening, as in `SecondLanguageSection`: a
                                // `minWidth` on the well sizes the frame without sizing the cut.
                                .frame(minWidth: S.chordWidth)
                        }
                        if let note = press.note {
                            Text(note)
                                .typeStyle(D.type.body)
                                .foregroundStyle(D.color.textPrimary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Press \(press.keys)")
                    .accessibilityValue(press.note ?? "")
                }
            }
        }
    }

    /// One row per chord: the keys, whether it is the live one, and — for the one chord that cannot
    /// work on most keyboards — the reason, on the row rather than only in the paragraph below.
    ///
    /// The caveat is on the key itself because that is where the mistake gets made. A user scanning
    /// four rows picks one and stops reading; `Hold 🌐` looks like the friendliest of the four and is
    /// the only one that is silently dead on a Logitech, a Keychron or a Das. It has to say so in the
    /// same glance as its own name.
    private func key(_ chord: RefineChord) -> some View {
        let refused = chord.refusal(dictationKey: settings.hotkey) != nil
        let isLive = chord == settings.refineSelectionChord
        return TapeButton(
            role: .neutral,
            isLatched: isLive,
            minWidth: S.keyWidth,
            action: { settings.refineSelectionChord = chord }
        ) {
            HStack(spacing: D.space.sm) {
                Text(chord.displayName(dictationKey: settings.hotkey))
                if isLive {
                    Text(refused ? "Unavailable" : "Live")
                        .typeStyle(D.type.silkscreenTiny)
                }
                if let caveat = chord.rowCaveat(dictationKey: settings.hotkey) {
                    Spacer(minLength: D.space.sm)
                    Text(caveat)
                        .typeStyle(D.type.silkscreenTiny)
                        .foregroundStyle(D.color.textSecondary)
                }
            }
        }
        .disabled(refused)
        .opacity(refused ? D.opacity.disabled : 1)
        .accessibilityLabel(
            [chord.displayName(dictationKey: settings.hotkey),
             chord.rowCaveat(dictationKey: settings.hotkey)]
                .compactMap(\.self)
                .joined(separator: ", ")
        )
        .accessibilityAddTraits(isLive ? .isSelected : [])
    }

    /// The two things a user has to know before trusting this with their own document, both measured
    /// rather than hedged.
    private var caveat: String {
        """
        Edict reads the selection through Accessibility where the app allows it and with a copy where it does not, and it restores your clipboard afterwards. If it cannot prove the replacement landed, it leaves the refined text on your clipboard and says so rather than writing twice. While the keys are showing, Edict does swallow 1 to 4 and Esc — otherwise pressing 1 would type a 1 over the selection it is about to replace. Nothing is recorded in the log: this is text you already had.
        """
    }
}

// MARK: - Import

/// The two real choices file transcription has: whether Whisper runs it at all, and which of Apple's
/// two models runs it when Whisper does not.
///
/// Worth switches rather than constants because each trade cuts both ways, and worth *saying* rather
/// than hiding: Whisper costs minutes, and the losing side of the Apple trade is the dictionary the
/// user has been curating.
// Internal rather than private so the render harness can rasterise it on its own
// (`MeetingMethodTests.renderWhisperSheets`); nothing outside this file uses it in the app.
struct ImportSection: View {

    let settings: Settings
    /// Called after the watch folder is chosen or cleared, so the watcher follows the setting.
    var onWatchFolderChange: @MainActor () -> Void = {}

    /// Looked up when the pane is drawn, not at launch: the tool can be installed while Edict runs.
    private var whisperToolInstalled: Bool { MeetingTool.locate() != nil }

    /// The folder as the user would recognise it: `~/Recordings`, not `/Users/…/Recordings`.
    static func displayPath(_ path: String, home: String = NSHomeDirectory()) -> String {
        path == home ? "~" : (path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path)
    }

    private var watchRow: some View {
        VStack(alignment: .leading, spacing: D.space.sm) {
            SilkscreenLabel("Watch a folder", weight: .tiny)
                .silkscreenDecorative()
            HStack(spacing: D.space.sm) {
                RecessedWell(fill: .list, inset: D.space.xs) {
                    Text(settings.watchFolderPath.map { Self.displayPath($0) } ?? "No folder")
                        .typeStyle(D.type.body)
                        .foregroundStyle(settings.watchFolderPath == nil ? D.color.textSecondary : D.color.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, D.space.xs)
                }
                TapeButton(settings.watchFolderPath == nil ? "Choose folder" : "Change") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.allowsMultipleSelection = false
                    panel.canCreateDirectories = true
                    panel.prompt = "Watch"
                    panel.message = "Recordings that arrive in this folder from now on are transcribed."
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    settings.setWatchFolder(url)
                    onWatchFolderChange()
                }
                if settings.watchFolderPath != nil {
                    TapeButton("Stop") {
                        settings.setWatchFolder(nil)
                        onWatchFolderChange()
                    }
                    .accessibilityLabel("Stop watching the folder")
                }
            }
            Text("A recording that arrives in this folder is transcribed and filed in History, with "
                 + "the same settings as a file you drop on Edict. Files already in the folder when "
                 + "you choose it are left alone.")
                .typeStyle(D.type.explain)
                .foregroundStyle(D.color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    var body: some View {
        PanelSurface("Import") {
            VStack(alignment: .leading, spacing: D.space.md) {
                watchRow
                SeamDivider(.horizontal)
                RockerSwitch(
                    "Use Whisper with two readers for files",
                    isOn: Binding(
                        get: { settings.importUsesMeetingMethod },
                        set: { settings.importUsesMeetingMethod = $0 }
                    ),
                    caption: "Measured on a 2 h 19 min meeting: about 42 minutes, "
                           + "where Apple's model takes under 3."
                )
                Text(whisperToolInstalled
                     ? "Two Whisper models each read the recording in short pieces and are compared, "
                       + "so words one of them drops or invents get caught, and speakers are "
                       + "labelled A, B, C. It reads meetings and distant voices that Apple's models "
                       + "return almost nothing for. Dictation is not affected."
                     : "The transcribe-meeting tool is not installed on this Mac, so files use "
                       + "Apple's model whatever this switch says.")
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                RockerSwitch(
                    "Use the transcription model for files",
                    isOn: Binding(
                        get: { settings.importUsesGeneralModel },
                        set: { settings.importUsesGeneralModel = $0 }
                    ),
                    // `RockerSwitch` truncates its caption at two lines, so the headline number
                    // lives there and the rest of the trade is printed below.
                    caption: "Measured on a six-minute recording: 4% of words wrong at 66x "
                           + "realtime, against 10% at 15x for the dictation model."
                )
                Text("Off puts imported files on the same model as live dictation, which is the "
                     + "only one your dictionary can hint. Either way the replacement rules still "
                     + "run, and a language the transcription model does not cover — Indonesian "
                     + "among them — falls back on its own.")
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Apple's models do not identify speakers, whichever of the two runs. Only the "
                     + "Whisper method above does.")
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Dictionary

private struct DictionarySection: View {

    let settings: Settings
    let dictionary: DictionaryStore

    var body: some View {
        PanelSurface("Dictionary") {
            VStack(alignment: .leading, spacing: D.space.md) {
                RockerSwitch("Hint the speech model", isOn: bind(\.biasingEnabled),
                             caption: "Sends your terms to the model so it hears them correctly in "
                                    + "the first place. Layer one.")
                RockerSwitch("Replace what it mishears", isOn: bind(\.correctionsEnabled),
                             caption: "Runs your correction pairs over the finished text. Layer two, "
                                    + "and the one that always works.")
                RockerSwitch("Fix capitalisation of terms", isOn: bind(\.termCaseNormalisation),
                             caption: "A term also corrects its own casing wherever it appears.")
                RockerSwitch("Suggest rules from your corrections", isOn: bind(\.suggestRulesFromEdits),
                             caption: "When you retype a word Edict was unsure of, it offers a rule on "
                                    + "the Dictionary page. Nothing is added until you accept it, and "
                                    + "unanswered suggestions are gone when Edict quits.")
                    .disabled(!settings.measureEditRate)
                    .opacity(settings.measureEditRate ? 1 : D.opacity.disabled)
                RockerSwitch("Hint with names on screen", isOn: bind(\.screenBiasing),
                             caption: "Reads the front window through Accessibility as you start "
                                    + "speaking and hints the capitalised names it finds. Nothing it "
                                    + "reads is stored.")
                    .disabled(!settings.biasingEnabled)
                    .opacity(settings.biasingEnabled ? 1 : D.opacity.disabled)

                Stepped(
                    legend: "Hints sent",
                    value: Binding(get: { settings.biasingLimit },
                                   set: { settings.biasingLimit = $0 }),
                    range: Settings.biasingLimitRange,
                    step: 5,
                    unit: "trm"
                )
                .disabled(!settings.biasingEnabled)

                // Deliberately *not* alert ink: 50 is the default, so painting its explanation
                // orange would mean every user sees a warning about a setting they never touched.
                // Alert ink is for faults, and the ceiling is not one.
                Text(biasingNote)
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if dictionary.entries.count > settings.biasingLimit {
                    Text("\(dictionary.entries.count) entries, \(settings.biasingLimit) sent. "
                         + "The rest are still corrected afterwards \u{2014} nothing is ignored.")
                        .typeStyle(D.type.explain)
                        .foregroundStyle(D.color.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var atCeiling: Bool { settings.biasingLimit >= Settings.biasingLimitRange.upperBound }

    /// RECON §5, and the reason the control stops where it does: measured hit rate *degrades* with
    /// list length. A 9-term list fixed "Wispr Flow" and "Obsidian" where a 200-term list fixed
    /// neither, and each term costs ~1.5 ms at analyzer setup on top of a ~65 ms floor.
    private var biasingNote: String {
        atCeiling
            ? "50 is the ceiling, and it is a measured one: longer hint lists make the model worse, "
            + "not better. The entries sent are ranked by how often each has actually fired."
            : "Only the highest-ranked entries are sent. Long hint lists measurably reduce accuracy, "
            + "so the cap stops at 50."
    }

    private func bind(_ path: ReferenceWritableKeyPath<Settings, Bool>) -> Binding<Bool> {
        Binding(get: { settings[keyPath: path] }, set: { settings[keyPath: path] = $0 })
    }
}

// MARK: - Limits

private struct LimitsSection: View {

    let settings: Settings
    let history: HistoryStore

    var body: some View {
        PanelSurface("History") {
            VStack(alignment: .leading, spacing: D.space.md) {
                Stepped(
                    legend: "Keep",
                    value: Binding(get: { settings.historyLimit },
                                   set: { settings.historyLimit = $0 }),
                    range: Settings.historyLimitRange,
                    step: 500,
                    unit: "rec"
                )
                HStack(spacing: D.space.md) {
                    SegmentCounter(.count(history.transcripts.count, unit: "rec"), scale: .small)
                    Text("held now")
                        .typeStyle(D.type.explain)
                        .foregroundStyle(D.color.textSecondary)
                    Spacer(minLength: 0)
                }
                Text("Everything you dictate is kept on this Mac in a plain file until it falls off "
                     + "the end of this limit, or you delete it in the History pane.")
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Edit rate

/// How often a dictation is sent exactly as Edict inserted it.
///
/// **Coverage is printed next to the rate, always.** Some apps expose no readable text, and those
/// dictations are left out of the rate rather than counted as successes — so a rate on its own would
/// overstate how much was actually measured.
private struct EditRateSection: View {

    let settings: Settings
    let history: HistoryStore

    var body: some View {
        PanelSurface("Edit rate") {
            VStack(alignment: .leading, spacing: D.space.md) {
                RockerSwitch(
                    "Measure edits after inserting",
                    isOn: Binding(get: { settings.measureEditRate },
                                  set: { settings.measureEditRate = $0 }),
                    caption: "Reads the field a few times in the 20 seconds after each dictation. "
                           + "Keeps only whether it changed — never the text."
                )
                let week = EditRateReport.summarise(history.transcripts, since: Self.daysAgo(7))
                let month = EditRateReport.summarise(history.transcripts, since: Self.daysAgo(30))
                Text(Self.line("Last 7 days", week.overall))
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.textPrimary)
                Text(Self.line("Last 30 days", month.overall))
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.textPrimary)
                ForEach(Array(month.byApp.prefix(5)), id: \.name) { entry in
                    Text(Self.line("  " + entry.name, entry.rate))
                        .typeStyle(D.type.explain)
                        .foregroundStyle(D.color.textSecondary)
                }
                Text("Zero-edit means the dictation was still in the field word for word the last time "
                     + "it could be seen — including a message sent straight away. Apps whose text "
                     + "cannot be read are left out of the rate, not counted as successes.")
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static func daysAgo(_ days: Int) -> Date {
        Date().addingTimeInterval(-Double(days) * 86_400)
    }

    /// "Last 7 days — 84 % sent unedited (21 of 25 measured, 25 of 31 dictations measurable)".
    static func line(_ label: String, _ rate: EditRate) -> String {
        guard let value = rate.rate else {
            return rate.total == 0
                ? "\(label) — no dictations measured yet"
                : "\(label) — none measurable (\(rate.total) dictation\(rate.total == 1 ? "" : "s"))"
        }
        return "\(label) — \(Int((value * 100).rounded())) % sent unedited "
            + "(\(rate.zeroEdit) of \(rate.measured) measured, \(rate.measured) of \(rate.total) measurable)"
    }
}

// MARK: - Stepped

/// A number with a decrement and an increment key. There is no `Stepper` in this design system and
/// there should not be — the system stepper's tiny stacked arrows are macOS chrome — so this is two
/// icon caps around a seated counter, which is what the hardware would have.
private struct Stepped: View {

    let legend: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int
    let unit: String

    var body: some View {
        HStack(spacing: D.space.sm) {
            SilkscreenLabel(legend)
                .silkscreenDecorative()
            Spacer(minLength: D.space.xs)
            TapeButton(role: .neutral, size: .icon) { nudge(-step) } label: {
                Text("\u{2212}")
            }
            .disabled(value <= range.lowerBound)
            .accessibilityLabel("Decrease \(legend)")

            SegmentCounter(.count(value, unit: unit), scale: .small)

            TapeButton(role: .neutral, size: .icon) { nudge(step) } label: {
                Text("+")
            }
            .disabled(value >= range.upperBound)
            .accessibilityLabel("Increase \(legend)")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(legend)
        .accessibilityValue("\(value)")
    }

    /// Snaps to the step grid rather than adding blindly, so a value loaded from disk (or clamped by
    /// the setter) does not leave the control permanently off-grid.
    private func nudge(_ delta: Int) {
        let target = delta > 0
            ? ((value / step) + 1) * step
            : ((value + step - 1) / step - 1) * step
        value = min(max(target, range.lowerBound), range.upperBound)
    }
}

// Everything below here is preview and render-harness scaffolding, and it is behind `#if DEBUG` for
// one reason: the fixture enums are `public` so an out-of-tree render harness can link them, which
// also means they cannot be dead-stripped. They were 588 symbols of the shipped binary. The `#Preview`
// blocks are gated with them because they reference the fixtures — gating a fixture enum on its own
// stops the file compiling in release, which is why all six files had to change together.
//
// Tests and the render harness both build the library in debug, so every reference in Tests/ keeps
// working. Nothing here has any behavioural effect on the app.
#if DEBUG
// MARK: - Render fixtures

/// Sheets for the offscreen renderer, covering the second-language panel and the live language
/// indicator in both languages.
///
/// A parallel of `PreviewFixtures` rather than an addition to it, for the same reason
/// `ImportPreviewFixtures` is: `MainWindow.swift` — where `PreviewFixtures` lives — is not this
/// agent's file to edit. These sheets belong in `PreviewFixtures.renderSheets()` eventually.
@MainActor
public enum DualLocaleFixtures {

    /// Placeholder microphones for the settings sheets, never the rendering machine's own.
    static let microphones = [
        MicrophoneDevice(uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", isBuiltIn: true),
        MicrophoneDevice(uid: "contoso-usb-mic", name: "Contoso USB Microphone", isBuiltIn: false),
    ]

    /// A model in the middle of an utterance, in one of the two languages.
    ///
    /// Reaches for the same `apply(_:)` entry points `DictationController` uses, so a rendered state
    /// is a state the app can actually be in — a fixture that set the fields directly could paint a
    /// combination the controller never produces.
    public static func recording(secondary: Bool,
                                 secondaryReady: Bool = true,
                                 text: String? = nil) -> AppModel {
        let model = PreviewFixtures.model()
        model.apply(secondaryLocaleReady: secondaryReady)
        let identifier = secondary
            ? (model.settings.effectiveSecondaryLocaleIdentifier ?? model.settings.localeIdentifier)
            : model.settings.localeIdentifier
        model.apply(activeLocale: identifier, isSecondary: secondary)
        model.apply(phase: .listening)
        let spoken = text ?? (secondary
            ? "Tolong kirimkan draf itu sebelum rapat"
            : "Send the draft over before the meeting")
        model.apply(committed: spoken, volatile: " sore")
        return model
    }

    /// A model whose second language is configured but which the engine could not prepare.
    public static func notReady() -> AppModel {
        let model = PreviewFixtures.model()
        model.apply(secondaryLocaleReady: false)
        return model
    }

    /// The refused pair: Option as the language key while Right Option *is* the dictation key.
    public static func collided() -> AppModel {
        let model = PreviewFixtures.model()
        model.settings.hotkey = .rightOption
        model.settings.secondaryLocaleModifier = .option
        model.apply(secondaryLocaleReady: true)
        return model
    }

    /// Both trays on the same language, so the extra key has nothing to switch to.
    public static func sameLanguage() -> AppModel {
        let model = PreviewFixtures.model()
        model.settings.secondaryLocaleIdentifier = model.settings.localeIdentifier
        model.apply(secondaryLocaleReady: true)
        return model
    }

    /// - Parameter locales: the transcriber's supported locales, which the harness has to `await`
    ///   before rendering — an offscreen rasteriser cannot wait on a view's own `.task`.
    public static func renderSheets(locales: [Locale] = []) -> [PreviewFixtures.RenderSheet] {
        // Panel width plus the deck gutter the settings column pads with, so the sheet frames the
        // panel the way the window does.
        let panel = CGSize(width: S.column, height: 640)
        // The refine panel is the tallest of these: the live-gesture readout, five chord rows and
        // two paragraphs, and the default's paragraph is the longest of the five because it has two
        // chords to explain. The readout is up to two lit rows under their own legend.
        let refinePanel = CGSize(width: S.column, height: 960)
        let hud = CGSize(width: D.size.hudSize.width + D.space.lg,
                         height: D.size.hudSize.height + D.size.waveformHeight + D.space.lg)

        func sheet(_ id: String, _ size: CGSize, _ view: some View) -> PreviewFixtures.RenderSheet {
            PreviewFixtures.RenderSheet(
                id: id,
                size: size,
                view: AnyView(
                    view
                        .frame(width: size.width, height: size.height, alignment: .top)
                        .background(D.surface.deckPaint)
                )
            )
        }

        func section(_ model: AppModel) -> some View {
            SecondLanguageSection(model: model, locales: locales)
                .padding(D.space.md)
        }

        func panelHUD(_ model: AppModel) -> some View {
            HUDContent(model: model, meter: model.levelMeter)
                .padding(D.space.sm)
        }

        func refineSelection(_ model: AppModel) -> some View {
            RefineSelectionSection(settings: model.settings)
                .padding(D.space.md)
        }

        func newPanels(_ configure: (Settings) -> Void) -> some View {
            let model = PreviewFixtures.model()
            configure(model.settings)
            return VStack(alignment: .leading, spacing: D.space.md) {
                ShortcutsSection(settings: model.settings)
                MicrophoneSection(settings: model.settings, preloadedDevices: microphones)
                SendingSection(settings: model.settings, history: model.history)
                MeetingsSection(settings: model.settings)
            }
            .padding(D.space.md)
        }

        func laterPanels() -> some View {
            let model = PreviewFixtures.model()
            model.settings.watchFolderPath = NSHomeDirectory() + "/Recordings"
            return VStack(alignment: .leading, spacing: D.space.md) {
                BehaviourSection(model: model)
                MeetingsSection(settings: model.settings)
                ImportSection(settings: model.settings)
            }
            .padding(D.space.md)
        }

        func instructions(_ fingerprint: String?) -> some View {
            let text = TextRefiner.instructionsText(for: .cleanUp, tone: .neutral)
            return InsertedRefinement(
                record: RefinementRecord(
                    action: .cleanUp,
                    text: "Send the revised quote to Northwind by Thursday.",
                    duration: 1.1,
                    instructionsFingerprint: fingerprint ?? CleanUpCheck.fingerprint(of: text)
                ),
                showsInstructions: true
            )
            .padding(D.space.md)
        }

        return [
            // Spoken marks, fillers and the watch folder, and the history pane's "what the model
            // was told" — once as the true record and once where the wording has changed since.
            sheet("settings-new-later", CGSize(width: S.column, height: 2_300), laterPanels()),
            sheet("settings-new-instructions", CGSize(width: S.column, height: 1_500), instructions(nil)),
            sheet("settings-new-instructions-changed", CGSize(width: S.column, height: 1_500), instructions("000000000000")),
            // The panels added for the comparison work, as shipped and with everything chosen. The
            // second has a remembered microphone that is unplugged, so its row's fallback shows.
            sheet("settings-new-defaults", CGSize(width: S.column, height: 1_800), newPanels { _ in }),
            sheet("settings-new-chosen", CGSize(width: S.column, height: 1_800), newPanels { settings in
                settings.redoChord = .controlOptionR
                settings.mixedLanguageDictation = true
                settings.quietOtherAudio = .lower
                settings.microphonePriority = ["contoso-usb-mic", "northwind-headset"]
                settings.sendPhraseEnabled = true
                settings.meetingIgnoredApps = [.whatsapp]
                settings.meetingLanguage = .secondary
            }),
            sheet("settings-new-no-second-language", CGSize(width: S.column, height: 1_800), newPanels { settings in
                settings.secondaryLocaleEnabled = false
            }),
            sheet("second-language", panel, section(ready())),
            sheet("second-language-collision", panel, section(collided())),
            sheet("second-language-same", panel, section(sameLanguage())),
            sheet("second-language-not-ready", panel, section(notReady())),
            sheet("second-language-off", panel, section(disabled())),
            // Taller than `panel`: the dual-pass block sits below the prose and the whole point of
            // rendering it is to read the copy.
            sheet("second-language-dual-off", CGSize(width: S.column, height: 1_020), section(ready())),
            sheet("second-language-dual-on", CGSize(width: S.column, height: 1_120), section(dualPassOn())),
            sheet("hud-primary", hud, panelHUD(recording(secondary: false))),
            sheet("hud-secondary", hud, panelHUD(recording(secondary: true))),
            // Taller than it was: the refine-selection panel was added below the refine panel, and a
            // sheet cropped above the thing being proved proves nothing.
            sheet("settings-column", CGSize(width: S.column, height: 2_560),
                  SettingsWindow(model: PreviewFixtures.model(), unbounded: true, locales: locales,
                                 devices: DualLocaleFixtures.microphones)),
            // Taller than `panel`: the picker grew a fifth row and the two prose blocks under it are
            // the whole reason these sheets exist. A sheet cropped above the copy proves nothing.
            // `-default` is the sheet to read for the new gesture: it has to make plain, in one
            // glance, that 🌐/ and ⌃⌘/ are one setting rather than two.
            sheet("refine-selection-default", refinePanel, refineSelection(PreviewFixtures.model())),
            sheet("refine-selection-slash", refinePanel, refineSelection(commandOptionSlashChord())),
            // The one configuration where the default's row would print two chords and mean one:
            // Globe dictates, so only the alias can fire, and the row has to say which.
            sheet("refine-selection-globe-dictates", refinePanel, refineSelection(globeIsTheDictationKeyWithDefault())),
            sheet("refine-selection-discrete", refinePanel, refineSelection(discreteChord())),
            // The row that has to read as a caveat rather than as a feature.
            sheet("refine-selection-fn", refinePanel, refineSelection(globeQualifier())),
            sheet("refine-selection-refused", refinePanel, refineSelection(globeIsTheDictationKey())),
            sheet("refine-selection-off", refinePanel, refineSelection(refineOff())),
        ]
    }

    /// The ordinary, working configuration: shortcut on, Indonesian prepared.
    private static func ready() -> AppModel {
        let model = PreviewFixtures.model()
        model.apply(secondaryLocaleReady: true)
        return model
    }

    /// The same panel with the file-import dual pass switched on, which is the state that has to be
    /// read most carefully: it is the one where the copy has to say what the switch actually does
    /// without implying the model recognises a language.
    private static func dualPassOn() -> AppModel {
        let model = ready()
        model.settings.importDualPass = true
        return model
    }

    /// The previous default, chosen by hand — the population the migration note is about. Rendered
    /// because its paragraph now has to warn about Alfred without contradicting the row above it.
    private static func commandOptionSlashChord() -> AppModel {
        let model = ready()
        model.settings.refineSelectionChord = .commandOptionSlash
        return model
    }

    /// A discrete chord chosen, so the explanation line under the keys is the other one.
    private static func discreteChord() -> AppModel {
        let model = ready()
        model.settings.refineSelectionChord = .optionCommandR
        return model
    }

    /// The demoted `fn` gesture, deliberately chosen on a keyboard-agnostic dictation key so the row
    /// is *live* rather than refused. This is the sheet to read: it is the only chord that can be
    /// selected, look healthy and still never fire, so the picker has to say "Apple keyboards only"
    /// on the row and say why underneath.
    private static func globeQualifier() -> AppModel {
        let model = ready()
        model.settings.refineSelectionChord = .fnThenDictationKey
        return model
    }

    /// Globe as the dictation key with the *default* chord selected. Nothing is refused here — the
    /// `⌃⌘/` half still fires — but `fn + /` cannot, so the row tag has to change rather than promise
    /// a chord that is busy holding a recording open.
    private static func globeIsTheDictationKeyWithDefault() -> AppModel {
        let model = ready()
        model.settings.hotkey = .fn
        model.settings.refineSelectionChord = .fnSlash
        return model
    }

    /// The one refusal this picker can produce: Globe cannot qualify Globe. The row goes dead and the
    /// panel says why, rather than storing a chord that could never fire.
    private static func globeIsTheDictationKey() -> AppModel {
        let model = ready()
        model.settings.hotkey = .fn
        model.settings.refineSelectionChord = .fnThenDictationKey
        return model
    }

    private static func refineOff() -> AppModel {
        let model = ready()
        model.settings.refineSelectionEnabled = false
        return model
    }

    private static func disabled() -> AppModel {
        let model = PreviewFixtures.model()
        model.settings.secondaryLocaleEnabled = false
        return model
    }
}

// MARK: - Previews

#Preview("Second language") {
    SecondLanguageSection(model: PreviewFixtures.model(), locales: [])
        .padding(D.space.md)
        .background(D.surface.deckPaint)
}

#Preview("Second language — refused") {
    VStack(spacing: D.space.md) {
        SecondLanguageSection(model: DualLocaleFixtures.collided(), locales: [])
        SecondLanguageSection(model: DualLocaleFixtures.sameLanguage(), locales: [])
    }
    .padding(D.space.md)
    .background(D.surface.deckPaint)
}

#Preview("Settings — light") {
    SettingsWindow(model: PreviewFixtures.model())
}

#Preview("Settings — dark") {
    SettingsWindow(model: PreviewFixtures.model())
        .preferredColorScheme(.dark)
}
#endif
