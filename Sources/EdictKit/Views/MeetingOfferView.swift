import SwiftUI

// MARK: - Metrics

enum MeetingOfferMetrics {
    /// The panel's width: the HUD's, because both are Edict's own hardware appearing over somebody
    /// else's window, and the longest key legend ("Don't ask for Microsoft Teams") has to fit on one
    /// cap without the panel growing per app.
    static var panelWidth: CGFloat { D.size.hudSize.width }                     // 360

    /// Inside the shadow padding and the panel's own inset.
    static var contentWidth: CGFloat {
        panelWidth - (D.space.xs + D.space.panelInset) * 2                      // 328
    }
}

// MARK: - Offer

/// "Record this meeting?" — the small panel detection puts up when a call starts.
///
/// Content only: the app layer hosts it in a non-activating `NSPanel`, so it never takes focus
/// away from the call. Matte black plastic and a bezel radius, like the HUD and the refine popup.
///
/// ## Where the red is
///
/// The panel's one lamp sits on the RECORD key and is *armed*: the slow breath that everywhere
/// else in Edict means "ready, waiting for you". That is what draws the eye to the answer the
/// panel is asking for. It is not red lettering and it does not blink, for two reasons that are
/// both rules of the design system: red belongs to the record lamp alone, and a hard red blink is
/// what every recorder uses for "recording now" — the one thing this panel must not say, since
/// nothing is recording yet. The header carries no lamp, so the panel still has exactly one.
///
/// "Don't ask for …" is small print, not a key. It is the answer least often wanted and the only
/// one that changes a setting, so it should be findable and never the largest thing on the panel.
public struct MeetingOfferView: View {

    private let app: MeetingApp
    private let onRecord: () -> Void
    private let onNotNow: () -> Void
    private let onNeverForApp: () -> Void

    public init(
        app: MeetingApp,
        onRecord: @escaping () -> Void,
        onNotNow: @escaping () -> Void,
        onNeverForApp: @escaping () -> Void
    ) {
        self.app = app
        self.onRecord = onRecord
        self.onNotNow = onNotNow
        self.onNeverForApp = onNeverForApp
    }

