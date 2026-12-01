import AppKit
import Synchronization
import ApplicationServices
import CoreAudio
import Foundation
import os

// The system side of meeting detection: every two seconds, read who is doing audio I/O, which app
// is in front and — only when it could matter — two Accessibility facts, then hand the readings to
// `MeetingDetectionPolicy` and pass on what it decides. All judgement lives in the policy; this
// file only reads.
//
// What is read and never kept: the browser tab's URL is turned into one Bool inside
// `browserTabInCall(pid:)` and dropped; Zoom's window titles likewise. Bundle ids are compared and
// not logged. The log carries counts and yes/no outcomes.

extension Log {
    /// Meeting detection. Its own category so `log stream` can watch it apart from dictation.
    static let detect = Logger(subsystem: subsystem, category: "meeting-detect")
}

/// Watches for calls starting and ending, and reports `MeetingDetectionEvent`s on the main actor.
///
/// Costs almost nothing while nothing is happening: one Core Audio property walk every two seconds
/// (no permission needed — see `audioProcesses()`), and no Accessibility read at all unless a
/// browser or Zoom process actually has its microphone open and the policy could act on the answer.
@MainActor
public final class MeetingDetector {

    private var policy: MeetingDetectionPolicy
    private let onEvent: @MainActor (MeetingDetectionEvent) -> Void
    private var pollTask: Task<Void, Never>?
    /// Bumped by `stop()`, so a poll that was mid-read when it was stopped drops its result instead
    /// of reporting into a detector the app has switched off.
    private var generation = 0

    // Last logged values, so the log records changes rather than one line every two seconds.
    private var loggedCounts: (all: Int, input: Int)?
    private var loggedTab: Bool??

    public init(disabled: Set<MeetingApp> = [], onEvent: @escaping @MainActor (MeetingDetectionEvent) -> Void) {
        self.policy = MeetingDetectionPolicy(disabled: disabled)
        self.onEvent = onEvent
    }

    /// Begin polling. Calling it again while running does nothing.
    public func start() {
        guard pollTask == nil else { return }
        generation += 1
        let mine = generation
        let interval = policy.config.pollInterval
        Log.detect.info("meeting detection started")
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.generation == mine else { return }
                await self.poll(generation: mine)
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    public func stop() {
        guard pollTask != nil else { return }
        pollTask?.cancel()
        pollTask = nil
        generation += 1
        Log.detect.info("meeting detection stopped")
    }

    public func setDisabled(_ apps: Set<MeetingApp>) {
        policy.disabled = apps
    }

    public func userDismissed(_ app: MeetingApp) {
        policy.userDismissed(app, at: Date())
    }

    public func recordingStarted(_ app: MeetingApp) {
        policy.recordingStarted(app, at: Date())
    }

    public func recordingStopped() {
        policy.recordingStopped(at: Date())
    }

    // MARK: One poll

    private func poll(generation mine: Int) async {
        let processes = await Task.detached(priority: .utility) { Self.audioProcesses() }.value
        guard generation == mine else { return }

        let inputApps = Set(processes.filter(\.inputRunning).compactMap { MeetingApp.app(forBundleID: $0.bundleID) })
        let front = NSWorkspace.shared.frontmostApplication
        let frontID = front?.bundleIdentifier
        let now = Date()

        // The tab is only worth reading when a browser holds the mic, a browser is in front (the
        // only window whose tab can be read), and an offer could follow.
        var tab: Bool?
        if inputApps.contains(.browser), let front, let frontID,
           MeetingApp.app(forBundleID: frontID) == .browser, policy.wantsBrowserTab(at: now) {
            let pid = front.processIdentifier
            tab = await Task.detached(priority: .utility) { Self.browserTabInCall(pid: pid) }.value
            guard generation == mine else { return }
        }
        var zoomWindow: Bool?
        if inputApps.contains(.zoom), policy.wantsZoomWindow(at: now) {
            zoomWindow = await Task.detached(priority: .utility) { Self.zoomMeetingWindowOpen() }.value
            guard generation == mine else { return }
        }

        logChanges(processes: processes, tab: tab)
        let snapshot = DetectionSnapshot(
            at: Date(), processes: processes, frontmostBundleID: frontID,
            browserTabInCall: tab, zoomMeetingWindow: zoomWindow
        )
        for event in policy.step(snapshot) {
            switch event {
            case .offer(let app): Log.detect.notice("meeting offer: \(app.rawValue, privacy: .public)")
            case .ended(let app): Log.detect.notice("meeting ended: \(app.rawValue, privacy: .public)")
            case .withdrawOffer(let app):
                Log.detect.notice("meeting offer withdrawn: \(app.rawValue, privacy: .public)")
            }
            onEvent(event)
        }
    }

    private func logChanges(processes: [AudioProcessActivity], tab: Bool?) {
        let counts = (all: processes.count, input: processes.filter(\.inputRunning).count)
        if loggedCounts.map({ $0 != counts }) ?? true {
            loggedCounts = counts
            Log.detect.debug("audio processes: \(counts.all) active, \(counts.input) with input")
        }
        if loggedTab.map({ $0 != tab }) ?? true {
            loggedTab = .some(tab)
            let word = tab.map { $0 ? "yes" : "no" } ?? "not read"
            Log.detect.debug("browser meeting tab: \(word, privacy: .public)")
        }
    }

    // MARK: Core Audio

    /// Every process doing audio I/O right now, except Edict itself.
    ///
    /// `kAudioHardwarePropertyProcessObjectList` (macOS 14.2+) lists one audio object per process
    /// that has touched Core Audio, with its pid, bundle id and whether its input and output are
    /// running. Probed on this Mac: it needs no permission — no microphone prompt, no Screen
    /// Recording — because it reports activity, not audio.
    public nonisolated static func audioProcesses() -> [AudioProcessActivity] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        let count = min(ids.count, Int(size) / MemoryLayout<AudioObjectID>.stride)

        let own = getpid()
        var result: [AudioProcessActivity] = []
        for id in ids.prefix(count) {
            // Each property read costs ~0.18 ms here, and most of the ~46 objects listed on this Mac
            // are idle, so one `IsRunning` read screens them out before the two flags and the
            // bundle id are read. Measured 2026-11-30, debug build, 46 objects, 3 running: a warm
            // read cost 18 ms with both flags read for every object and 11 ms screened this way, and
            // `IsRunning` agreed with input-or-output on 46 of 46 objects at one moment.
            guard (uint32(id, kAudioProcessPropertyIsRunning) ?? 1) != 0 else { continue }
            let input = (uint32(id, kAudioProcessPropertyIsRunningInput) ?? 0) != 0
            let output = (uint32(id, kAudioProcessPropertyIsRunningOutput) ?? 0) != 0
            guard input || output, let pid = int32(id, kAudioProcessPropertyPID), pid != own else { continue }
            var bundleID = string(id, kAudioProcessPropertyBundleID) ?? ""
            if bundleID.isEmpty {
                bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
            }
            guard !bundleID.isEmpty else { continue }
            result.append(AudioProcessActivity(pid: pid, bundleID: bundleID, inputRunning: input, outputRunning: output))
        }
        return result
    }

