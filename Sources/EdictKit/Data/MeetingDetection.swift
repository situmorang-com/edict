import Foundation

// Deciding, from a few readings taken every couple of seconds, that a call has started or ended —
// so Edict can *offer* to record it. Never to record it: a recording nobody agreed to is the one
// thing this feature must not do, so every event here is a question for the user or the
// withdrawal of one.
//
// This file is the whole policy and nothing else. The readings come from `Engine/MeetingDetector`
// (Core Audio, the frontmost app, two Accessibility reads); here they are plain values with a
// timestamp, so every timing rule can be tested by feeding a sequence of snapshots with a made-up
// clock. No Core Audio, no AppKit, no `Date()`.
//
// What this cannot know: whether the microphone is on because of a call. Every rule below is a
// proxy for that, chosen so the usual false alarm — a voice note, a dictation, a browser tab that
// asked for the mic — does not ask the user anything.

// MARK: - Readings

/// One process the system reports as doing audio I/O right now.
public struct AudioProcessActivity: Sendable, Hashable {
    public var pid: Int32
    /// The process's own bundle id. Helper processes have their own (`com.google.Chrome.helper`),
    /// which `MeetingApp.app(forBundleID:)` folds into their app by prefix.
    public var bundleID: String
    /// The process is reading from an input device — for a call app, the microphone is open.
    public var inputRunning: Bool
    /// The process is playing to an output device.
    public var outputRunning: Bool

    public init(pid: Int32, bundleID: String, inputRunning: Bool, outputRunning: Bool) {
        self.pid = pid
        self.bundleID = bundleID
        self.inputRunning = inputRunning
        self.outputRunning = outputRunning
    }
}

/// Everything the policy is told about one moment.
public struct DetectionSnapshot: Sendable, Hashable {
    public var at: Date
    /// Only processes with input or output running. A process that is idle is left out, so "no
    /// processes for an app" means "the app is making no sound and hearing none".
    public var processes: [AudioProcessActivity]
    public var frontmostBundleID: String?
    /// Whether the frontmost browser tab is a meeting page, decided by
    /// `MeetingDetectionPolicy.isInCallURL` inside the reader. `nil` when it was not read — the
    /// frontmost app is not a browser, the read was skipped, or the page was unreadable. The URL
    /// itself never leaves the reader.
    public var browserTabInCall: Bool?
    /// Whether Zoom has a meeting window open. `nil` when unknown — not read, or unreadable.
    public var zoomMeetingWindow: Bool?

    public init(
        at: Date, processes: [AudioProcessActivity], frontmostBundleID: String? = nil,
        browserTabInCall: Bool? = nil, zoomMeetingWindow: Bool? = nil
    ) {
        self.at = at
        self.processes = processes
        self.frontmostBundleID = frontmostBundleID
        self.browserTabInCall = browserTabInCall
        self.zoomMeetingWindow = zoomMeetingWindow
    }
}

/// What the policy wants the app to do.
public enum MeetingDetectionEvent: Sendable, Hashable {
    /// A call seems to have started: ask the user whether to record it.
    case offer(MeetingApp)
    /// The call being recorded looks over. The app decides whether to stop; nothing stops here.
    case ended(MeetingApp)
    /// The call that was offered ended before the user answered: take the question down.
    case withdrawOffer(MeetingApp)
}

// MARK: - The policy

/// Turns a stream of `DetectionSnapshot`s into offers, endings and withdrawals.
///
/// A value type driven entirely by its inputs: the snapshot's `at` and the `at` passed to the
/// user callbacks are its only clock, so a test can replay hours in microseconds.
public struct MeetingDetectionPolicy: Sendable {

