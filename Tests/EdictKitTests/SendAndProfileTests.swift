import Foundation
import Testing
@testable import EdictKit

/// A dictation that ends by asking to be sent.
@Suite("Send phrase")
struct SendPhraseTests {

    private let phrases = Settings.Default.sendPhrases

    @Test("The phrase comes off the end, with the comma the engine joined it on with")
    func englishAsTheEngineWritesIt() {
        // Verbatim from the engine probe: "Remind me to call Budi tomorrow send it".
        let result = SendPhrase.strip("Remind me to call Budi tomorrow, send it", phrases: phrases)
        #expect(result.matched)
        #expect(result.text == "Remind me to call Budi tomorrow")
    }

    @Test("A full stop after the phrase goes with it, and one before it stays")
    func punctuation() {
        #expect(SendPhrase.strip("See you at five. Send it.", phrases: phrases).text == "See you at five.")
        #expect(SendPhrase.strip("See you at five, send it!", phrases: phrases).text == "See you at five")
    }

    @Test("Indonesian, where the engine joins the phrase on with nothing at all")
    func indonesian() {
        let result = SendPhrase.strip("Tolong ingatkan saya besok kirim sekarang", phrases: phrases)
        #expect(result.matched)
        #expect(result.text == "Tolong ingatkan saya besok")
    }

    @Test("The bare word \"kirim\" at the end of a sentence is a sentence")
    func indonesianOrdinarySpeech() {
        let said = "Tolong ingatkan saya besok kirim"
        #expect(SendPhrase.strip(said, phrases: phrases) == .init(text: said, matched: false))
    }

    @Test("The phrase anywhere but the end is ordinary speech")
    func notAtTheEnd() {
        let said = "Send it to Budi tomorrow"
        #expect(SendPhrase.strip(said, phrases: phrases) == .init(text: said, matched: false))
        let middle = "When it is ready, send it to the team."
        #expect(!SendPhrase.strip(middle, phrases: phrases).matched)
    }

    @Test("Only whole words: \"resend it\" is not \"send it\"")
    func wholeWords() {
        let said = "Please resend it"
        #expect(!SendPhrase.strip(said, phrases: phrases).matched)
    }

    @Test("The phrase alone is a request to send what is already there")
    func alone() {
        let result = SendPhrase.strip("Send it.", phrases: phrases)
        #expect(result.matched)
        #expect(result.text.isEmpty)
    }

    @Test("Case does not matter, and the longest phrase wins")
    func caseAndLength() {
        #expect(SendPhrase.strip("Okay SEND IT", phrases: phrases).text == "Okay")
        let result = SendPhrase.strip("Done, send it now", phrases: ["send it", "send it now"])
        #expect(result.text == "Done")
    }

    @Test("No phrases, an empty dictation and blank entries all match nothing")
    func degenerate() {
        #expect(!SendPhrase.strip("Okay, send it", phrases: []).matched)
        #expect(!SendPhrase.strip("", phrases: phrases).matched)
        #expect(!SendPhrase.strip("Okay, send it", phrases: ["", "   "]).matched)
    }
}

/// When a Return may be pressed for the user, and when it may not.
@MainActor
@Suite("Pressing Return")
struct PressReturnTests {

    @Test("An app set to send every dictation always may; the phrase may anywhere but a terminal")
    func mayPress() {
        let chat = "com.example.chat"
        #expect(DictationController.mayPressReturn(bundleID: chat, phraseMatched: false, autoSendApps: [chat]))
        #expect(DictationController.mayPressReturn(bundleID: chat, phraseMatched: true, autoSendApps: []))
        #expect(!DictationController.mayPressReturn(bundleID: chat, phraseMatched: false, autoSendApps: []))
        #expect(!DictationController.mayPressReturn(bundleID: nil, phraseMatched: true, autoSendApps: []))
    }