    public var body: some View {
        MeetingFloatingPanel(label: "Meeting", lamp: nil) {
            RecessedWell(fill: .list, inset: D.space.wellInset) {
                VStack(alignment: .leading, spacing: D.space.xxs) {
                    Text("Record this \(callNoun)?")
                        .typeStyle(D.type.bodyEmphasis)
                        .foregroundStyle(D.color.textPrimary)
                    Text("Nothing is recording yet.")
                        .typeStyle(D.type.explain)
                        .foregroundStyle(D.color.textSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: D.space.sm) {
                TapeButton(role: .record, minWidth: D.size.buttonHeight * 4, action: onRecord) {
                    HStack(spacing: D.space.xs) {
                        // The deck's full-size lamp, not the compact one the HUD uses: on a
                        // panel in the corner of a screen it is the only thing that moves.
                        RecordLamp(.armed)
                            .accessibilityHidden(true)
                        Text("Record")
                    }
                }
                .accessibilityLabel("Record this meeting")
                TapeButton("Not now", action: onNotNow)
                Spacer(minLength: 0)
            }

            MeetingOfferSmallPrint("Don't ask for \(app.displayName)", action: onNeverForApp)
                .help("Edict will stop offering to record when \(app.displayName) starts a call. "
                      + "Recording by hand still works.")
        }
        .accessibilityLabel("Record this \(callNoun)?")
    }

    /// "Zoom call", "WhatsApp call", but "browser meeting" and plain "meeting" — the display names of
    /// those two already end in "meeting".
    private var callNoun: String {
        switch app {
        case .browser: "browser meeting"
        case .other: "meeting"
        default: "\(app.displayName) call"
        }
    }
}

// MARK: - Small print

/// A sentence that can be clicked: caption type, underlined, no cap and no seat.
///
/// Drawn on the panel's plastic, which is dark in both appearances, so the ink is `displayInk`.
/// It rests at `ghost` and comes up to full on hover, the way a dimmed readout does. The hit area
/// is taller than the text (`minHeight`), because an 11 pt line is too small a target to aim at
/// in the corner of a screen during a call.
private struct MeetingOfferSmallPrint: View {
    private let title: String
    private let action: () -> Void

    @Environment(\.edictIncreasedContrast) private var increasedContrast
    @State private var isHovering = false

    /// The hit area's height. The text itself is about 14.
    static let minHeight: CGFloat = 22

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .typeStyle(D.type.caption)
                .underline()
                .foregroundStyle(D.color.displayInk)
                .opacity(isHovering || increasedContrast ? 1 : D.opacity.ghost)
                .lineLimit(1)
                .frame(minHeight: Self.minHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(D.motion.release, value: isHovering)
    }
}

// MARK: - Ended

/// "The call seems to have ended. Stopping in N…" — shown when the call app's audio and its call
/// window have both gone, with the chance to keep going.
///
/// The countdown is pushed in (`secondsLeft`), never run here: the controller owns the timer that
/// actually stops the recording, and a second clock in the view would drift from it.
public struct MeetingEndedView: View {

    private let app: MeetingApp
    private let secondsLeft: Int
    private let onKeepRecording: () -> Void
    private let onStopNow: () -> Void

    public init(
        app: MeetingApp,
        secondsLeft: Int,
        onKeepRecording: @escaping () -> Void,
        onStopNow: @escaping () -> Void
    ) {
        self.app = app
        self.secondsLeft = secondsLeft
        self.onKeepRecording = onKeepRecording
        self.onStopNow = onStopNow
    }

    public var body: some View {
        MeetingFloatingPanel(label: "Meeting", lamp: .recording) {
            RecessedWell(fill: .list, inset: D.space.wellInset) {
                VStack(alignment: .leading, spacing: D.space.xxs) {
                    Text("The \(app == .other || app == .browser ? "meeting" : "\(app.displayName) call") seems to have ended.")
                        .typeStyle(D.type.bodyEmphasis)
                        .foregroundStyle(D.color.textPrimary)
                    Text(countdown)
                        .typeStyle(D.type.explain)
                        .monospacedDigit()
                        .foregroundStyle(D.color.textSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: D.space.sm) {
                TapeButton("Keep recording", action: onKeepRecording)
                Spacer(minLength: 0)
                TapeButton(role: .stop, minWidth: D.size.buttonHeight * 3.4, action: onStopNow) {
                    HStack(spacing: D.space.xs) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 9, weight: .bold))
                        Text("Stop now")
                    }
                }
                .accessibilityLabel("Stop recording now")
            }
        }
        .accessibilityLabel("The call seems to have ended")
        .accessibilityValue(countdown)
    }

    private var countdown: String {
        secondsLeft > 0
            ? "Stopping and saving in \(secondsLeft)…"
            : "Stopping and saving now."
    }
}

// MARK: - The shared panel

/// The plastic body both floating panels share: a lamp and a silkscreened name on the top line, then
/// the content, at the HUD's width.
private struct MeetingFloatingPanel<Content: View>: View {
    let label: String
    /// The lamp beside the name, or nil when the content carries the panel's lamp itself.
    let lamp: RecordLamp.Mode?
    @ViewBuilder let content: Content

    var body: some View {
        PanelSurface(material: .plastic, radius: D.radius.bezel, inset: D.space.panelInset) {
            VStack(alignment: .leading, spacing: D.space.sm) {
                HStack(spacing: D.space.xs) {
                    if let lamp { RecordLamp(lamp, fitting: .compact) }
                    SilkscreenLabel(label, weight: .heading, ruled: true)
                        .silkscreenDecorative()
                }
                content
            }
            .frame(width: MeetingOfferMetrics.contentWidth, alignment: .leading)
        }
        .shadow(D.shadow.hud)
        // The shadow needs room inside the window, which is borderless and exactly the panel's size.
        .padding(D.space.xs)
        .frame(width: MeetingOfferMetrics.panelWidth)
        // A non-activating panel is never the key window, and lamps drop to `ghost` in a window
        // that is not frontmost (spec §0.3). That rule is for a window the user has left; this
        // one is in front of them by design, so its lamp is told it is.
        .environment(\.controlActiveState, .key)
        .accessibilityElement(children: .contain)
    }
}