    /// Every timing the policy uses. The defaults are judgement, not measurement — no real call has
    /// been run against them — and each says what it is protecting against.
    public struct Config: Sendable {
        /// How long a desktop call app (Zoom, Teams, Webex) must hold the microphone before Edict
        /// asks. Long enough to ignore an app touching the mic for a second — a device check, a
        /// test call — short enough that the question arrives while the call is still saying hello.
        public var desktopDebounce: TimeInterval = 4
        /// The same for a browser tab, once the tab has been seen on a meeting page.
        public var browserDebounce: TimeInterval = 4
        /// How long WhatsApp must hold *both* the microphone and the speaker. A voice note is input
        /// alone and playing one is output alone; a call is both. Ten seconds also outlasts the
        /// moment a voice note is replayed straight after being recorded.
        public var whatsappDebounce: TimeInterval = 10
        /// WhatsApp input running longer than this without a single gap is treated as a stuck
        /// stream, not a call, and is not offered until it drops. UNVERIFIED: a probe on this Mac
        /// once saw WhatsApp with input and output running at a moment no call could account for.
        /// Whether that stream really stays open for hours, and whether a real two-hour call would
        /// ever look the same, has not been observed. It only blocks offers; it never ends a
        /// recording.
        public var whatsappStuckAfter: TimeInterval = 2 * 60 * 60
        /// How recently the frontmost browser tab must have been seen on a meeting page. The tab is
        /// only readable while the browser is frontmost, so this is how long the user may switch
        /// away while the call starts.
        public var browserTabWindow: TimeInterval = 30
        /// After "Not now", how long that app is left alone, even across separate calls.
        public var dismissSnooze: TimeInterval = 30 * 60
        /// How long an app's microphone must stay closed before its call counts as over. Muting does
        /// not close the input stream in the call apps that have been looked at, but a device switch
        /// or a reconnect can, briefly; twenty seconds rides those out.
        public var endGrace: TimeInterval = 20
        /// A gap between snapshots longer than this — the Mac slept, the poll stalled — breaks every
        /// "continuously": nothing is known about the time in between, so the clocks restart.
        public var maxPollGap: TimeInterval = 10
        /// How often `MeetingDetector` takes a snapshot.
        public var pollInterval: TimeInterval = 2

        public init() {}
    }

    public let config: Config
    /// Apps the user has turned detection off for. They never produce an event.
    public var disabled: Set<MeetingApp>

    /// Per-app continuity. Each date is when the condition began, `nil` while it does not hold.
    private struct Track: Sendable {
        var inputSince: Date?
        var bothSince: Date?
        var inputStoppedSince: Date?
        /// Like `inputSince`, but a gap between snapshots does not restart it. Used only by the
        /// stuck-stream rule, where assuming the stream stayed open across a sleep errs towards not
        /// asking.
        var unbrokenInputSince: Date?
        /// The app's microphone has been open at least once since this policy started watching.
        /// An app never seen in a call cannot be "over".
        var everInput = false
    }

    private var tracks: [MeetingApp: Track] = [:]
    private var lastSnapshotAt: Date?
    private var lastBrowserTabSeenAt: Date?
    private var outstandingOffer: MeetingApp?
    private var recording: MeetingApp?
    /// `.ended` has been sent for the current recording; cleared if the call comes back.
    private var endedSent = false
    private var snoozedUntil: [MeetingApp: Date] = [:]
    /// Apps already offered (or dismissed, or recorded) during their current call. Cleared when
    /// that call ends, so one call is asked about once.
    private var handledThisCall: Set<MeetingApp> = []

    /// The order apps are considered in when two qualify at once: a dedicated call app before a
    /// browser, which could be holding the mic for anything.
    static let priority: [MeetingApp] = [.zoom, .teams, .webex, .whatsapp, .browser]

    public init(config: Config = .init(), disabled: Set<MeetingApp> = []) {
        self.config = config
        self.disabled = disabled
    }

    // MARK: Stepping

