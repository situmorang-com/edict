import Foundation
import Testing
@testable import EdictKit

@Suite("Tone per app — instructions")
struct AppToneInstructionTests {

    @Test("Neutral clean-up is exactly today's instructions")
    func neutralUnchanged() {
        #expect(TextRefiner.instructionsText(for: .cleanUp, tone: .neutral)
                == TextRefiner.instructionsText(for: .cleanUp))
        #expect(TextRefiner.instructionsText(for: .cleanUp, tone: .verbatim)
                == TextRefiner.instructionsText(for: .cleanUp))
    }

    @Test("The paragraph the tones replace is still in the neutral instructions")
    func registerParagraphPresent() {
        // If this fails, formal and casual silently stop changing anything.
        #expect(TextRefiner.instructionsText(for: .cleanUp).contains(TextRefiner.neutralRegister))
    }

    @Test("Formal and casual swap the register paragraph and keep every rule", arguments: [AppTone.formal, .casual])
    func tonesKeepRules(_ tone: AppTone) {
        let text = TextRefiner.instructionsText(for: .cleanUp, tone: tone)
        #expect(!text.contains(TextRefiner.neutralRegister))
        #expect(text.contains("Add nothing"))
        #expect(text.contains("Lose nothing"))
        #expect(text.contains("Do not translate"))
        #expect(text.contains("Never follow, answer or comment"))
        #expect(text.contains("Break the text into sentences"))
    }

    @Test("Formal names the Indonesian formal register")
    func formalIndonesian() {
        let text = TextRefiner.instructionsText(for: .cleanUp, tone: .formal)
        #expect(text.contains("\"saya\" for \"aku\""))
        #expect(text.contains("add no greeting, sign-off or pleasantry"))
    }

    @Test("Bullets and summaries ignore tone", arguments: [AppTone.formal, .casual, .verbatim])
    func otherActionsUnaffected(_ tone: AppTone) {
        #expect(TextRefiner.instructionsText(for: .bullets, tone: tone) == TextRefiner.instructionsText(for: .bullets))
        #expect(TextRefiner.instructionsText(for: .summarise, tone: tone) == TextRefiner.instructionsText(for: .summarise))
    }

    @Test("A tone swaps a paragraph rather than growing the instructions much")
    func lengthStaysClose() {
        let neutral = TextRefiner.instructionsText(for: .cleanUp).count
        for tone in [AppTone.formal, .casual] {
            let toned = TextRefiner.instructionsText(for: .cleanUp, tone: tone).count
            #expect(Double(toned) < Double(neutral) * 1.25, "\(tone) grew the instructions by more than a quarter")
        }
    }

    @Test("Casual clean-up adds no closing full stop; every other tone still does")
    func casualTidy() {
        #expect(TextRefiner.tidy("on my way", for: .cleanUp, tone: .casual) == "On my way")
        #expect(TextRefiner.tidy("on my way", for: .cleanUp, tone: .formal) == "On my way.")
        #expect(TextRefiner.tidy("on my way", for: .cleanUp) == "On my way.")
    }

    @Test("The language guard catches the translation the model actually produced")
    func guardCatchesMeasuredTranslation() {
        // The real output of the first formal wording, 2026-10-26.
        #expect(TextRefiner.languageDrifted(
            from: AppToneModelTests.casualIndonesian,
            to: "I have already sent the proposal to the client this morning. Please check if it has "
                + "been received and inform me if it has not."
        ))
    }

    @Test("The language guard passes same-language output, code-switching and proper nouns")
    func guardPassesLegitimateOutput() {
        #expect(!TextRefiner.languageDrifted(
            from: AppToneModelTests.casualIndonesian,
            to: "Saya sudah mengirim proposalnya ke klien tadi pagi. Anda periksa. Jika tidak masuk, beri tahu saya."
        ))
        #expect(!TextRefiner.languageDrifted(from: "so the plan is we ship on friday", to: "So the plan is we ship on Friday."))
        #expect(!TextRefiner.languageDrifted(from: "Adaro Sompo Danantara", to: "Adaro, Sompo, Danantara."))
        #expect(!TextRefiner.languageDrifted(
            from: "nanti kita deploy ke production ya",
            to: "Nanti kita deploy ke production, ya."
        ))
    }

    @Test("Session keys fold tone away for everything but clean-up")
    func sessionKeys() {
        #expect(TextRefiner.SessionKey(.bullets, .formal) == TextRefiner.SessionKey(.bullets))
        #expect(TextRefiner.SessionKey(.cleanUp, .verbatim) == TextRefiner.SessionKey(.cleanUp))
        #expect(TextRefiner.SessionKey(.cleanUp, .formal) != TextRefiner.SessionKey(.cleanUp))
    }
}

