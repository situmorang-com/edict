import AppKit
import ApplicationServices
import Foundation

// MARK: - Seams

/// One text field, captured at the moment of an insertion, that can be read again later.
public protocol FieldProbe: Sendable {
    /// The field's whole value now, or `nil` when it cannot be read.
    func read() async -> String?
}

/// Finds the field an insertion just landed in.
public protocol FieldProbing: Sendable {
    /// The focused text field, or `nil` when there is none, it cannot be read, or it is a password
    /// field — which is never read, for any reason.
    func captureFocused() async -> (any FieldProbe)?
}

// MARK: - Watcher

/// Watches the field a dictation landed in for twenty seconds, then says whether the dictation was
/// sent as inserted or edited first. That verdict is the *zero edit rate*.
///
/// ## Why watch instead of reading once
///
/// A single reading twenty seconds later fails exactly where dictation is used most: in a chat app
/// the message has usually been sent — and the field cleared — long before then. So the field is
/// read on a schedule, and `EditCheck.classify` rests the verdict on the **last** reading in which
/// the dictation was still recognisable. A field that showed the text verbatim and then emptied was
/// sent as inserted.
///
/// ## What it reads, and what it keeps
///
/// It holds the field's value in memory for the length of one comparison and keeps none of it: the
/// only thing that leaves this type is an `EditCheck` — an outcome, a count of changed words and a
/// duration. Nothing is logged except the outcome. Password fields are never read at all.
///
/// The element is the one that was focused *at insertion*, read directly, so the user moving to
/// another window does not end the watch or point it at the wrong field.
@MainActor
public final class EditWatcher {

    /// Seconds after the insertion at which the field is read. Front-loaded, because a chat message is
    /// typically sent within a few seconds, and capped at twenty because an edit after that is a new
    /// piece of writing rather than a correction of the dictation.
    nonisolated public static let schedule: [TimeInterval] = [1, 3, 6, 10, 15, 20]

    /// Overlapping watches allowed. A burst of short dictations must not grow an unbounded set of
    /// polling tasks; the oldest watch is the least informative, so it is the one cancelled.
    static let maxConcurrent = 4

    private let prober: any FieldProbing
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var watches: [(id: UUID, task: Task<Void, Never>)] = []

    public init(
        prober: any FieldProbing = AXFieldProber(),
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.prober = prober
        self.sleep = sleep
    }

    /// Start watching. `inserted` must be exactly the text that was typed into the field — after
    /// `TextInjector.normalise` — or a terminal dictation would never match itself.
    ///
    /// `onVerdict` runs once, on the main actor, unless the watch is cancelled first.
    /// - Parameter onSubstitutions: called with the words the user replaced, when the verdict is
    ///   "edited" and there were any. Those words came out of somebody else's field: the callee may
    ///   hold them in memory to offer a dictionary rule, and may do nothing else with them.
    public func watch(
        id: UUID,
        inserted: String,
        onVerdict: @escaping @MainActor (EditCheck) -> Void,
        onSubstitutions: (@MainActor ([EditSubstitution]) -> Void)? = nil
    ) {
        if watches.count >= Self.maxConcurrent {
            watches.removeFirst().task.cancel()
        }
        let prober = self.prober
        let sleep = self.sleep
        let wantsSubstitutions = onSubstitutions != nil
        let task = Task { [weak self] in
            let observed = await Self.observeDetailed(
                inserted: inserted, prober: prober, sleep: sleep, findSubstitutions: wantsSubstitutions)
            guard let observed, !Task.isCancelled else { return }
            onVerdict(observed.check)
            if !observed.substitutions.isEmpty { onSubstitutions?(observed.substitutions) }
            self?.watches.removeAll { $0.id == id }
        }
        watches.append((id, task))
    }

    public func cancelAll() {
        for watch in watches { watch.task.cancel() }
        watches.removeAll()
    }

    /// Number of watches in flight. For tests.
    var activeCount: Int { watches.count }

    /// The whole observation, as a pure-ish function of a prober and a clock. `nil` when cancelled.
    nonisolated static func observe(
        inserted: String,
        prober: any FieldProbing,
        sleep: @Sendable (TimeInterval) async throws -> Void
    ) async -> EditCheck? {
        await observeDetailed(inserted: inserted, prober: prober, sleep: sleep, findSubstitutions: false)?.check
    }