    @Test("\"Send it\" never runs a command in a terminal that was not opted in by name")
    func terminals() {
        for terminal in InjectSeed.terminalBundles {
            #expect(!DictationController.mayPressReturn(bundleID: terminal, phraseMatched: true, autoSendApps: []), """
                a Return in \(terminal) executes the line, and "send it" is an ordinary way to end a sentence
                """)
            #expect(DictationController.mayPressReturn(bundleID: terminal, phraseMatched: true, autoSendApps: [terminal]))
        }
    }

    @Test("Return follows only an insertion that was proved")
    func onlyAfterProof() {
        func report(_ outcome: InjectionOutcome, _ evidence: InjectionEvidence) -> InjectionReport {
            InjectionReport(outcome: outcome, typed: "hello", evidence: evidence)
        }
        #expect(DictationController.landedForCertain(report(.paste, .fieldChanged)))
        #expect(DictationController.landedForCertain(report(.accessibility, .fieldChanged)))
        #expect(DictationController.landedForCertain(report(.paste, .readByTarget)))
        #expect(!DictationController.landedForCertain(report(.paste, .assumed)), """
            an assumed paste may have gone nowhere, and Return would send whatever was in the field before
            """)
        #expect(!DictationController.landedForCertain(report(.keystrokes, .typed)))
        #expect(!DictationController.landedForCertain(report(.clipboardOnly, .neverRead)))
        #expect(!DictationController.landedForCertain(report(.clipboardOnly, .fieldUnchanged)))
    }

    @Test("With the injection gate closed, nothing is pressed")
    func gateClosed() async {
        let injector = TextInjector(
            policies: InjectPolicyStore(defaults: EphemeralDefaults()),
            gate: { .closed },
            writeClipboard: { _ in 1 }
        )
        let target = InjectionTarget(bundleID: "com.example.chat", appName: "Chat")
        #expect(await injector.returnRefusal(for: target, sameField: true) == .gateClosed)
        #expect(await injector.pressReturn(into: target) == false)
    }

    @Test("With the gate open but another app in front, nothing is pressed")
    func focusMoved() async {
        let injector = TextInjector(
            policies: InjectPolicyStore(defaults: EphemeralDefaults()),
            gate: { .init(axTrusted: true, canPostEvents: true, secureInputEnabled: false) },
            writeClipboard: { _ in 1 }
        )
        // No app has this bundle id, so whatever is in front is not it.
        let target = InjectionTarget(bundleID: "com.edict.tests.nothing-is-called-this", appName: "Nothing")
        #expect(await injector.returnRefusal(for: target, sameField: true) == .focusMoved)
    }
}

/// Which language an utterance starts in, per app.
@MainActor
@Suite("Per-app language")
struct AppLanguageTests {

    @Test("The modifier flips whatever the app starts in")
    func truthTable() {
        // An ordinary app: plain is primary, the modifier is secondary.
        #expect(!DictationController.wantsSecondary(alternate: false, appLanguage: .primary, hasSecondary: true))
        #expect(DictationController.wantsSecondary(alternate: true, appLanguage: .primary, hasSecondary: true))
        // An app that starts in the second language: plain is secondary, the modifier is primary.
        #expect(DictationController.wantsSecondary(alternate: false, appLanguage: .secondary, hasSecondary: true))
        #expect(!DictationController.wantsSecondary(alternate: true, appLanguage: .secondary, hasSecondary: true))
    }

    @Test("With no second language there is nothing to start in and nothing to flip to")
    func noSecondLanguage() {
        for alternate in [false, true] {
            for language in AppLanguage.allCases {
                #expect(!DictationController.wantsSecondary(
                    alternate: alternate, appLanguage: language, hasSecondary: false))
            }
        }
    }
}

/// What the HUD says about the new states.
@MainActor
@Suite("HUD — locked, opening, and why this language")
struct HUDStateTests {

    @Test("Arming no longer claims to be listening")
    func arming() {
        let text = HUDContent.placeholder(phase: .arming, locked: false, stopGlyph: "⌥", languageReason: nil)
        #expect(!text.lowercased().contains("listening"))
        #expect(text.contains("microphone"))
    }

    @Test("A locked recording says how to stop it")
    func locked() {
        let text = HUDContent.placeholder(phase: .listening, locked: true, stopGlyph: "⌥", languageReason: "Indonesian in Chat")
        #expect(text.contains("⌥"))
        #expect(text.lowercased().contains("stop"))
    }

    @Test("A language chosen by an app's rule says so")
    func reason() {
        let text = HUDContent.placeholder(phase: .listening, locked: false, stopGlyph: "⌥", languageReason: "Indonesian in Chat")
        #expect(text.contains("Indonesian in Chat"))
        #expect(HUDContent.placeholder(phase: .listening, locked: false, stopGlyph: "⌥", languageReason: nil) == "Speak now")
    }

    @Test("The status channel has its own word for a locked recording")
    func statusCondition() {
        #expect(AppModel.condition(for: .listening, notice: nil, locked: true) == .locked)
        #expect(AppModel.condition(for: .listening, notice: nil, locked: false) == .listening)
        // Locked is about listening only: once the key is pressed again it is an ordinary finish.
        #expect(AppModel.condition(for: .transcribing, notice: nil, locked: true) == .transcribing)
        #expect(AppModel.condition(for: .arming, notice: nil, locked: true) == .armed)
    }
}
