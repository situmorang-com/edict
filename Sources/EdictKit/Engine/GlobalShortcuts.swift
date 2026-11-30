import AppKit
import Carbon.HIToolbox
import Foundation

/// System-wide key combinations for Edict's discrete actions: paste the last transcript again,
/// re-read the last dictation in the other language, start or stop a meeting recording.
///
/// ## Why Carbon hot keys, when the dictation key is an event tap
///
/// The two jobs are different. The dictation key is a *hold* on a bare modifier, which no hot-key
/// API can express, so it needs a tap and all the discipline in `HotkeyMonitor`. These are chords
/// pressed once. `RegisterEventHotKey` is the public API for exactly that: the window server
/// delivers the chord to Edict and to nobody else, so the app in front never sees it — without a
/// consuming event tap, without Accessibility and without Input Monitoring. Adding these to the
/// trigger tap instead would have put a second and third shape in the synchronous path of every
/// keystroke on the machine (RECON amendments 13, 42 and 50) to buy nothing.
///
/// A menu command cannot do this job. Edict already had ⇧⌘C for "copy last transcript", and a menu
/// key equivalent works only while Edict is the front app — which, while the user is dictating
/// into something else, it never is.
///
/// ## What registration cannot tell you
///
/// `RegisterEventHotKey` succeeds even when another app already holds the same chord; whichever
/// registered first simply wins and the other never fires. So a returned `noErr` is not "this
/// chord is free". The defaults were checked against a real machine (see `GlobalChord`), and the
/// settings pane says what each chord is so a clash is at least legible.
///
/// Isolation: `@MainActor`. Carbon delivers hot-key events on the main run loop.
@MainActor
public final class GlobalShortcuts {

    public enum Action: UInt32, Sendable, CaseIterable {
        case pasteLast = 1
        case redoOtherLanguage = 2
        case meeting = 3
    }

    /// Called on the main actor when a registered chord is pressed.
    public var onAction: ((Action) -> Void)?

    private var registered: [Action: (chord: GlobalChord, ref: EventHotKeyRef)] = [:]
    private var handler: EventHandlerRef?

    /// 'EDCT'. Identifies Edict's hot keys among everything else on the application event target.
    private static let signature: OSType = 0x4544_4354

    public init() {}

    /// The chord currently registered for an action, or `nil`.
    public func chord(for action: Action) -> GlobalChord? { registered[action]?.chord }

    /// Register `chord` for `action`, replacing whatever was there. `nil` unregisters.
    ///
    /// - Returns: false when the system refused the registration.
    @discardableResult
    public func set(_ chord: GlobalChord?, for action: Action) -> Bool {
        if registered[action]?.chord == chord { return true }
        if let existing = registered.removeValue(forKey: action) {
            UnregisterEventHotKey(existing.ref)
        }
        guard let chord else { return true }
        guard installHandlerIfNeeded() else { return false }

        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: action.rawValue)
        let status = RegisterEventHotKey(
            chord.keyCode, chord.carbonModifiers, id, GetApplicationEventTarget(), 0, &ref
        )
        guard status == noErr, let ref else {
            Log.hotkey.error("""
                could not register \(chord.rawValue, privacy: .public) \
                for action \(action.rawValue, privacy: .public): status \(status, privacy: .public)
                """)
            return false
        }
        registered[action] = (chord, ref)
        Log.hotkey.info("""
            global shortcut \(chord.rawValue, privacy: .public) registered \
            for action \(action.rawValue, privacy: .public)
            """)
        return true
    }

    public func unregisterAll() {
        for entry in registered.values { UnregisterEventHotKey(entry.ref) }
        registered.removeAll()
        if let handler {
            RemoveEventHandler(handler)
            self.handler = nil
        }
    }

    private func installHandlerIfNeeded() -> Bool {
        guard handler == nil else { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        var ref: EventHandlerRef?
        // `passUnretained`: the handler is removed in `unregisterAll`, which `DictationController`
        // calls on shutdown, and this object lives as long as the controller does.
        let context = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &id
                )
                guard status == noErr, id.signature == GlobalShortcuts.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let raw = id.id
                // Carbon calls this on the main run loop, which is the main actor's executor.
                MainActor.assumeIsolated {
                    let shortcuts = Unmanaged<GlobalShortcuts>.fromOpaque(context).takeUnretainedValue()
                    shortcuts.fire(rawAction: raw)
                }
                return noErr
            },
            1, &spec, context, &ref
        )
        guard status == noErr, let ref else {
            Log.hotkey.error("could not install the hot-key handler: status \(status, privacy: .public)")
            return false
        }
        handler = ref
        return true
    }

    /// Internal so a test can stand in for the keyboard.
    func fire(rawAction: UInt32) {
        guard let action = Action(rawValue: rawAction) else { return }
        onAction?(action)
    }
}