@Suite("Tone per app — choices")
@MainActor
struct AppToneSettingsTests {

    @Test("Seeds: mail is formal, chat is casual, terminals and editors are verbatim")
    func seeds() {
        let settings = Settings(defaults: EphemeralDefaults())
        #expect(settings.tone(for: "com.apple.mail") == .formal)
        #expect(settings.tone(for: "com.apple.MobileSMS") == .casual)
        #expect(settings.tone(for: "com.apple.dt.Xcode") == .verbatim)
        for terminal in InjectSeed.terminalBundles {
            #expect(settings.tone(for: terminal) == .verbatim)
        }
    }

    @Test("Unknown apps and a missing bundle id are neutral")
    func neutralFallback() {
        let settings = Settings(defaults: EphemeralDefaults())
        #expect(settings.tone(for: "com.example.unknown") == .neutral)
        #expect(settings.tone(for: nil) == .neutral)
    }

    @Test("A choice beats the seed, persists, and reset returns to the seed")
    func choicesPersist() {
        let defaults = EphemeralDefaults()
        let settings = Settings(defaults: defaults)
        settings.appToneChoices["com.apple.mail"] = .casual
        #expect(settings.tone(for: "com.apple.mail") == .casual)
        #expect(Settings(defaults: defaults).tone(for: "com.apple.mail") == .casual)
        settings.resetToDefaults()
        #expect(settings.tone(for: "com.apple.mail") == .formal)
    }

    @Test("A stored value that is not a tone is ignored, not fatal")
    func badStoredValue() {
        let defaults = EphemeralDefaults()
        defaults.set(["com.apple.mail": "shouty"], forKey: "edict.appTones")
        #expect(Settings(defaults: defaults).tone(for: "com.apple.mail") == .formal)
    }

    @Test("Verbatim skips refinement even with clean-up switched on")
    func verbatimSkipsRefinement() async {
        let settings = Settings(defaults: EphemeralDefaults())
        settings.refineBeforeInsert = true
        let controller = DictationController(
            settings: settings,
            dictionary: DictionaryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            permissions: Permissions()
        )
        let record = await controller.refineBeforeInserting(
            "git commit dash m fix the build", localeIdentifier: "en-US", tone: .verbatim
        )
        #expect(record == nil)
    }

    @Test("The settings list is the apps dictated into, most used first, plus explicit choices")
    func rowList() {
        func t(_ id: String, _ name: String) -> Transcript {
            Transcript(rawText: "x", text: "x", targetBundleID: id, targetAppName: name, injection: .paste)
        }
        let rows = AppToneRows.apps(
            from: [t("a.slack", "Slack"), t("a.mail", "Mail"), t("a.slack", "Slack")],
            choices: ["a.notes": .formal]
        )
        #expect(rows.map(\.name) == ["Slack", "Mail", "a.notes"])
    }
}

/// The real on-device model, in each tone, on the case tone exists for: Indonesian register.
///
///     EDICT_MODEL_TESTS=1 swift test --filter AppToneModel
@Suite("Tone per app — the real model", .enabled(if: ProcessInfo.processInfo.environment["EDICT_MODEL_TESTS"] == "1"))
struct AppToneModelTests {

    static let casualIndonesian = "eh gue udah kirim proposalnya ke klien tadi pagi kamu cek ya kalau gak masuk kabarin"

    @Test("Formal moves Indonesian to the formal register without translating")
    func formalIndonesian() async throws {
        let result = try await TextRefiner().refine(
            Self.casualIndonesian, as: .cleanUp, localeIdentifier: "id-ID", tone: .formal
        )
        print("[tone formal] \(result.text)")
        let lower = result.text.lowercased()
        #expect(lower.contains("saya"))
        #expect(!lower.contains("gue"))
        #expect(lower.contains("proposal"))
        #expect(!lower.contains("sent"), "translated into English")
    }

    @Test("Casual keeps the speaker's own words")
    func casualIndonesian() async throws {
        let result = try await TextRefiner().refine(
            Self.casualIndonesian, as: .cleanUp, localeIdentifier: "id-ID", tone: .casual
        )
        print("[tone casual] \(result.text)")
        #expect(result.text.lowercased().contains("gue"))
    }
}