    public mutating func step(_ snapshot: DetectionSnapshot) -> [MeetingDetectionEvent] {
        let now = snapshot.at
        let broken = lastSnapshotAt.map { now.timeIntervalSince($0) > config.maxPollGap || now < $0 } ?? false
        lastSnapshotAt = now

        // Fold processes into apps.
        var input: Set<MeetingApp> = []
        var output: Set<MeetingApp> = []
        for process in snapshot.processes {
            guard let app = MeetingApp.app(forBundleID: process.bundleID) else { continue }
            if process.inputRunning { input.insert(app) }
            if process.outputRunning { output.insert(app) }
        }
        if snapshot.browserTabInCall == true { lastBrowserTabSeenAt = now }

        var events: [MeetingDetectionEvent] = []
        for app in Self.priority {
            var track = tracks[app] ?? Track()
            if broken {
                // Nothing is known about the gap: restart every clock from now.
                track.inputSince = track.inputSince.map { _ in now }
                track.bothSince = track.bothSince.map { _ in now }
                track.inputStoppedSince = track.inputStoppedSince.map { _ in now }
            }
            let hasInput = input.contains(app)
            let hasBoth = hasInput && output.contains(app)
            if hasInput {
                if track.inputSince == nil { track.inputSince = now }
                if track.unbrokenInputSince == nil { track.unbrokenInputSince = now }
                track.inputStoppedSince = nil
                track.everInput = true
            } else {
                track.inputSince = nil
                track.unbrokenInputSince = nil
                if track.inputStoppedSince == nil { track.inputStoppedSince = now }
            }
            track.bothSince = hasBoth ? (track.bothSince ?? now) : nil
            tracks[app] = track

            if callIsOver(track, at: now) {
                handledThisCall.remove(app)
                if outstandingOffer == app {
                    outstandingOffer = nil
                    if !disabled.contains(app) { events.append(.withdrawOffer(app)) }
                }
                if recording == app, !endedSent {
                    endedSent = true
                    if !disabled.contains(app) { events.append(.ended(app)) }
                }
            } else if hasInput, recording == app {
                endedSent = false
            }
        }

        // A disabled app's offer is taken down silently: the setting changed under it, and the
        // app that changed the setting can take down its own prompt.
        if let offered = outstandingOffer, disabled.contains(offered) { outstandingOffer = nil }

        if outstandingOffer == nil, recording == nil,
           let app = Self.priority.first(where: { shouldOffer($0, snapshot: snapshot, at: now) }) {
            outstandingOffer = app
            handledThisCall.insert(app)
            events.append(.offer(app))
        }
        return events
    }

    /// The app's microphone has been closed for `endGrace`. An app with no audio processes at all
    /// has no input either, so "the app went silent" is covered by the same clock.
    private func callIsOver(_ track: Track, at now: Date) -> Bool {
        guard track.everInput, let stopped = track.inputStoppedSince else { return false }
        return now.timeIntervalSince(stopped) >= config.endGrace
    }

    private func shouldOffer(_ app: MeetingApp, snapshot: DetectionSnapshot, at now: Date) -> Bool {
        guard isEligible(app, at: now), let track = tracks[app], let inputSince = track.inputSince
        else { return false }
        let held = now.timeIntervalSince(inputSince)
        switch app {
        case .zoom:
            // Known false only: a missing reading never blocks the offer.
            return held >= config.desktopDebounce && snapshot.zoomMeetingWindow != false
        case .teams, .webex:
            return held >= config.desktopDebounce
        case .whatsapp:
            let open = now.timeIntervalSince(track.unbrokenInputSince ?? inputSince)
            guard open <= config.whatsappStuckAfter, let both = track.bothSince else { return false }
            return now.timeIntervalSince(both) >= config.whatsappDebounce
        case .browser:
            guard let seen = lastBrowserTabSeenAt else { return false }
            return held >= config.browserDebounce && now.timeIntervalSince(seen) <= config.browserTabWindow
        case .other:
            return false
        }
    }

    /// Not disabled, not snoozed, not already handled during this call.
    private func isEligible(_ app: MeetingApp, at now: Date) -> Bool {
        if disabled.contains(app) || handledThisCall.contains(app) { return false }
        if let until = snoozedUntil[app], now < until { return false }
        return true
    }

    /// Whether a browser-tab reading could change anything right now. Reading the tab costs an
    /// Accessibility walk of the frontmost window, so the detector skips it while recording, while
    /// a question is already up, or when the browser could not be offered anyway.
    public func wantsBrowserTab(at now: Date) -> Bool {
        recording == nil && outstandingOffer == nil && isEligible(.browser, at: now)
    }

    /// The same for Zoom's window titles.
    public func wantsZoomWindow(at now: Date) -> Bool {
        recording == nil && outstandingOffer == nil && isEligible(.zoom, at: now)
    }

    /// The app the user is currently being asked about, if any.
    public var pendingOffer: MeetingApp? { outstandingOffer }

    // MARK: What the user did

    /// "Not now": leave this app alone for `dismissSnooze`, and for the rest of this call however
    /// long it runs.
    public mutating func userDismissed(_ app: MeetingApp, at: Date) {
        snoozedUntil[app] = at.addingTimeInterval(config.dismissSnooze)
        handledThisCall.insert(app)
        if outstandingOffer == app { outstandingOffer = nil }
    }

    /// A recording began — from an offer or by hand. No offer is made while it runs. The app's
    /// current call counts as handled, so stopping the recording halfway does not bring the
    /// question straight back.
    public mutating func recordingStarted(_ app: MeetingApp, at: Date) {
        recording = app
        endedSent = false
        outstandingOffer = nil
        handledThisCall.insert(app)
    }

