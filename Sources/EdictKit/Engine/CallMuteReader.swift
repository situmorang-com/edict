import AppKit
import ApplicationServices
import Foundation
import os

// MARK: - CallMuteReader

/// Reads whether the user is muted in the call app, so the meeting's microphone track can follow it.
///
/// Two signals, strongest first:
///
/// 1. **Is the app taking microphone audio at all?** From Core Audio's per-process list (no
///    permission needed, ~11–18 ms). An app that is not running input is certainly not sending the
///    user's voice, so this alone is enough to say "muted". The converse does not hold: Zoom, Teams
///    and Meet keep the microphone open while muted (Zoom does it to say "you are muted" when you
///    talk), which is why the second signal exists.
/// 2. **What its mute control says.** Through Accessibility (already granted for dictation): the
///    app's own Mute/Unmute button, whose label names the action it would take — see
///    `CallMuteLabel`. The control is found once by a bounded search of the app's windows (and, for
///    Zoom, its Meeting menu) and then re-read cheaply on each poll.
///
/// Nothing read here is stored or logged except the resulting state.
enum CallMuteReader {

    /// Roles a mute control can have across the apps: a push button in Zoom and Teams, a toggle
    /// rendered as a check box in some web apps, a menu item in Zoom's Meeting menu.
    static let controlRoles: Set<String> = ["AXButton", "AXCheckBox", "AXMenuItem", "AXMenuButton", "AXToggle"]

    static let searchElements = 2_500
    static let searchDepth = 30
    static let searchDeadline: TimeInterval = 0.15
    private static let messagingTimeout: Float = 0.1

    /// The control found last time, per process, so the next poll reads one element instead of
    /// searching the tree again.
    private static let cache = OSAllocatedUnfairLock<[pid_t: CachedControl]>(initialState: [:])

    private struct CachedControl: @unchecked Sendable {
        let element: AXUIElement
    }

    /// The user's microphone state in `app`'s call.
    ///
    /// - Parameter processes: the current per-process audio activity (`MeetingDetector.audioProcesses()`).
    static func state(for app: MeetingApp, processes: [AudioProcessActivity]) -> CallMicState {
        guard app != .other else { return .live }
        let prefixes = app == .browser ? MeetingApp.browserBundleIDPrefixes : app.bundleIDPrefixes
        let mine = processes.filter { activity in prefixes.contains { activity.bundleID.hasPrefix($0) } }
        // Not taking microphone audio: nothing of the user's is going into the call.
        guard mine.contains(where: \.inputRunning) else { return .muted }

        guard AXIsProcessTrusted() else { return .unknown }
        for pid in appPIDs(prefixes: prefixes, inputPIDs: mine.filter(\.inputRunning).map(\.pid)) {
            if let state = readControl(pid: pid, includeMenuBar: app == .zoom) { return state }
        }
        return .unknown
    }

    /// The main app processes to search. Helper processes (where audio often runs) have no
    /// windows, so the owning application is found by bundle id.
    static func appPIDs(prefixes: [String], inputPIDs: [Int32]) -> [pid_t] {
        var pids: [pid_t] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier, prefixes.contains(where: { id.hasPrefix($0) }) else { continue }
            pids.append(app.processIdentifier)
        }
        // A browser meeting: the browser whose helper is using the microphone, first.
        let owners = Set(inputPIDs.compactMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier })
        return pids.sorted { a, b in
            let aOwns = NSRunningApplication(processIdentifier: a)?.bundleIdentifier.map { id in owners.contains { $0.hasPrefix(id) } } ?? false
            let bOwns = NSRunningApplication(processIdentifier: b)?.bundleIdentifier.map { id in owners.contains { $0.hasPrefix(id) } } ?? false
            return aOwns && !bOwns
        }
    }

    /// Read the cached control, or search for one. `nil` when no mute control could be found.
    static func readControl(pid: pid_t, includeMenuBar: Bool) -> CallMicState? {
        if let cached = cache.withLock({ $0[pid] }) {
            if let state = state(of: cached.element) { return state }
            cache.withLock { $0[pid] = nil }
        }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, messagingTimeout)
        MeetingDetector.exposeWebContent(root, pid: pid)

        var roots: [AXUIElement] = elements(root, kAXWindowsAttribute as String) ?? []
        if includeMenuBar, let menuBar = element(root, kAXMenuBarAttribute as String) { roots.append(menuBar) }
        guard let (found, state) = search(roots) else { return nil }
        let control = CachedControl(element: found)
        cache.withLock { $0[pid] = control }
        return state
    }

    /// Breadth-first over the windows for the first control whose label is a microphone mute
    /// control, within the element, depth and time budgets.
    static func search(_ roots: [AXUIElement]) -> (AXUIElement, CallMicState)? {
        let started = Date()
        var queue: [(element: AXUIElement, depth: Int)] = roots.map { ($0, 0) }
        var head = 0
        while head < queue.count, head < searchElements, Date().timeIntervalSince(started) < searchDeadline {
            let (current, depth) = queue[head]
            head += 1
            AXUIElementSetMessagingTimeout(current, messagingTimeout)
            if let role = string(current, kAXRoleAttribute as String), controlRoles.contains(role),
               let state = state(of: current) {
                return (current, state)
            }
            guard depth < searchDepth, let children = elements(current, kAXChildrenAttribute as String) else { continue }
            queue.append(contentsOf: children.prefix(max(0, searchElements - queue.count)).map { ($0, depth + 1) })
        }
        return nil
    }

    /// The state a control's labels show: its description (what web apps' `aria-label` becomes),
    /// its title (native buttons and menu items) and its help text.
    static func state(of element: AXUIElement) -> CallMicState? {
        for attribute in [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute] {
            if let label = string(element, attribute as String), let state = CallMuteLabel.state(forLabel: label) {
                return state
            }
        }
        return nil
    }

    // MARK: AX helpers

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var out: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &out) == .success else { return nil }
        return out
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    private static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let raw = value(element, attribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    private static func elements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement]? {
        value(element, attribute) as? [AXUIElement]
    }
}