    private nonisolated static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
    }

    private nonisolated static func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private nonisolated static func int32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Int32? {
        var address = address(selector)
        var value: Int32 = 0
        var size = UInt32(MemoryLayout<Int32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    /// A CFString property. Core Audio hands it over retained, hence `takeRetainedValue`.
    private nonisolated static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    // MARK: Accessibility

    /// Bounds for the tab walk. A browser window's web area sits a handful of levels down (Safari
    /// and Chromium both under ten); twelve leaves room without letting a deep page run away.
    nonisolated static let tabSearchDepth = 12
    nonisolated static let tabSearchElements = 300
    nonisolated static let tabSearchDeadline: TimeInterval = 0.15
    /// Per round trip. The framework default is six seconds, so one hung browser would stall the
    /// poll for that long without it.
    private nonisolated static let messagingTimeout: Float = 0.1

    /// Whether the frontmost browser window's tab is on a meeting page; `nil` if it could not be read.
    ///
    /// Safari puts the page's URL on the window as `AXDocument`; Chromium browsers (Chrome, Edge,
    /// Brave, Arc) and Safari put it on the `AXWebArea` as `AXURL`. The window is tried first because
    /// it costs one round trip. The URL is decided on here and goes no further.
    nonisolated static func browserTabInCall(pid: pid_t) -> Bool? {
        guard AXIsProcessTrusted() else { return nil }
        let started = Date()
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, messagingTimeout)
        exposeWebContent(root, pid: pid)
        guard let window = element(root, kAXFocusedWindowAttribute as String) else { return nil }
        AXUIElementSetMessagingTimeout(window, messagingTimeout)
        if let url = url(window, kAXDocumentAttribute as String) {
            return MeetingDetectionPolicy.isInCallURL(url)
        }
        // The window title is the tab title. Google Meet's is "Meet – abc-defg-hij" in a call, which
        // answers the question in one round trip, and is the only answer when the page tree is not
        // exposed.
        if let title = string(window, kAXTitleAttribute as String), isMeetCallTitle(title) {
            return true
        }

        var queue: [(element: AXUIElement, depth: Int)] = [(window, 0)]
        var head = 0
        while head < queue.count, head < tabSearchElements, Date().timeIntervalSince(started) < tabSearchDeadline {
            let (current, depth) = queue[head]
            head += 1
            AXUIElementSetMessagingTimeout(current, messagingTimeout)
            if string(current, kAXRoleAttribute as String) == "AXWebArea" {
                // The first web area breadth-first is the page itself; frames sit below it.
                guard let url = url(current, kAXURLAttribute as String) else { return nil }
                return MeetingDetectionPolicy.isInCallURL(url)
            }
            guard depth < tabSearchDepth, let children = elements(current, kAXChildrenAttribute as String) else {
                continue
            }
            queue.append(contentsOf: children.prefix(tabSearchElements - queue.count).map { ($0, depth + 1) })
        }
        return nil
    }

    /// Google Meet's tab title in a call: "Meet – " or "Meet - " followed by the 3-4-3 meeting code.
    nonisolated static func isMeetCallTitle(_ title: String) -> Bool {
        title.range(of: #"^Meet [–-] [a-z]{3}-[a-z]{4}-[a-z]{3}\b"#, options: .regularExpression) != nil
    }

    /// Chromium browsers build their web page's accessibility tree only once an assistive app asks
    /// for it with `AXManualAccessibility` (Electron documents the same attribute). Without it the
    /// `AXWebArea` search below finds nothing and a Meet call in Chrome is never offered. Set once
    /// per process, and only reached while that browser is using the microphone — the tree costs the
    /// browser some work, so it is not asked for otherwise.
    nonisolated static func exposeWebContent(_ root: AXUIElement, pid: pid_t) {
        guard let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
              id.hasPrefix("com.google.Chrome") || id.hasPrefix("com.microsoft.edgemac")
                || id.hasPrefix("com.brave.Browser") || id.hasPrefix("company.thebrowser.Browser")
        else { return }
        exposedPIDs.withLock { exposed in
            guard exposed.insert(pid).inserted else { return }
            AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
    }

    private nonisolated static let exposedPIDs = Mutex<Set<pid_t>>([])

    /// Window titles that mean a Zoom meeting is open. `Zoom-Meeting` is the German client's.
    nonisolated static let zoomMeetingTitles = ["Zoom Meeting", "Zoom Webinar", "Zoom-Meeting"]

    /// Whether Zoom has a meeting window: `true` if any window title names one, `false` if Zoom's
    /// windows were read and none does, `nil` if there was nothing to read. "No titled windows" is
    /// `nil`, not `false`, because a meeting in full screen on another Space may be missing from the
    /// list, and `false` blocks the offer.
    nonisolated static func zoomMeetingWindowOpen() -> Bool? {
        guard AXIsProcessTrusted(),
              let zoom = NSRunningApplication.runningApplications(withBundleIdentifier: "us.zoom.xos").first
        else { return nil }
        let root = AXUIElementCreateApplication(zoom.processIdentifier)
        AXUIElementSetMessagingTimeout(root, messagingTimeout)
        guard let windows = elements(root, kAXWindowsAttribute as String) else { return nil }
        let titles = windows.prefix(30).compactMap { window -> String? in
            AXUIElementSetMessagingTimeout(window, messagingTimeout)
            return string(window, kAXTitleAttribute as String).flatMap { $0.isEmpty ? nil : $0 }
        }
        guard !titles.isEmpty else { return nil }
        return titles.contains { title in zoomMeetingTitles.contains { title.contains($0) } }
    }

    private nonisolated static func element(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        var out: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, attribute as CFString, &out) == .success,
              let out, CFGetTypeID(out) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(out, to: AXUIElement.self)
    }

    private nonisolated static func elements(_ parent: AXUIElement, _ attribute: String) -> [AXUIElement]? {
        var out: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, attribute as CFString, &out) == .success,
              let array = out as? [AnyObject] else { return nil }
        return array.compactMap { item in
            CFGetTypeID(item) == AXUIElementGetTypeID() ? unsafeDowncast(item, to: AXUIElement.self) : nil
        }
    }

    private nonisolated static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var out: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &out) == .success,
              let out, CFGetTypeID(out) == CFStringGetTypeID() else { return nil }
        return (out as! CFString) as String
    }

    /// A URL attribute, which browsers return as a CFURL or, for `AXDocument`, a string.
    private nonisolated static func url(_ element: AXUIElement, _ attribute: String) -> URL? {
        var out: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &out) == .success, let out else {
            return nil
        }
        if CFGetTypeID(out) == CFURLGetTypeID() { return (out as! CFURL) as URL }
        if CFGetTypeID(out) == CFStringGetTypeID() { return URL(string: (out as! CFString) as String) }
        return nil
    }
}