    /// The observation, plus — when asked — the words the user replaced.
    ///
    /// The replacements come from the last reading in which the dictation was still recognisable,
    /// the same reading the verdict rests on. That reading is dropped when this returns; only the
    /// handful of replaced words leave it.
    nonisolated static func observeDetailed(
        inserted: String,
        prober: any FieldProbing,
        sleep: @Sendable (TimeInterval) async throws -> Void,
        findSubstitutions: Bool
    ) async -> (check: EditCheck, substitutions: [EditSubstitution])? {
        guard let probe = await prober.captureFocused() else {
            return (EditCheck(outcome: .unmeasured, reason: "The field could not be read."), [])
        }
        var readings: [(at: TimeInterval, value: String?)] = []
        var elapsed: TimeInterval = 0
        var seen = false
        var absentInARow = 0
        var lastRecognisable: String?
        for at in schedule {
            do { try await sleep(at - elapsed) } catch { return nil }
            elapsed = at
            let value = await probe.read()
            readings.append((at, value))
            let present = value.map { EditCheck.match(inserted: inserted, in: $0) != .absent } ?? false
            if present {
                seen = true
                absentInARow = 0
                lastRecognisable = value
            } else if seen {
                absentInARow += 1
                // Gone twice running after being seen: sent, cleared, or moved on. Nothing later can
                // change the verdict, so stop reading somebody else's field.
                if absentInARow >= 2 { break }
            }
        }
        let check = EditCheck.classify(inserted: inserted, readings: readings)
        guard findSubstitutions, check.outcome == .edited, let lastRecognisable else { return (check, []) }
        return (check, EditCheck.substitutions(inserted: inserted, in: lastRecognisable))
    }
}

// MARK: - Accessibility implementation

/// Reads the focused element's `AXValue`. Off the main actor, with a short messaging timeout, so an
/// unresponsive app cannot stall the HUD.
public struct AXFieldProber: FieldProbing {
    public init() {}

    public func captureFocused() async -> (any FieldProbe)? {
        await Task.detached(priority: .utility) { AXFieldProbe.focused() }.value
    }
}

/// `@unchecked Sendable`: `AXUIElement` is an immutable CF reference and the Accessibility API is
/// callable from any thread; the only state here is that reference.
final class AXFieldProbe: FieldProbe, @unchecked Sendable {

    private static let messagingTimeout: Float = 0.5

    private let element: AXUIElement

    private init(element: AXUIElement) {
        self.element = element
    }

    func read() async -> String? {
        await Task.detached(priority: .utility) { self.readNow() }.value
    }

    private func readNow() -> String? {
        Self.copyString(element, kAXValueAttribute as String)
    }

    /// The focused element, if it is a readable, non-secure text field.
    static func focused() -> AXFieldProbe? {
        guard AXIsProcessTrusted() else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, messagingTimeout)
        var element = copyElement(systemWide, kAXFocusedUIElementAttribute as String)
        if element == nil, let front = NSWorkspace.shared.frontmostApplication {
            let app = AXUIElementCreateApplication(front.processIdentifier)
            AXUIElementSetMessagingTimeout(app, messagingTimeout)
            element = copyElement(app, kAXFocusedUIElementAttribute as String)
        }
        guard let element else { return nil }
        AXUIElementSetMessagingTimeout(element, messagingTimeout)

        // Never a password field, whatever it exposes.
        let role = copyString(element, kAXRoleAttribute as String)
        let subrole = copyString(element, kAXSubroleAttribute as String)
        if subrole == (kAXSecureTextFieldSubrole as String) || role == "AXSecureTextField" { return nil }

        // Readable now, or not worth watching.
        guard copyString(element, kAXValueAttribute as String) != nil else { return nil }
        return AXFieldProbe(element: element)
    }

    private static func copyElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var out: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &out) == .success,
              let out, CFGetTypeID(out) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(out, to: AXUIElement.self)
    }

    private static func copyString(_ element: AXUIElement, _ attribute: String) -> String? {
        var out: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &out) == .success,
              let out, CFGetTypeID(out) == CFStringGetTypeID() else { return nil }
        return (out as! CFString) as String
    }
}
