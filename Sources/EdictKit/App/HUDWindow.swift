import AppKit
import Foundation
import Observation
import SwiftUI

// MARK: - HUDPanel

/// The floating recording panel's window.
///
/// `canBecomeKey` and `canBecomeMain` are hard `false`, and that is the single most important line
/// in this file. The whole point of Edict is to put text into the app the user is *already* typing
/// in; a HUD that takes key focus moves the focused AX element to itself, and the injection ladder
/// then inserts the transcript into a panel that has no text field. Every other property here —
/// `.nonactivatingPanel`, `isFloatingPanel`, `ignoresMouseEvents` — is defence in depth around the
/// same requirement.
final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Metrics

/// The HUD's geometry, written as relationships to tokens rather than as numbers, so a token change
/// moves the panel with it. The same shape `RefinePopupMetrics` takes, and for the same reason: this
/// panel is a fixed size and nothing in it scrolls or scales, so anything put inside it has to be
/// measured against it, and that arithmetic has to be somewhere a reader can check.
enum HUDMetrics {

    /// The panel window. Width from the token; height is the token height plus one waveform strip,
    /// because the HUD carries a live-text line that `D.size.hudSize` does not account for. Composed
    /// from tokens rather than measured by eye.
    static var panelSize: CGSize {
        CGSize(width: D.size.hudSize.width,
               height: D.size.hudSize.height + D.size.waveformHeight)          // 360 x 140
    }

    /// The width available to content: the panel, less `HUDContent`'s shadow padding and
    /// `PanelSurface`'s inset.
    static var contentWidth: CGFloat {
        panelSize.width - (D.space.xs + D.space.panelInset) * 2                // 328
    }

    /// The width a notice sentence actually wraps at, inside its well.
    static var noticeTextWidth: CGFloat { contentWidth - D.space.wellInset * 2 }   // 312

    /// How many lines a notice sentence is allowed before it truncates.
    ///
    /// Measured, not chosen. The panel is a fixed 140 pt and nothing in it scrolls, so the budget is
    /// arithmetic: 140 − 2×`D.space.xs` − 2×`D.space.panelInset` leaves 108 pt of content, and after
    /// an 11 pt `silkscreenTiny` label, `D.space.sm`, and 2×`D.space.wellInset` there are 73 pt of
    /// text. `D.type.explain` measures 14 pt a line with 3 pt of `lineSpacing` between, so four lines
    /// is 65 pt and five would be 82. Measured with CoreText at `noticeTextWidth`: every sentence
    /// `AppModel.notice(for:appName:keptInHistory:)` can produce takes two lines at any real
    /// application name — "Microsoft Visual Studio Code — Insiders" included. The margin past that is
    /// wide: an unbroken 60-character run of capital Ws still lands inside four lines (65 is where it
    /// tips into five), and a name with spaces in it holds to four up to about 85 characters. So an
    /// `NSRunningApplication.localizedName` truncates the tail of this sentence only if it is longer
    /// than any this project has seen. `NoticeLayoutTests` re-measures all of it.
    ///
    /// The one string that can exceed four lines is an `.error` sentence, several of which end in an
    /// unbounded framework message. It truncates here. The phase stays `.error` until CLEAR, so the
    /// same message is still in the status channel, which offers the whole of it as a tooltip
    /// wherever there is a pointer — which is not here, because this panel ignores mouse events.
    static let noticeLines = 4
}

// MARK: - HUDWindowController

/// Shows and hides the recording HUD in step with `AppModel.phase` and `AppModel.notice`, honouring
/// `Settings.showHUD`.
@MainActor
public final class HUDWindowController {

    /// Distance from the bottom of the screen's visible frame. `xxl` puts it clear of the Dock in
    /// its default position without floating in the middle of the user's work.
    private static var bottomInset: CGFloat { D.space.xxl }

    private let model: AppModel
    private var panel: HUDPanel?
    private var isObserving = false

    public init(model: AppModel) {
        self.model = model
    }

    // MARK: Lifecycle

    /// Begin tracking `phase`, `notice` and `showHUD`. Called once from the app delegate.
    public func start() {
        guard !isObserving else { return }
        isObserving = true
        observe()
        synchronise()
    }

    public func stop() {
        isObserving = false
        dismiss()
    }

