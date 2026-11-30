import AppKit
import ApplicationServices
import Foundation

/// Reads the text of the focused window through Accessibility, for `ScreenTerms`.
///
/// No screenshot and no OCR: Accessibility is a permission Edict already holds, and it returns
/// text rather than pixels. Bounded three ways, because this runs at the start of every dictation
/// when the feature is on and the user is waiting to speak — a ceiling on elements visited, a
/// ceiling on characters kept, and a wall-clock deadline after which it returns what it has.
///
/// What it reads is used once, to bias one utterance, and is then gone. It is never stored and
/// never logged; the log line carries counts.
public enum ScreenReader {

    static let maxElements = 400
    static let maxCharacters = 20_000
    /// Inside the 280 ms between a hold arming and its language being settled, so on a normal
    /// press this costs the user nothing they can perceive.
    static let deadline: TimeInterval = 0.25
    private static let messagingTimeout: Float = 0.15

    private static let textRoles: Set<String> = [
        kAXStaticTextRole as String, kAXTextAreaRole as String, kAXTextFieldRole as String,
        "AXHeading", "AXLink", "AXCell",
    ]

    /// The focused window's visible text, one element per line, or `nil` when nothing could be read.
    public static func focusedWindowText() -> String? {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let started = Date()
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, messagingTimeout)
        guard let window = element(root, kAXFocusedWindowAttribute as String) else { return nil }

        var lines: [String] = []
        var characters = 0
        var visited = 0
        var queue: [AXUIElement] = [window]
        var head = 0
        while head < queue.count, visited < maxElements, characters < maxCharacters,
              Date().timeIntervalSince(started) < deadline {
            let current = queue[head]
            head += 1
            visited += 1
            AXUIElementSetMessagingTimeout(current, messagingTimeout)

            let role = string(current, kAXRoleAttribute as String)
            let subrole = string(current, kAXSubroleAttribute as String)
            // Never a password field, and never anything underneath one.
            if subrole == (kAXSecureTextFieldSubrole as String) || role == "AXSecureTextField" { continue }

            if let role, textRoles.contains(role) {
                for attribute in [kAXValueAttribute as String, kAXTitleAttribute as String] {
                    if let text = string(current, attribute), !text.isEmpty {
                        let piece = String(text.prefix(2_000))
                        lines.append(piece)
                        characters += piece.count
                        break
                    }
                }
            }
            if let children = elements(current, kAXChildrenAttribute as String) {
                queue.append(contentsOf: children.prefix(maxElements - queue.count))
            }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private static func element(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        var out: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, attribute as CFString, &out) == .success,
              let out, CFGetTypeID(out) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(out, to: AXUIElement.self)
    }

    private static func elements(_ parent: AXUIElement, _ attribute: String) -> [AXUIElement]? {
        var out: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, attribute as CFString, &out) == .success,
              let array = out as? [AnyObject] else { return nil }
        return array.compactMap { item in
            CFGetTypeID(item) == AXUIElementGetTypeID() ? unsafeDowncast(item, to: AXUIElement.self) : nil
        }
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var out: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &out) == .success,
              let out, CFGetTypeID(out) == CFStringGetTypeID() else { return nil }
        return (out as! CFString) as String
    }
}
