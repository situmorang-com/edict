import AppKit
import Foundation
import Testing
@testable import EdictKit

/// The paste read receipt, and what Edict concludes from it.
///
/// Nothing here touches the general pasteboard. The receipt's bookkeeping is driven directly, and
/// the one test that needs a real pasteboard uses a private named one — an agent emptied the user's
/// clipboard once, and a test that pastes is a test that can do it again.
@Suite("Paste receipt")
struct PasteReceiptTests {

    // MARK: The receipt

    @Test("Nobody has read it yet")
    func neverRead() {
        let receipt = PasteReceipt(text: "hello")
        #expect(receipt.state == .neverRead)
        receipt.markPosted()
        #expect(receipt.state == .neverRead)
        #expect(receipt.readAfterPostMs == nil)
    }

    @Test("A read after Cmd-V is the target's")
    func readAfterPost() {
        let receipt = PasteReceipt(text: "hello")
        receipt.markPosted()
        receipt.noteRead()
        #expect(receipt.state == .readAfterPost)
        #expect(receipt.readAfterPostMs != nil)
    }

    @Test("A read before Cmd-V spends the receipt, and a later read cannot buy it back")
    func readBeforePost() {
        let receipt = PasteReceipt(text: "hello")
        receipt.noteRead()                 // a clipboard manager, reacting to the change itself
        receipt.markPosted()
        receipt.noteRead()                 // measured: the provider is asked once, so this never happens
        #expect(receipt.state == .readBeforePost)
        #expect(receipt.readAfterPostMs == nil)
    }

    @Test("The promise is kept on a private pasteboard, and keeping it is recorded")
    func promiseOnAPrivatePasteboard() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.edict.tests.receipt.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        let receipt = PasteReceipt(text: "the quick brown fox")
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        #expect(item.setDataProvider(receipt, forTypes: [.string]))
        #expect(pasteboard.writeObjects([item]))
        #expect(receipt.state == .neverRead)

        receipt.markPosted()
        // Reading in-process asks the provider synchronously, which is all this needs.
        #expect(pasteboard.string(forType: .string) == "the quick brown fox")
        #expect(receipt.state == .readAfterPost)
    }

    // MARK: What the two signals add up to

    @Test("The field's own answer always wins")
    func fieldWins() {
        for receipt in [PasteReceipt.State.unused, .neverRead, .readBeforePost, .readAfterPost] {
            #expect(TextInjector.pasteEvidence(proved: true, receipt: receipt) == .fieldChanged)
            #expect(TextInjector.pasteEvidence(proved: false, receipt: receipt) == .fieldUnchanged)
            #expect(TextInjector.restoreDecision(proved: true, receipt: receipt) == .now)
            #expect(TextInjector.restoreDecision(proved: false, receipt: receipt) == .now)
        }
    }

    @Test("An unreadable field is decided by the receipt")
    func receiptDecidesTheRest() {
        #expect(TextInjector.pasteEvidence(proved: nil, receipt: .readAfterPost) == .readByTarget)
        #expect(TextInjector.pasteEvidence(proved: nil, receipt: .neverRead) == .neverRead)
        #expect(TextInjector.pasteEvidence(proved: nil, receipt: .readBeforePost) == .assumed)
        #expect(TextInjector.pasteEvidence(proved: nil, receipt: .unused) == .assumed)
    }

    @Test("The clipboard is never restored under a paste nobody has read")
    func neverRestoreUnread() {
        #expect(TextInjector.restoreDecision(proved: nil, receipt: .neverRead) == .leaveText, """
            with nothing read, restoring puts the old clipboard back under a paste that may still \
            be on its way — the bug the timer caused
            """)
    }

    @Test("A read receipt replaces the timer; a spent or absent one falls back to it")
    func timerOnlyWithoutEvidence() {
        #expect(TextInjector.restoreDecision(proved: nil, receipt: .readAfterPost) == .afterQuiet)
        #expect(TextInjector.restoreDecision(proved: nil, receipt: .readBeforePost) == .afterBudget)
        #expect(TextInjector.restoreDecision(proved: nil, receipt: .unused) == .afterBudget)
    }

    @Test("The waits are the ones written down")
    func constants() {
        #expect(TextInjector.receiptBudgetMs == 1000)
        #expect(TextInjector.receiptQuietMs == 150)
        #expect(TextInjector.receiptBudgetMs > TextInjector.settleBudgetMs)
    }

    // MARK: The gate

    @Test("A closed gate reports what was left on the clipboard, and that nothing was attempted")
    func closedGate() async {
        let written = Cell()
        let injector = TextInjector(
            policies: InjectPolicyStore(defaults: EphemeralDefaults()),
            gate: { .closed },
            writeClipboard: { text in written.set(text); return 1 }
        )
        let report = await injector.injectReporting(
            "line one\nline two",
            into: InjectionTarget(bundleID: "com.mitchellh.ghostty", appName: "Ghostty"),
            options: InjectionOptions(caretFit: CaretFit(), restoreClipboardOnRead: true)
        )
        #expect(report.outcome == .clipboardOnly)
        #expect(report.evidence == .notAttempted)
        // What was typed is the collapsed text, and it is the same text that reached the clipboard.
        #expect(report.typed == "line one line two")
        #expect(written.get() == "line one line two")
        #expect(report.fit.isEmpty)
    }

    @Test("Every evidence value that claims something has a sentence")
    func sentences() {
        for evidence in InjectionEvidence.allCases where evidence != .notAttempted {
            #expect(evidence.sentence?.isEmpty == false)
        }
        #expect(InjectionEvidence.notAttempted.sentence == nil)
    }
}

private final class Cell: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?
    func set(_ value: String) { lock.withLock { stored = value } }
    func get() -> String? { lock.withLock { stored } }
}

/// Where a finished utterance's words go.
@MainActor
@Suite("Spoken commands — routing")
struct SpeechRoutingTests {

    @Test("An instruction whose popup has gone is dropped, never typed")
    func abandonedInstructionIsDiscarded() {
        #expect(DictationController.routing(isInstruction: true, popupListening: false, origin: .hotkey) == .discard, """
            the popup stopped listening while the instruction was being spoken, and the words were \
            typed over the text the user had selected
            """)
    }

    @Test("An instruction with the popup still listening goes to the popup")
    func instruction() {
        #expect(DictationController.routing(isInstruction: true, popupListening: true, origin: .hotkey) == .handToPopup)
    }

    @Test("A hold that was already under way when the popup started listening goes to the popup")
    func lateListener() {
        #expect(DictationController.routing(isInstruction: false, popupListening: true, origin: .hotkey) == .handToPopup)
    }

    @Test("Ordinary dictation is typed")
    func dictation() {
        #expect(DictationController.routing(isInstruction: false, popupListening: false, origin: .hotkey) == .type)
        #expect(DictationController.routing(isInstruction: false, popupListening: false, origin: .app) == .type)
    }

    @Test("A recording started from Edict's own window is never taken as an instruction")
    func appOrigin() {
        #expect(DictationController.routing(isInstruction: false, popupListening: true, origin: .app) == .type)
    }
}