    /// `withObservationTracking` is one-shot, so the handler re-arms itself. It fires synchronously
    /// inside the mutation, hence the hop.
    private func observe() {
        withObservationTracking {
            _ = model.phase
            _ = model.notice
            _ = model.settings.showHUD
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isObserving else { return }
                self.synchronise()
                self.observe()
            }
        }
    }

    private func synchronise() {
        // Still gated on `showHUD`, notice or no notice: a user who switched the HUD off has asked
        // for no panel over their work, and a dictation that did not land is not a licence to put one
        // there anyway. That user is told in the menu-bar popover instead, which prints
        // `AppModel.lastNotice` and stays until the next dictation.
        let wanted = model.settings.showHUD && Self.shouldShow(phase: model.phase, notice: model.notice)
        if wanted {
            present()
        } else {
            dismiss()
        }
    }

    /// Visible for the whole utterance, including the finalize and inject tail — those are the
    /// seconds when the user most wants to know something is still happening — and then for as long
    /// as a terminal notice is up.
    ///
    /// The notice is checked first because it is raised at exactly the moment the phase stops
    /// justifying a panel: `DictationController.complete` calls `AppModel.finished(transcript:)`, which
    /// raises it, one statement before it sets `.idle`. Without it the panel is taken away in the same
    /// frame the app has something to say, which is the whole of the failure this answers. `.idle` and
    /// `.error` therefore keep the `false` they always had — the notice, not the phase, is what holds
    /// the panel open past the end of an utterance.
    ///
    /// `internal` and taking both values rather than reading the model, so the rule is testable: a
    /// panel needs a window server, but which state deserves one is arithmetic. `NoticeSurfaceTests`
    /// drives it.
    static func shouldShow(phase: DictationPhase, notice: DictationNotice?) -> Bool {
        if notice != nil { return true }
        switch phase {
        case .arming, .listening, .transcribing, .refining, .injecting: return true
        case .idle, .error: return false
        }
    }

    // MARK: Window

    private func present() {
        let panel = panel ?? makePanel()
        self.panel = panel
        position(panel)
        // `orderFrontRegardless`, never `makeKeyAndOrderFront`: the latter would activate Edict and
        // pull focus away from the app the transcript is destined for.
        panel.orderFrontRegardless()
    }

    private func dismiss() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> HUDPanel {
        let panel = HUDPanel(
            contentRect: NSRect(origin: .zero, size: HUDMetrics.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.worksWhenModal = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false          // the shadow is drawn in SwiftUI from `D.shadow.hud`
        panel.isMovableByWindowBackground = false
        panel.animationBehavior = .utilityWindow
        // Follows the user across spaces and over full-screen apps, and stays out of Cmd-` cycling.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        // Nothing in the HUD is interactive. Passing clicks straight through means it can never
        // intercept a click meant for the editor underneath it.
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.setAccessibilityLabel("Edict recording status")

        let host = NSHostingView(rootView: HUDContent(model: model, meter: model.levelMeter))
        host.frame = NSRect(origin: .zero, size: HUDMetrics.panelSize)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        return panel
    }

    /// Bottom-centre of whichever screen holds the pointer — the screen the user is working on.
    /// `NSScreen.main` would be wrong: it follows the key window, and Edict deliberately has none.
    private func position(_ panel: HUDPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }

        let size = HUDMetrics.panelSize
        let origin = NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.minY + Self.bottomInset
        )
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
    }
}

// MARK: - The live language indicator

extension AppModel {

    /// What `LanguageTag` should print while an utterance is in flight, or `nil` when nothing is.
    ///
    /// Declared here rather than on `AppModel` itself only because `AppModel.swift` is not this
    /// agent's file to edit; it belongs beside `lampMode` and `statusCondition`, which are the same
    /// kind of thing — a published model value shaped for one design component so no view re-derives
    /// it. Move it there when the files next merge.
    struct LanguageTagContent: Sendable, Hashable {
        /// The two letters (or the full tag) the readout prints.
        let code: String
        /// The language's name, for VoiceOver and the tooltip.
        let spoken: String
        /// True when the modifier chose this language. Not currently drawn — the *code* is the
        /// signal, and a second visual channel for "this is the unusual one" would be the coloured
        /// badge the spec rules out — but carried so a future affordance does not need a new seam.
        let isSecondary: Bool
    }

    /// Live only. A tag that is lit at idle is panel nomenclature; a tag that lights up when
    /// recording starts is an instrument. The idle case is already covered in words by `statusLine`,
    /// which names the modifier and the language it selects.
    var languageTag: LanguageTagContent? {
        guard phase.isActive, let identifier = activeLocaleIdentifier else { return nil }
        return LanguageTagContent(
            code: Self.tagCode(for: identifier,
                               primary: settings.localeIdentifier,
                               secondary: settings.effectiveSecondaryLocaleIdentifier),
            spoken: Locale.current.localizedString(forIdentifier: identifier) ?? identifier,
            isSecondary: activeLocaleIsSecondary
        )
    }