    public mutating func recordingStopped(at: Date) {
        recording = nil
        endedSent = false
    }

    // MARK: Meeting pages

    /// Whether a browser URL is a page that is in (or about to join) a call, as opposed to a
    /// meeting service's home, sign-in, pricing or download page.
    ///
    /// Strict on purpose: a false "yes" here is only half the condition — the tab's process must also
    /// hold the microphone — but a loose rule would make every visit to zoom.us with the mic open for
    /// something else into a question.
    public static func isInCallURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased() else { return false }
        let path = url.path
        let lowerPath = path.lowercased()
        let parts = path.split(separator: "/").map(String.init)
        let fragment = url.fragment?.lowercased() ?? ""

        // Google Meet: the meeting code is the whole path, three-four-three lowercase letters.
        if host == "meet.google.com" {
            return parts.count == 1 && matches(parts[0], groups: [3, 4, 3])
        }

        // Microsoft Teams. The classic join links carry `meetup-join`; the web client's lobby is
        // `prejoin`/`pre-join`; the anonymous web join is `light-meetings`; the meeting-ID links
        // introduced in 2024 are `/meet/<id>`. The new client routes by fragment (`/v2/#/…`), so the
        // fragment is searched too. `teams.cloud.microsoft` is the domain Microsoft moved the web
        // client to.
        if ["teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft"].contains(host) {
            let markers = ["meetup-join", "prejoin", "pre-join", "light-meetings"]
            if markers.contains(where: { lowerPath.contains($0) || fragment.contains($0) }) { return true }
            if parts.count >= 2, parts[0].lowercased() == "meet", !parts[1].isEmpty { return true }
            return false
        }

        // Zoom's web client (`/wc/…`) and join links (`/j/<id>`), on zoom.us or any vanity
        // subdomain of it. Leaving a web call lands on `/wc/leave`, which is not a call.
        if host == "zoom.us" || host.hasSuffix(".zoom.us") || host == "zoom.com" || host.hasSuffix(".zoom.com") {
            guard let first = parts.first?.lowercased() else { return false }
            if first == "j" { return parts.count >= 2 && parts[1].allSatisfy(\.isNumber) }
            if first == "wc" {
                if parts.count == 1 { return host == "app.zoom.us" }
                return !["leave", "postattendee"].contains(parts[1].lowercased())
            }
            return false
        }

        // Whereby and Jitsi: one path segment naming the room, which must not be one of the site's
        // own pages.
        if host == "whereby.com" || host.hasSuffix(".whereby.com") {
            return parts.count == 1 && isRoomName(parts[0], reserved: wherebyPages)
        }
        if host == "meet.jit.si" {
            return parts.count == 1 && isRoomName(parts[0], reserved: jitsiPages)
        }
        return false
    }

    /// Pages on any of these services that are not a call.
    private static let sitePages: Set<String> = [
        "login", "signin", "sign-in", "signup", "sign-up", "register", "pricing", "plans", "help",
        "support", "download", "downloads", "about", "blog", "contact", "legal", "privacy", "terms",
        "careers", "features", "settings", "account", "dashboard", "logout", "home",
    ]
    private static let wherebyPages = sitePages.union([
        "information", "user", "org", "embedded", "use-cases", "integrations", "developers", "api",
    ])
    private static let jitsiPages = sitePages.union([
        "static", "libs", "images", "sounds", "lang", "css", "fonts", "http-bind", "xmpp-websocket",
        "colibri-ws", "conference-request",
    ])

    /// A room name: letters, digits, `-` and `_`, not a site page. A dot is refused, which is what
    /// keeps `config.js` and friends out.
    private static func isRoomName(_ name: String, reserved: Set<String>) -> Bool {
        guard !name.isEmpty, !reserved.contains(name.lowercased()) else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            (scalar.isASCII && CharacterSet.alphanumerics.contains(scalar)) || scalar == "-" || scalar == "_"
        }
    }

    /// `abc-defg-hij`: lowercase ASCII letters in groups of the given lengths, joined by hyphens.
    private static func matches(_ text: String, groups: [Int]) -> Bool {
        let pieces = text.split(separator: "-", omittingEmptySubsequences: false)
        guard pieces.count == groups.count else { return false }
        return zip(pieces, groups).allSatisfy { piece, length in
            piece.count == length && piece.unicodeScalars.allSatisfy { ("a"..."z").contains($0) }
        }
    }
}