    /// Two letters normally; the whole tag when two letters could not tell the two languages apart.
    ///
    /// `EN` and `ID` are the fastest possible read (see `LanguageTag`), but they are only a read at
    /// all while the two configured languages differ in their *language* subtag. A user who sets
    /// `en-US` against `en-GB` would otherwise get `EN` for both — a live indicator that indicates
    /// nothing, which is worse than none, because it looks like it is working.
    static func tagCode(for identifier: String, primary: String, secondary: String?) -> String {
        guard let secondary, badge(secondary) == badge(primary) else { return badge(identifier) }
        // Hyphenated, always: the framework hands back `id_ID` and Edict stores `id-ID`, and a
        // readout that prints an underscore one day and a hyphen the next reads as a bug.
        return identifier.replacingOccurrences(of: "_", with: "-")
    }
}

// MARK: - HUDContent

/// The HUD's contents: record lamp, status, elapsed counter, live level, and the live text with a
/// visually distinct volatile tail — or, once the utterance is over, one sentence saying it did not
/// land.
struct HUDContent: View {

    let model: AppModel
    /// Passed explicitly rather than read off `model`, so it is obvious that this 60 Hz path does
    /// not go through observation.
    let meter: LevelMeter

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        PanelSurface(material: .plastic, radius: D.radius.bezel, inset: D.space.panelInset) {
            // A notice takes the whole panel rather than being squeezed in as a fourth row. There is
            // no room for it under the other three — the panel is a fixed 140 pt and the sentence
            // needs 73 of them, which is the arithmetic in `HUDMetrics.noticeLines` — and the rows it
            // would sit under are all describing an utterance that has ended anyway: a frozen
            // waveform over a counter reset to zero.
            if let notice = model.notice {
                noticeContent(notice)
            } else {
                VStack(alignment: .leading, spacing: D.space.sm) {
                    instrumentRow
                    levelStrip
                    liveTextWell
                }
            }
        }
        .shadow(D.shadow.hud)
        .padding(D.space.xs)
        .transition(.opacity)
        .animation(D.motion.hud, value: model.phase)
        .animation(D.motion.hud, value: model.notice)
    }

    // MARK: The notice

    /// A finished utterance that did not end up where it was aimed.
    ///
    /// The sentence sits in a `.list` well rather than straight on the plastic, and that is
    /// legibility rather than decoration: `RefinePopupView.failure` records the measurement —
    /// `D.color.alert` is `#76400C` in the light appearance and was unreadable on matte black
    /// plastic, which is what `.plastic` is in *both* appearances — and a `.list` well is the one
    /// ground in the system that tracks the appearance. This panel is the same material, so it takes
    /// the same fix.
    ///
    /// A fixed `width:` rather than `maxWidth: .infinity`, so the sentence wraps at the width
    /// `HUDMetrics.noticeLines` was measured at instead of at whatever the panel happens to offer.
    private func noticeContent(_ notice: DictationNotice) -> some View {
        VStack(alignment: .leading, spacing: D.space.sm) {
            SilkscreenLabel(notice.label, weight: .tiny)
                .silkscreenDecorative()
            RecessedWell(fill: .list, radius: D.radius.well, inset: D.space.wellInset) {
                Text(notice.sentence)
                    .typeStyle(D.type.explain)
                    .foregroundStyle(D.color.alert)
                    .lineLimit(HUDMetrics.noticeLines)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: HUDMetrics.contentWidth, alignment: .leading)
        // One utterance, one thing said about it: the printed label is hidden above and the sentence
        // carries the whole meaning.
        .accessibilityElement(children: .combine)
        .accessibilityLabel(notice.sentence)
    }

    // MARK: rows

    /// Lamp, language, status, elapsed — in that order, and the language is second on purpose.
    ///
    /// Beside the record lamp is the one place the eye is already going: the lamp is what tells the
    /// user recording started, so the language rides the same glance. Putting it at the trailing end
    /// beside the counter would make it a number among numbers, and it would be read after the fact
    /// or not at all — which is the same as not having it, because the whole value of this tag is
    /// that it is seen *before* the sentence is finished.
    private var instrumentRow: some View {
        HStack(spacing: D.space.sm) {
            RecordLamp(model.lampMode, fitting: .compact)
            if let language = model.languageTag {
                LanguageTag(language.code, spoken: language.spoken, compact: true)
            }
            StatusReadout(model.statusCondition, compact: true)
            Spacer(minLength: D.space.xs)
            // During refinement the counter switches to the *refinement's* clock rather than the
            // speech clock. It is the same question — how long has this been going — and it is the
            // only moving thing on the HUD in a phase that lasts 1–3 s while the waveform is frozen.
            // Reading it as speech seconds is not a risk: the channel immediately to its left says
            // "Refining", and it starts again from zero. Apple's framework reports no progress
            // fraction, so a bar here would be invented; a climbing counter is the true version.
            SegmentCounter(
                .elapsed(model.phase == .refining ? model.refineElapsed : model.elapsed),
                scale: .tiny,
                seated: false
            )
        }
    }

    /// The level display.
    ///
    /// DESIGN-COMPONENTS §5 specifies a horizontal level *trough* here rather than the full
    /// `VUMeter` (which is 232×84 and would leave no room for the text). That component does not
    /// exist yet, so this uses `Waveform` — the other horizontal display-well level component —
    /// at the same height. Swap it for `LevelTrough` when it lands.
    private var levelStrip: some View {
        // The one place the 60 Hz path is driven: `advance(to:)` is main-actor, touches no SwiftUI
        // state, and returns the frame instead of publishing it, so not one view invalidation
        // happens per frame (DESIGN-COMPONENTS §2).
        TimelineView(
            .animation(minimumInterval: D.motion.needleTickInterval, paused: !isLive)
        ) { context in
            let frame = isLive ? meter.advance(to: context.date) : meter.frame
            Waveform(
                level: frame,
                isLive: isLive,
                isTranscribing: model.phase == .transcribing
                    || model.phase == .refining
                    || model.phase == .injecting
            )
        }
        .frame(height: D.size.waveformHeight)
    }

    private var liveTextWell: some View {
        RecessedWell(fill: .display, radius: D.radius.tight, inset: D.space.xs) {
            Text(styledLiveText)
                .typeStyle(D.type.caption)
                .lineLimit(2)
                .truncationMode(.head)      // the tail is where the newest words are
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(reduceMotion ? nil : D.motion.readout, value: model.liveText)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: text

    private var isLive: Bool { model.phase.isCapturing }

    /// Committed text in display ink; the volatile tail dimmed and italic.
    ///
    /// Built as an `AttributedString` rather than two concatenated `Text`s so the run styling is
    /// data, not view modifiers — which is also what lets the whole thing animate as one string.
    /// RECON §4: the tail is frequently wrong mid-word and occasionally disagrees with the final,
    /// so it must never look like settled text.
    private var styledLiveText: AttributedString {
        var committed = AttributedString(model.committedText)
        committed.foregroundColor = D.color.displayInk

        var tail = AttributedString(model.volatileText)
        tail.foregroundColor = D.color.displayInk.opacity(D.opacity.ghost)
        tail.inlinePresentationIntent = .emphasized

        let combined = committed + tail
        // A microphone that is delivering nothing outranks everything else this well could say:
        // there is no text to show, and "Speak now" over a dead input is the app lying. Full ink,
        // not ghosted — this is the one line here that is a statement rather than a prompt.
        if model.phase.isCapturing, let warning = model.microphoneHealth.warning {
            var sentence = AttributedString(warning)
            sentence.foregroundColor = D.color.displayInk
            return sentence
        }
        if combined.characters.isEmpty {
            var placeholder = AttributedString(Self.placeholder(
                phase: model.phase,
                locked: model.recordingLocked,
                stopGlyph: model.settings.hotkey.glyph,
                languageReason: model.activeLocaleReason
            ))
            placeholder.foregroundColor = D.color.displayInk.opacity(D.opacity.ghost)
            return placeholder
        }
        return combined
    }

    /// What the empty text well says. Static and pure so the wording is tested rather than read.
    ///
    /// `.arming` used to say "Listening…", which was the one thing it was not: that phase is the
    /// gap between the key going down and the first samples arriving, and on a Bluetooth microphone
    /// it is long enough to lose a word to.
    static func placeholder(
        phase: DictationPhase,
        locked: Bool,
        stopGlyph: String,
        languageReason: String?
    ) -> String {
        switch phase {
        case .arming:
            return "Opening the microphone\u{2026}"
        case .listening:
            if locked { return "Locked on. Press \(stopGlyph) again to stop." }
            if let languageReason { return "Speak now \u{00B7} \(languageReason)" }
            return "Speak now"
        case .transcribing: return "Finishing\u{2026}"
        case .refining: return "Cleaning up\u{2026}"
        case .injecting: return "Inserting\u{2026}"
        case .idle, .error: return ""
        }
    }
}
