# Edict — recon findings

Everything below was established empirically on this machine by probe agents that compiled and ran real code
(macOS 27.0, Apple M5 Pro, Xcode 26.5, Swift 6.3.2). Verified working snippets are in the scratchpad at
`recon/snippets/` — prefer copying those over re-deriving anything here.

Treat this file as the authority when it disagrees with your instincts about these APIs. They are new and
under-documented, and most of the findings below are counter-intuitive.


---

## Speech engine — DictationTranscriber / SpeechAnalyzer

**Verified:** True

### Summary

Built and RAN a SwiftPM probe at <scratch> (17 files, clean `swift build`, Swift 6 mode, platform .macOS("26.0")). SpeechTranscriber.isAvailable=true; 45 supported locales, 9 installed (all English incl. en-US); en-US/en_US both resolve via supportedLocale(equivalentTo:); assets were already installed so downloadAndInstall() was never needed (request returned nil in 0.07s). THE HEADLINE FINDING IS NEGATIVE-THEN-POSITIVE: AnalysisContext.contextualStrings[.general] has ZERO measurable effect on SpeechTranscriber (byte-identical output across 4 audio files x {no ctx, 9 strings, 200 strings, setContext mid-stream}), but it WORKS on DictationTranscriber — "Visa and soup base and anthropic" became "Vercel and Supabase and Anthropic", "Claude code" became "Claude Code", deterministically and repeatably. Edict must therefore use DictationTranscriber, not SpeechTranscriber. setContext() mid-stream is a silent no-op in both modules: context must be passed to SpeechAnalyzer.init(analysisContext:). The SFSpeechLanguageModel / ContentHint.customizedLanguage custom-LM path builds and loads without error but also had ZERO effect at weights nil/0.3/1.0 — do not use it. Volatile results REPLACE a tail whose range.start equals the previous final's range end, so committed = concat(finals in arrival order) and display = committed + volatileTail; naive appending produced 7310 chars vs 412 correct (17.7x bloat). One SpeechAnalyzer CANNOT be reused per utterance: finalize(through:) deadlocks forever while the AsyncStream is open, and start() on a finished analyzer silently no-ops with a dead results sequence — rebuild per utterance, which costs only ~2.5ms once the process is warm (~50ms cold). transcriptionConfidence requires an explicit custom Preset (named presets have attributeOptions=[]) and is strongly discriminative: misheard "Visa" scored 0.05, "Versa" 0.37, vs "deploy" 0.998.

### Traps

**contextualStrings[.general] is a COMPLETE NO-OP on SpeechTranscriber. Verified across 4 audio files x 4 configurations (no context / 9 strings at init / setContext mid-stream / 200 strings at init) — every transcript was byte-identical. The context IS retained (reading back `await analyzer.context.contextualStrings[.general]` returns the 9 strings), it just does not influence decoding.**

> Use DictationTranscriber instead of SpeechTranscriber. There, contextualStrings demonstrably works: long.aiff went from "...proper nouns like Visa and soup base and anthropic." to "...proper nouns like Vercel and Supabase and Anthropic" and "Claude code" -> "Claude Code", repeatably and deterministically. DictationTranscriber is also the semantically correct module for a dictation app and adds TranscriptionOption.punctuation.

**SpeechAnalyzer.setContext(_:) mid-stream silently does nothing. It does not throw, but the transcript is byte-identical to the no-context run in every single test (all 4 files, both modules). You cannot change the dictionary during an utterance.**

> Pass AnalysisContext to SpeechAnalyzer.init(inputSequence:modules:options:analysisContext:) before prepareToAnalyze. Since Edict rebuilds the analyzer per utterance anyway, read the user dictionary at key-down and hand it to init. Dictionary edits take effect on the NEXT utterance.

**The documented custom-language-model path (SFCustomLanguageModelData -> export(to:) -> SFSpeechLanguageModel.prepareCustomLanguageModel -> DictationTranscriber.ContentHint.customizedLanguage) builds successfully (lm + vocab files created, no error thrown, 0.6s prepare) but has ZERO effect on output. Tested at weight nil, 0.3, and 1.0 with phrase counts and template generators; all three produced transcripts byte-identical to the no-hint baseline.**

> Do not build this. It is ~200 lines of machinery and a 0.6s per-dictionary-change compile step for no benefit on this OS build. Use contextualStrings on DictationTranscriber instead — it is one line and it works.

**Naive appending of result.text is the classic catastrophic bug. Volatile results are cumulative-from-the-last-final, so concatenating every event on a 24s utterance produced 7310 characters instead of the correct 412 (17.7x bloat).**

> Volatile results REPLACE the tail; final results append. Empirically: a volatile result's range.start always equals the previous final's range.end (and 0 before the first final). So committed = concat(finals in arrival order), display = committed + volatileTail, and volatileTail is cleared on every final. Final segment text already carries its own leading space (" It runs entirely...") — do NOT insert separators yourself.

**Final result ranges are disjoint and monotonic but NOT always contiguous. On the 24s clip the ranges were [0..3.300], [3.300..7.800], [7.800..14.520], [14.640..24.120] — note the 120ms gap before the last one. Code that asserts range.start == previousEnd will fail.**

> Do not require contiguity. Append finals in arrival order and only dedupe on exact CMTimeRangeEqual. Also note the volatile range.end runs ahead of the final's end (24.188 vs 24.120), so never use volatile ranges for bookkeeping.

**One SpeechAnalyzer CANNOT be reused across push-to-talk utterances. `finalize(through: exactEndTime)` DEADLOCKS FOREVER while the AsyncStream continuation is still open (verified: blocked past a 6s watchdog, process had to be SIGKILLed). And after finalizeAndFinishThroughEndOfInput(), calling start(inputSequence:) again does NOT throw — it silently no-ops because transcriber.results is a one-shot sequence that has already terminated, so the second utterance is lost with no error.**

> Build a fresh module + fresh SpeechAnalyzer per utterance. It is cheap: after the first one in the process, module init + analyzer init + prepareToAnalyze totals ~2.5ms (vs ~26-50ms for the very first). Call a throwaway warmUp() at app launch to pay the cold cost before the user's first hotkey press.

**SpeechAnalyzer(inputAudioFile:modules:) ALREADY STARTS analysis. Calling analyzeSequence(from:) afterwards is an unrecoverable EXC_BREAKPOINT trap (not a throw): "Failed precondition: SpeechAnalyzer: Cannot simultaneously analyze multiple input sequences". Process exits 133.**

> Pick one: either init(inputAudioFile:...finishAfterFile:) and just consume results, OR the plain init(modules:options:) followed by analyzeSequence(from: file). Never both. (The plain-init + analyzeSequence path transcribed a 3.375s file in 0.267s wall = ~12.6x realtime.)

**AssetInventory.reserve(locale:) is effectively REQUIRED, and omitting it is silent today but fatal later. Without it the framework logs "Cannot use modules with unallocated locales [en_US (fixed en_US)]. Currently allocated locales are []. This will be an error in a future release!" — transcription still works now, but will break on a future OS.**

> Call AssetInventory.reserve(locale: canonicalLocale) once at launch, before constructing any module. Note reserve() returns false when the locale was ALREADY reserved (false is not an error) and throws SFSpeechErrorDomain Code=11 "Too many allocated locales, 5 maximum" when the 5 slots are full.

**AssetInventory.release(reservedLocale:) matches on the raw Locale.identifier STRING, not on locale equivalence. release(Locale(identifier: "en-US")) returns false and does nothing, because the stored reservation's identifier is "en_US" (underscore). Since reservations PERSIST ACROSS PROCESS LAUNCHES (keyed by client id / bundle identifier), an app that reserves with hyphens and releases with hyphens permanently leaks all 5 slots and then can never reserve again.**

> Only ever pass Locale objects obtained from `await AssetInventory.reservedLocales` to release(). Doing that returned true and correctly emptied the list. Edict should also implement the eviction fallback shown in prepareLocale(): on a Code=11 throw, release everything from reservedLocales then retry.

**AssetInventory.status(forModules:) returns .supported — not .installed — for a locale whose assets ARE on disk but which this app has not reserved. Proven directly: with en-AU/en-CA/en-GB/en-US/ja-JP reserved, all 9 installed English locales reported .installed if reserved and .supported if not. Gating a download on `status != .installed` will therefore trigger pointless install flows.**

> Reserve FIRST, then check status. Or check membership in `await SpeechTranscriber.installedLocales` (which correctly listed all 9 regardless of reservation). Also note assetInstallationRequest(supporting:) implicitly reserves the locale as a side effect — that is what silently consumed a ja-JP slot during probing.

**supportedLocale(equivalentTo:) resolves a bare language tag arbitrarily and reservation-dependently. Locale(identifier: "en") resolved to en-AU on a clean system, then to en-US after en-US was reserved. Worse, this machine's Locale.current is en_ID, which resolves to en-IN (Indian English) — silently wrong acoustic model for a US-English speaker.**

> Never derive the dictation locale from Locale.current or from a bare language code. Default to an explicit "en-US" and expose a locale picker in Edict's settings, validating the choice through supportedLocale(equivalentTo:) and checking it is non-nil. NOTE, corrected after this probe: id-ID returns nil for SpeechTranscriber but resolves to id_ID for DictationTranscriber, which is the module actually shipped. The two modules have different locale sets.

**The analyzer accepts ONLY 1ch/16000Hz/Int16/interleaved or 1ch/8000Hz/Int16/interleaved (availableCompatibleAudioFormats returned exactly those two). An AVAudioEngine input tap is typically 44.1 or 48kHz Float32 non-interleaved, so feeding tap buffers straight into AnalyzerInput will fail. (The file-based path does convert internally — it swallowed a 22050Hz AIFF — but the streaming path Edict uses does not.)**

> Query SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) and run every mic buffer through an AVAudioConverter into that format before wrapping in AnalyzerInput. See the conversion snippet. Feed ~100ms chunks; the engine emits results in bursts roughly every 0.9s of audio regardless of your chunk size.

**Passing a non-empty contextualStrings list carries a real per-utterance setup cost, and long lists both slow things down and DILUTE the biasing. Measured begin() cost: 0 strings 6.4ms, 5 strings 71ms, 25 strings 99ms, 50 strings 141ms, 100 strings 228ms, 200 strings 577ms, 500 strings 1.61s. And quality degrades: on nouns.aiff a 9-string dictionary fixed both "Wispr Flow" and "Obsidian", but a 200-string dictionary fixed neither.**

> Cap Edict's dictionary at roughly 50 terms and build the Session at key-DOWN so the ~100ms is hidden behind the user's speech onset. If the user needs a larger dictionary, do NOT push it all into contextualStrings — send the top-N most relevant terms and handle the rest with a post-hoc string-replacement pass.

**Volatile text is materially worse than final text and must never be injected. Observed volatile "speecheech transcriber API" -> final "speech transcriber API"; volatile "Val and s the bas and Anthropic" -> final "Versal and Soup the Basin Anthropic"; volatile mid-word fragments like "cl", "whis", "Access" appear constantly.**

> Inject only Sink.committed (finals). Show volatile in the UI as a visually distinct live tail. Note the converse also happens — one segment's volatile said "Claude code" while its final said "claw code" — so never try to 'repair' finals from volatiles.

**cancelAndFinishNow() silently DISCARDS the pending final result. Measured on the same audio: finalizeAndFinishThroughEndOfInput gave 16 events / 1 final / full transcript in 0.129s, while cancelAndFinishNow gave 0 events / 0 finals / empty string in 0.000s.**

> Use finalizeAndFinishThroughEndOfInput() for normal key-release, and cancelAndFinishNow() ONLY for an explicit user abort (Esc). The teardown order that works is exactly: stop feeding -> continuation.finish() -> await finalizeAndFinishThroughEndOfInput() -> await the results-consumer task.

**Named presets carry attributeOptions == [] , so result.text is a single run with no confidence and no time range. Code that iterates runs looking for ConfidenceAttribute will silently find nothing and appear to 'work'.**

> Construct an explicit Preset (or use the full DictationTranscriber initializer) with attributeOptions: [.transcriptionConfidence, .audioTimeRange]. Only then does the AttributedString split into per-word runs carrying a Double confidence.

**Swift 6 strict concurrency rejects the obvious results-consumer shape. `let t = Task { for try await r in transcriber.results { localVar += ... } }` fails with "sending value of non-Sendable type '() async throws -> ()' risks causing data races" because the closure captures mutable local state.**

> Hoist `let results = module.results` (it is Sendable) outside the Task, and accumulate into a lock-protected `final class ... : @unchecked Sendable` (the Sink in the snippet). SpeechTranscriber/DictationTranscriber themselves ARE Sendable (SpeechModule: AnyObject & Sendable), so capturing the module is fine; only raw local vars are the problem. Same issue bites inside AVAudioConverter.convert's @Sendable input block — box the eof flag in a class.

**A SwiftPM executable has no bundle identifier, and Speech logs "Application does not have a bundle identifier; using unstable 'probe-speech' as client identifier". Because locale reservations are keyed to that client id, reservation state is tied to app identity.**

> Harmless for the real Edict.app (it will have a CFBundleIdentifier), but it means probe-measured reservation state does not carry over, and changing Edict's bundle id would orphan its reservations. Keep the bundle id stable.

### Recommendations

- Use DictationTranscriber, NOT SpeechTranscriber, as Edict's engine. It is the only one where contextualStrings biasing works, it exposes TranscriptionOption.punctuation, and it was independently better on proper nouns in the baseline (it produced "Claude code" where SpeechTranscriber produced "claw code"/"code code"). Presets to use: .progressiveLongDictation, or the full initializer with reportingOptions: [.volatileResults] and attributeOptions: [.transcriptionConfidence].
- Adopt a TWO-LAYER dictionary. Layer 1: pass the user's terms as contextualStrings[.general] at analyzer init — this genuinely fixed Vercel, Supabase, Anthropic, Obsidian, and the capitalization of Claude Code. Layer 2: keep a post-hoc string-replacement pass, because biasing is not reliable for every term ("Wispr Flow" was fixed with a 9-term list but not with a 200-term list, and "whisper flow" survived biasing in several runs). Layer 1 alone is not sufficient; layer 2 alone loses the acoustic-level wins.
- Build a fresh module + analyzer per utterance and never attempt reuse. Call a throwaway warmUp() at app launch (0.11-0.15s) to pay the cold model-load cost; every subsequent utterance then costs ~2.5ms of setup with no dictionary, or ~60-140ms with a 5-50 term dictionary. Create the Session on hotkey key-DOWN so even the dictionary cost is hidden behind the user's speech onset.
- Cap the user dictionary at ~50 terms for the contextualStrings layer. Cost is ~65ms fixed plus ~1.5ms per term, and hit rate measurably degrades with list length. If the user's dictionary is larger, rank and send the top ~50 (e.g. by recency/frequency) and let the post-hoc replacement pass handle the tail.
- Drive the UI from Sink.display (committed + volatile tail) but inject only Sink.committed. Render the volatile tail in a dimmed/italic style so the user understands it is provisional — it is frequently wrong mid-word and occasionally disagrees with the final.
- Use transcriptionConfidence to power the dictionary UX. Confidence is strongly discriminative (misheard "Visa"=0.05, "Versa"=0.37, "claw"=0.31, "Superbase"=0.55 versus correct "deploy"=0.998, "I"=0.996). Surface sub-0.5 words in Edict's history view as one-click "add correction to dictionary" suggestions — this makes the dictionary self-populating, which is a genuinely better UX than Wispr Flow's manual list.
- Do NOT build the SFCustomLanguageModelData / SFSpeechLanguageModel custom-LM path. It compiles, exports, and prepares without error but had zero effect on output at every weight tested. It is pure cost.
- Set up locale handling defensively at launch: resolve via supportedLocale(equivalentTo: Locale(identifier: "en-US")), reserve it, and only release Locale objects taken from reservedLocales. Do not trust Locale.current (this machine's en_ID silently resolves to en-IN). Expose an explicit locale picker limited to supportedLocales. Corrected: Indonesian IS supported by DictationTranscriber (verified end to end - a say-generated Indonesian sentence transcribed word-perfect in 0.36s after a 31s asset download); it is only SpeechTranscriber that lacks it.
- Expect ~0.2-0.5s from hotkey release to injectable text (measured: 0.15s for a 4.7s clip, 0.53s for a 24s clip, realtime-paced). Budget the accessibility text-injection work inside that window and show a brief "finalizing" state rather than blocking the UI.
- Skip Parakeet. Integrating NVIDIA Parakeet via Hugging Face on this machine would mean shipping a Python/MLX or CoreML-converted model (roughly 0.6-2.4GB of weights) plus its runtime inside an app that currently has zero third-party dependencies and no Developer ID for signing/notarizing embedded binaries. Apple's engine is already ~12x realtime on-device with working vocabulary biasing and per-word confidence, so put Parakeet behind a `protocol TranscriptionEngine` seam (begin/feed/finishAndCommit mirrors the Session API exactly) and leave it unimplemented unless Apple's accuracy proves inadequate in real use.

### Still unknown

- All audio in this probe came from `say`-generated files converted offline. A live AVAudioEngine mic tap was NOT tested — the format conversion, buffer cadence, and bufferStartTime clocking under a real tap (and whether passing bufferStartTime: nil is preferable to a self-maintained clock) still need a dedicated mic probe. TCC prompts (NSMicrophoneUsageDescription, and whether the new API needs any speech-recognition authorization — we never called SFSpeechRecognizer.requestAuthorization and it worked fine) are unverified for a real .app bundle.
- Why contextualStrings works on DictationTranscriber but not SpeechTranscriber is undocumented and could plausibly change in a point release. Worth re-running phase 5/5d after any macOS update, since Edict's whole dictionary feature depends on it.
- Biasing was inconsistent for "Wispr Flow" specifically (fixed with a 9-term list on one file, not fixed on others). Unclear whether this is about term length, acoustic distance from "whisper", or list position. Testing with real human speech rather than `say` synthesis may behave differently — synthetic TTS audio is unusually clean and may not represent real biasing behaviour.
- SFSpeechLanguageModel.Configuration exposes a `weight` (0.0-1.0, macOS 26+) that had no observable effect here because the whole custom-LM path was inert. If a future OS build activates that path, re-testing weight would be worthwhile.
- Whether contextualStrings weighting can be influenced at all (e.g. by repeating a term in the array) was not tested. If Edict needs stronger biasing for a few critical terms, that is a cheap experiment.
- modelRetention showed no measurable difference in prepareToAnalyze cost (whileInUse/lingering/processLifetime all ~2ms warm), so its real effect is presumably on memory residency over longer idle periods. Not characterized — if Edict's RSS matters when idle, measure .lingering vs .processLifetime over minutes and consider SpeechModels.endRetention().
- DictationTranscriber's volatile/final range semantics were assumed to match SpeechTranscriber's (the Sink accumulator relies on this and produced correct output on all test files), but the range structure was only traced in detail for SpeechTranscriber. Worth a targeted trace before shipping.
- The probe leaked reservation slots during exploration (ja-JP, en-AU, en-CA, en-GB were reserved and later released). Since reservations persist per client id and max out at 5, Edict should log its reservation state at launch during development to catch leaks early.

### Verified snippets

- `speech--…` — EdictTranscriber (production engine, per-utterance): The complete push-to-talk transcription engine: DictationTranscriber + dictionary biasing + correct accumulation + correct teardown. Copy this shape directly. Verified end-to-end in phase 8.
- `speech--…` — Mic/file -> analyzer format conversion: The analyzer accepts ONLY 16000Hz or 8000Hz mono Int16 interleaved. Any other source (AVAudioEngine tap is typically 44.1/48kHz Float32 non-interleaved) must be converted. This is the conversion the streaming path needs.
- `speech--…` — Reading transcriptionConfidence + audioTimeRange off runs: Per-word confidence Double and CMTimeRange. Requires a CUSTOM Preset — the named presets (.transcription, .progressiveTranscription) have attributeOptions == [] and yield a single attribute-free run.

---

## Global push-to-talk hotkey — CGEventTap

**Verified:** True

### Summary

Built and ran <scratch> (swift-tools 6.2, Swift 6 language mode, debug + release, warning-free for the deliverable file). PERMISSION TRUTH: this probe NEVER got Input Monitoring, so I could not observe a single real keystroke — AXIsProcessTrusted()=false, IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)=kIOHIDAccessTypeDenied, CGPreflightListenEventAccess()=false. Everything about press/release *delivery* below is therefore mechanism-level (SDK headers + tap-server readback), not observed-in-the-wild; everything about the decoder, permission APIs, tap lifecycle, mask negotiation and threading IS empirically measured. Mechanism verdict: use CGEvent.tapCreate(.cgSessionEventTap, .headInsertEventTap, .listenOnly) — NSEvent.addGlobalMonitorForEvents is disqualified by two lines in the macOS 26.5 SDK NSEvent.h:541: key events "may only be monitored if ... your application is trusted for accessibility access" (the scarier Accessibility TCC prompt, not Input Monitoring) and "your handler will not be called for events that are sent to your own application" (so PTT would die whenever Edict's own window is focused). Three hard permission gotchas measured: (a) a .listenOnly tapCreate returns a NON-NIL CFMachPort even when access is denied, and that port is permanently disabled — 5 retries of CGEvent.tapEnable never flipped tapIsEnabled; .defaultTap returns nil instead, so the nil-check is not a uniform gate; (b) the window server silently STRIPS keyDown/keyUp from eventsOfInterest when access is missing — requested 0x1c00, CGGetEventTapList reported 0x1000 granted (flagsChanged survives, keyDown/keyUp cleared); (c) launched from the terminal the process inherits Ghostty/claude as TCC-responsible and reads "denied", while the same ad-hoc-signed .app launched via `open` read "unknown (not yet asked)" on its first launch — TCC identity requires a real signed bundle. Threading is settled empirically: a dedicated .userInteractive Thread with its own CFRunLoop ticked 151/150 expected times while the main thread was blocked 3s, whereas the identical source on CFRunLoopGetMain() ticked 0 times. Lifecycle is leak-free only with CFMachPortInvalidate: 500 taps without it leaked exactly 500 Mach ports 1:1; with tapEnable(false)+CFMachPortInvalidate the delta was a constant 21 at 50, 500 and 3000 iterations (one-time run-loop cost, not a leak). MACHINE-SPECIFIC BOMBSHELL: CGGetEventTapList shows 751 installed taps, 729 of them from Karabiner-Core-Service, plus Karabiner DriverKit VirtualHIDKeyboard 1.8.0 active in the IORegistry — every keystroke Edict sees is re-synthesized by Karabiner's virtual keyboard. The ACTIVE Karabiner profile ("x") already consumes right_command (→Hyper held / Escape on tap), caps_lock (→symbol-mode layer) and fn (fn+esc, fn+N), while right_option and right_control appear 0 times. Only "Apple Internal Keyboard / Trackpad" is attached, which has no Right Control key. Therefore: default to Right Option (keyCode 61, NX_DEVICERALTKEYMASK 0x40).

### Traps

**CGEvent.tapCreate with options: .listenOnly returns a NON-NIL CFMachPort even when Input Monitoring is denied. Measured at all three tap locations (.cghidEventTap, .cgSessionEventTap, .cgAnnotatedSessionEventTap): create=OK, tapIsEnabled=false. Calling CGEvent.tapEnable(tap:enable:true) five times over one second never flipped it. A naive `guard let port = CGEvent.tapCreate(...) else { showPermissionUI() }` therefore reports SUCCESS and then silently receives nothing, forever.**

> Never treat non-nil as success. Gate on CGPreflightListenEventAccess() BEFORE creating, and assert CGEvent.tapIsEnabled(tap: port) == true immediately AFTER tapEnable. A tap created while denied is permanently dead — after the user grants the permission you must DESTROY and RE-CREATE the tap, not re-enable it. (Note the asymmetry: options: .defaultTap returns nil instead of a dead port, so the nil-check is not a portable gate.)

**The window server silently STRIPS keyDown/keyUp out of eventsOfInterest when access is missing, exactly as documented in CGEvent.h ("the appropriate bits in the mask are cleared. If that results in an empty mask, then NULL is returned"). Measured: requested 0x1c00 (keyDown|keyUp|flagsChanged), CGGetEventTapList reported 0x1000 granted — only flagsChanged survived. Requesting keyboard+mouse (0x401c20) yielded 0x401020: the mouse bits kept the mask non-empty so the tap was created anyway. So a tap that mixes mouse and keyboard events can come back with a non-empty mask and look healthy while being keyboard-blind.**

> Keep the hotkey tap keyboard-only, and read back what you were actually granted via CGGetEventTapList, filtering on tappingProcess == getpid(). Require `granted & requested == requested` before declaring the monitor live. The PushToTalkMonitor snippet does exactly this in installTap().

**NSEvent.addGlobalMonitorForEvents(matching:) returns a non-nil token even with zero permissions — there is no failure signal at all. Worse, the macOS 26.5 SDK NSEvent.h:541 states two disqualifiers verbatim: key-related events require ACCESSIBILITY trust (AXIsProcessTrusted), not Input Monitoring; and "your handler will not be called for events that are sent to your own application."**

> Do not use NSEvent global monitors for push-to-talk. The self-exclusion means the hotkey dies whenever Edict's own window (history browser, dictionary editor) has focus — a guaranteed bug report. Also global monitors are delivered on the main run loop of an NSApplication, which the isolation measurement shows goes to zero delivery during main-thread hitches. Use the CGEventTap on a dedicated thread. Keep NSEvent.addLocalMonitorForEvents only for in-app shortcut handling.

**NSEvent.ModifierFlags.deviceIndependentFlagsMask == 0xffff0000 (measured at runtime). The idiomatic-looking `event.modifierFlags.intersection(.deviceIndependentFlagsMask)` throws away the entire low 16 bits, which is exactly where NX_DEVICERALTKEYMASK (0x40), NX_DEVICELALTKEYMASK (0x20), NX_DEVICERCMDKEYMASK (0x10), NX_DEVICELCMDKEYMASK (0x08), NX_DEVICERCTLKEYMASK (0x2000) etc. live. After masking, Left Option and Right Option are indistinguishable.**

> Work on the raw UInt64: `event.flags.rawValue` (CGEvent) or `event.modifierFlags.rawValue` (NSEvent). Never intersect with .deviceIndependentFlagsMask when you care about left vs right. Observed raw down-flag values (verified via constructed CGEvents, 10/10 decoder PASS): L-Option 0x00080020, R-Option 0x00080040, L-Command 0x00100008, R-Command 0x00100010, L-Control 0x00040001, R-Control 0x00042000, L-Shift 0x00020002, R-Shift 0x00020004. Release is always the same keyCode with the device bit cleared.

**fn/Globe has NO device-dependent bit — there is no NX_DEVICEFN. It is visible only through maskSecondaryFn / NSEvent.ModifierFlags.function (both measured as 0x00800000), and that same bit is set on the keyDown of every arrow key and every fn-row key. Verified by construction: Left Arrow (keyCode 123) and F5 (keyCode 96) both carry fnFlagSet=true.**

> Discriminate on event TYPE plus keyCode, never on the flag: a real fn press is (.flagsChanged && keyCode == 63 && maskSecondaryFn SET); a real fn release is (.flagsChanged && keyCode == 63 && maskSecondaryFn CLEAR). Incidental function flags only ever appear on .keyDown/.keyUp, which carry the arrow/F-key's own keyCode. Never infer fn from maskSecondaryFn alone.

**kAXTrustedCheckOptionPrompt is imported into Swift as a mutable global `var` (the C decl in HIServices/AXUIElement.h:66 is a non-const CFStringRef), so the textbook `AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true])` is a HARD COMPILE ERROR under the Swift 6 language mode: "reference to var 'kAXTrustedCheckOptionPrompt' is not concurrency-safe because it involves shared mutable state". `nonisolated(unsafe)` on a local binding does NOT suppress it.**

> Use the literal string key: AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary). I confirmed at runtime via dlsym(RTLD_DEFAULT, "kAXTrustedCheckOptionPrompt") that the symbol's value is exactly "AXTrustedCheckOptionPrompt".

**Forgetting CFMachPortInvalidate leaks one Mach port per tap, 1:1. Measured: 500 create-without-teardown cycles moved the task's Mach port-name count from 32 to 532 (delta exactly 500). Just dropping the Swift reference is not enough because the CFRunLoopSource holds the port.**

> Teardown order: CFRunLoopRemoveSource(rl, src, .commonModes) -> CGEvent.tapEnable(tap: p, enable: false) -> CFMachPortInvalidate(p) -> nil out the refs. With that, 3000 create/destroy cycles produced a CONSTANT delta of 21 ports (one-time run-loop setup, identical at 50, 500 and 3000 iterations), i.e. no leak. Also: pass context with Unmanaged.passUnretained — CGEventTapCreate never releases userInfo, so passRetained is an unconditional leak of the monitor object and its captured handler, and there is nowhere to legally call takeRetainedValue since the callback may fire many times.

**.tapDisabledByTimeout and .tapDisabledByUserInput arrive as CGEventTypes 0xFFFFFFFE / 0xFFFFFFFF through the same callback. They are not real events and are NOT covered by your eventsOfInterest mask — you get them whether you asked or not, and if you fall through to a `default: return Unmanaged.passUnretained(event)` you will re-enable nothing and go permanently deaf. Timeout fires when your callback is too slow; userInput fires when the user hits the security override.**

> Handle both explicitly, call CGEvent.tapEnable(tap: port, enable: true), and return nil (not the event). Critically, also ABORT any push-to-talk hold in progress and tell the UI — while the tap was down you may have missed the key RELEASE, so a naive implementation records forever. Add the belt-and-braces watchdog too: check CGEvent.tapIsEnabled every run-loop slice, because the OS can kill a tap without delivering the disable event. Keep the callback body allocation-free and under ~1ms so timeout never fires; do all transcription work by handing the transition to an actor.

**TCC identity: a bare SwiftPM executable can never hold Input Monitoring stably. Running the probe binary from the terminal reported IOHIDCheckAccess = kIOHIDAccessTypeDenied because TCC attributes responsibility to the launching terminal (here Ghostty / claude.app). Wrapping the SAME binary in an ad-hoc-signed .app with CFBundleIdentifier and launching via `open` reported kIOHIDAccessTypeUnknown (not yet asked, i.e. promptable) on first launch. Also note this machine has ZERO codesigning identities (`security find-identity -v -p codesigning` = 0 valid identities), so Edict can only be ad-hoc signed — and ad-hoc signatures have no stable designated requirement, so macOS may drop the TCC grant on every rebuild.**

> Ship Edict as a real .app bundle with a stable CFBundleIdentifier and LSUIElement, launched via LaunchServices — never test the hotkey by running the SwiftPM binary from a terminal, you will chase a phantom permission bug. Sign with a stable ad-hoc identifier (`codesign --force --sign - --identifier dev.local.edict`) so the identity at least does not change per build. Expect the user to have to re-add Edict to Input Monitoring after some rebuilds; handle kIOHIDAccessTypeDenied by deep-linking rather than re-prompting, and detect grant-arrival by polling CGPreflightListenEventAccess() and re-creating the tap.

**THIS MACHINE runs Karabiner-Elements with the DriverKit VirtualHIDKeyboard 1.8.0 driver active. CGGetEventTapList shows 751 installed taps, 729 of them belonging to Karabiner-Core-Service at tap point 0 (.cghidEventTap). Every keystroke Edict's session tap sees has been swallowed by Karabiner at the HID layer and re-synthesized by its virtual keyboard. The ACTIVE profile ("x", from ~/.config/karabiner/karabiner.json) already binds right_command (-> Hyper when held, Escape on tap), caps_lock (-> symbol-mode layer) and fn (fn+esc lock screen, fn+N network pane).**

> Do not pick a key Karabiner already claims. right_option and right_control appear ZERO times in the active profile. Also budget for the possibility that Karabiner's virtual keyboard normalizes the left/right device bits (it should preserve them, since it re-emits right_option as HID usage 0xE6, but I could not verify this without Input Monitoring) — so the dictionary/settings UI must let the user rebind, and the key picker should show the raw keyCode + flags it observed rather than assuming.

**Also live in the tap list right now: BetterTouchTool holds a .defaultTap at .cghidEventTap with a keyboard mask AND a separate .listenOnly tap on flagsChanged only (mask 0x1000); Siri and SiriNCService both hold .defaultTap taps with mask 0x1c00 (keyDown|keyUp|flagsChanged) at the session point — that is the hold-fn / double-fn Siri and system dictation handler. MacWhisper IS running (pid 16267) but does NOT appear in the tap list at all; its configured shortcut is KeyboardShortcuts_streamingOverlayActivation = {carbonModifiers:2048, carbonKeyCode:42} = Option+backslash, i.e. it uses Carbon RegisterEventHotKey.**

> Two consequences. (1) fn/Globe is contested by Siri at .defaultTap in front of us — avoid it. (2) Carbon RegisterEventHotKey (what MacWhisper uses) needs no TCC permission but CANNOT bind a bare modifier and cannot report release, so it is not an option for push-to-talk; the CGEventTap permission cost is unavoidable. Option+backslash is free of conflict if you also want a discrete toggle shortcut.

**Using options: .defaultTap to SUPPRESS the hotkey so it does not reach the focused app breaks the key for its real purpose. Right Option is AltGr on many layouts; this machine is on com.apple.keylayout.ABC where Option+letter produces dead keys and accented characters.**

> Use .listenOnly and never suppress. Instead make the gesture unambiguous in software: require the modifier to be held ALONE (cancel the recording the moment any other keyDown or any other modifier's flagsChanged arrives) and require a minimum hold (~120ms) before you commit to recording. Both are implemented in the PushToTalkMonitor snippet's `chorded` / `minimumHold` logic. .listenOnly also has the side benefit that CGEvent.tapCreate degrades to a dead-but-non-nil port instead of nil, which is detectable via tapIsEnabled.

### Recommendations

- MECHANISM: CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: flagsChanged|keyDown). Not NSEvent global monitors — the SDK header rules them out twice over (Accessibility-gated, and blind to events destined for Edict itself).
- THREADING: put the tap on a dedicated Thread with qualityOfService = .userInteractive and its own CFRunLoop, pumped by `while !isCancelled { CFRunLoopRunInMode(.defaultMode, 0.25, false) }`. Measured proof: main blocked 3.0s -> dedicated-thread run loop serviced 151/150 expected ticks, main run loop serviced 0/150. On the main run loop, any synchronous SwiftUI hitch (rendering the history list, loading the dictionary, a Core Data fetch) delays press/release delivery by exactly the hitch duration AND risks .tapDisabledByTimeout, which silently kills the hotkey.
- CALLBACK DISCIPLINE: the C callback must be allocation-free and sub-millisecond. Decode the transition, then hand it to an actor (`Task { await recorder.begin() }`) or a lock-free ring buffer. Never touch @MainActor state, never do I/O, never allocate a String on the hot path — that is what earns you .tapDisabledByTimeout.
- DEFAULT HOTKEY: hold RIGHT OPTION (virtual keyCode 61, press = .flagsChanged with NX_DEVICERALTKEYMASK 0x40 SET in event.flags.rawValue, release = same keyCode with 0x40 CLEAR; full down-flags 0x00080040). Justification specific to this machine: (1) it is the only candidate the ACTIVE Karabiner profile does not already claim — grep of ~/.config/karabiner/karabiner.json profile "x" shows right_option occurring 0 times, versus right_command remapped to Hyper/Escape, caps_lock remapped to a symbol layer, and fn used for fn+esc and fn+N; (2) macOS itself binds hold-fn and double-fn to Siri/system dictation, and Siri + SiriNCService currently hold .defaultTap taps on flagsChanged AHEAD of any session tap we install; (3) MacWhisper uses Carbon RegisterEventHotKey on Option+backslash, no modifier-only conflict; BetterTouchTool listens on flagsChanged but in .listenOnly mode so it does not consume; (4) Right Option is physically present on the Apple Internal Keyboard / Trackpad, which is the only keyboard currently attached; (5) it has a genuine left/right device bit, so it is unambiguously distinguishable, unlike fn.
- FALLBACK/ALTERNATE, and why NOT Right Control as the default: Right Control (keyCode 62, NX_DEVICERCTLKEYMASK 0x2000) is equally unclaimed by Karabiner and would be my second choice — but the MacBook's built-in Apple keyboard has no Right Control key at all, so it is unreachable on the only keyboard attached to this machine. Offer it in the picker for users on full-size external keyboards, but do not ship it as the default.
- DANGEROUS KEYS — DO NOT GRAB: fn/Globe (owned by macOS for Siri/dictation; contested by Siri's .defaultTap; no device bit so left/right and incidental-flag disambiguation is fragile; and it is a layer modifier in the active Karabiner profile). Right Command (remapped to Hyper-when-held by the active Karabiner profile — you would fight the remapper on every press). Caps Lock (remapped to a symbol-mode layer in the active profile; also its .flagsChanged is a TOGGLE, not a hold, so it cannot express push-to-talk at all). Left Control (17 occurrences in the active profile, and it is tapped-to-Escape in the other profile). Left Option (25 occurrences in the active profile; also the primary AltGr/dead-key modifier). Left Command / Left Shift (universal chord modifiers — grabbing them makes every Cmd-shortcut and every capital letter arm the recorder). Any plain letter/number key (you would fight every text field on the system).
- PERMISSION UX FLOW: on launch call IOHIDCheckAccess(kIOHIDRequestTypeListenEvent). kIOHIDAccessTypeGranted -> start the tap. kIOHIDAccessTypeUnknown -> call CGRequestListenEventAccess() once to show the system prompt. kIOHIDAccessTypeDenied -> prompting is a no-op, so open x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ListenEvent with clear instructions. Then poll CGPreflightListenEventAccess() (e.g. every 1s while the onboarding sheet is up, and once on NSApplication.didBecomeActiveNotification) and RE-CREATE the tap when it flips true — never try to re-enable the dead tap.
- PERMISSION SCOPE: the hotkey needs only Input Monitoring (kTCCServiceListenEvent). Accessibility (AXIsProcessTrusted) is a SEPARATE, scarier grant that Edict will need anyway for AX-based text injection at the cursor, and CGEvent.post-based injection needs Input Monitoring's sibling, PostEvent (CGPreflightPostEventAccess). Ask for them in stages tied to the feature the user just tried, not all at once on first launch — and note that on this machine all three currently read denied/false for anything launched from a terminal.
- DIAGNOSTICS: ship CGGetEventTapList behind a debug menu item. It needs no permission, and it is how I discovered Karabiner's 729 taps, BetterTouchTool's .defaultTap, and Siri's flagsChanged tap in under a second. When a user reports 'the hotkey does nothing', that one call plus `granted & requested == requested` will identify a conflicting remapper or a stripped mask immediately. Also assert machPortCount() stability across start/stop in debug builds.
- PACKAGE MANIFEST: use `// swift-tools-version:6.2` — `.macOS(.v26)` is unavailable at tools-version 6.0 ('v26' was introduced in PackageDescription 6.2). Add `swiftSettings: [.swiftLanguageMode(.v6)]`. IOKit HID access needs no bridging header, module map, or linker flag; plain `import IOKit` + `import IOKit.hid` resolves IOHIDCheckAccess, IOHIDRequestAccess, kIOHIDRequestTypeListenEvent, kIOHIDRequestTypePostEvent and the kIOHIDAccessType* constants. AXIsProcessTrusted comes from `import ApplicationServices` (HIServices), not CoreGraphics.

### Still unknown

- Does Karabiner-Elements' DriverKit VirtualHIDKeyboard 1.8.0 preserve the device-dependent left/right bits (NX_DEVICERALTKEYMASK 0x40 for right_option) when it re-synthesizes events, or does it normalize everything to the left-hand bits? It re-emits HID usage 0xE6 which SHOULD produce keyCode 61 + 0x40, but I could not observe a single real event to confirm. This is the single highest-risk unknown for the Right Option recommendation. Verify the moment Input Monitoring is granted, using the probe's `tap-thread` mode, and be ready to fall back to matching on the device-independent maskAlternate plus a user-visible 'which Option key did you press?' calibration step.
- Does macOS 26 still honour Accessibility (kTCCServiceAccessibility) as an implicit grant for CGEventTap keyboard events, as CGEvent.h's legacy 'access for assistive devices ... AXMakeProcessTrusted' wording implies, or is kTCCServiceListenEvent now strictly required? Both were denied here so I could not distinguish. Matters for onboarding: if Accessibility alone suffices, and Edict needs Accessibility anyway for text injection, you may be able to ask for one permission instead of two.
- Is CGEventSource.keyState(.hidSystemState, key:) / CGEventSource.flagsState(.hidSystemState) permission-free? Both returned all-false / 0x00000000 during a 310-sample 3-second poll, but nobody was pressing keys, so the result is inconclusive rather than negative. If they are permission-free they would give Edict a genuinely useful degraded mode: a ~8ms polling fallback that works with ZERO TCC grants, letting the app be usable while the user is still figuring out System Settings. Worth 10 minutes to confirm once someone can hold a key.
- Whether the internal Apple keyboard genuinely lacks a Right Control key. I inferred this from the standard Apple internal layout and confirmed only 'Apple Internal Keyboard / Trackpad' is attached via ioreg; I could not enumerate the device's HID elements because IOHIDDeviceOpen needs the same ListenEvent grant. If a Right Control does exist it becomes a strong second default.
- Real end-to-end latency from physical keydown to the .flagsChanged callback firing, with Karabiner and BetterTouchTool both sitting ahead of us in the tap chain. Zero measurements were possible. CGGetEventTapList exposes minUsecLatency/avgUsecLatency/maxUsecLatency per tap and resets them on each call, so this is directly measurable once permission exists — but note the values I read back (3.4s, 14s averages) are clearly cumulative-since-instantiation garbage, not per-event latency, so calibrate the interpretation before trusting it.
- Whether an ad-hoc signature (the only option on this machine — 0 valid codesigning identities) survives rebuilds without the user re-granting Input Monitoring. My repeated `open` launches flipped from kIOHIDAccessTypeUnknown to kIOHIDAccessTypeDenied between the first and second launch of an identically-signed bundle, which I could not explain. Worth pinning down, because if every rebuild costs a trip to System Settings it will dominate the development loop and should shape how Edict is built and run during development.

### Verified snippets

- `hotkey--…` — PushToTalkMonitor.swift: Production-ready push-to-talk hotkey monitor for Edict. Listen-only session tap on a dedicated .userInteractive thread with its own CFRunLoop; permission gate; granted-mask verification; tapDisabled re-enable; chord cancellation; leak-free teardown. Compiles warning-free under Swift 6 language mode, debug and release. Full file at <scratch>
- `hotkey--…` — DevBits + decodeFlagsChanged: The exact bit tests. Device-dependent modifier masks copied verbatim from $(xcrun --sdk macosx --show-sdk-path)/System/Library/Frameworks/IOKit.framework/Headers/hidsystem/IOLLEvent.h lines 253-262, and the press/release decoder. Verified 10/10 PASS by the `synth` probe mode which builds a CGEvent per case and decodes it. NOTE the asymmetry: there is NO NX_DEVICEFN bit, so fn/Globe must be read from maskSecondaryFn (0x00800000).
- `hotkey--…` — PermissionCheckAndDeepLink: Exact non-prompting checks, exact prompting calls, and the Settings deep-links. Compiled and run; all four x-apple.systempreferences URLs resolved to System Settings.app via NSWorkspace.urlForApplication(toOpen:). IOKit HID access functions are usable from plain Swift with NO bridging header — `import IOKit` plus `import IOKit.hid` is enough (IOHIDCheckAccess/IOHIDRequestAccess/kIOHIDRequestTypeListenEvent/kIOHIDAccessTypeGranted all resolve).
- `hotkey--…` — DedicatedThreadRunLoop_measured: The threading answer, measured. A 0.02s CFRunLoopTimer on a dedicated .userInteractive thread ticked 151 times (expected ~150) while the main thread slept 3.0s; the identical timer on CFRunLoopGetMain() ticked 0 times over the same 3.0s block. Worst tick gap on the tap thread was 23.2ms (that is the CFRunLoopRunInMode slice granularity, not delivery latency).
- `hotkey--…` — MachPortLeakDetector: Proves the teardown is correct. 500 create+stop cycles moved the task's Mach port-name count by a CONSTANT 21 (identical at 50, 500 and 3000 iterations = one-time run-loop cost). 500 create-without-stop cycles leaked exactly 500 ports, 1:1, and all 500 were reclaimed by a later explicit stop(). Use this in a debug assertion.

---

## Text injection at the cursor

**Verified:** True

### Summary

Built <scratch> (1259 lines, 9 files), compiling clean with ZERO warnings and ZERO errors in Swift 6 language mode, both debug and release. I ran every subcommand that does not require Accessibility. HONEST LIMIT: AXIsProcessTrusted()==false, CGPreflightPostEventAccess()==false, and I cannot grant Accessibility non-interactively (system TCC.db is root-owned; I have no Full Disk Access). I therefore did NOT observe text landing in TextEdit or any other app — every AX read returned an error and every CGEvent.post was silently dropped. What I DID verify empirically: AXValueCreate/AXValueGetValue .cfRange round-trip is exact for 5 range cases and correctly rejects a wrong-type read; NSPasteboard full-fidelity snapshot/restore is byte-lossless across 2 items carrying public.tiff + public.rtf + public.utf8-plain-text + public.file-url once derived flavors are excluded; layout-aware keycode lookup via TISCopyCurrentKeyboardLayoutInputSource + UCKeyTranslate returns v=9/a=0/z=6/q=12 on this layout; grapheme-safe chunking is lossless over ZWJ family emoji, regional-indicator flags, CJK and combining Latin; CGEventKeyboardSetUnicodeString retains at least 4096 UTF-16 units intact in the event payload (the folklore "20 char limit" is NOT the event buffer); a fresh CGEvent's default flags are 0x20000000 and `.flags = .maskCommand` fully replaces them; cold-start of the CG event path costs 55-90 ms (one 1422 ms outlier) versus 5 microseconds warm. I also found four hard API traps and proved that an ad-hoc code signature makes the designated requirement a bare cdhash, so a TCC Accessibility grant dies on every single rebuild, while a self-signed certificate yields the rebuild-stable DR `identifier "dev.edict.injectprobe" and certificate leaf = H"..."`.

### Traps

**`kAXTrustedCheckOptionPrompt` is imported into Swift as a MUTABLE GLOBAL `var CFStringRef`, so any reference to it is a hard compile ERROR under Swift 6 strict concurrency: "reference to var 'kAXTrustedCheckOptionPrompt' is not concurrency-safe because it involves shared mutable state". This will bite Edict on the very first permission-onboarding screen.**

> Use the literal key string instead of the imported constant: `let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary; AXIsProcessTrustedWithOptions(opts)`. (Alternative: wrap the constant behind a `nonisolated(unsafe) let` shim, but the literal is cleaner and equally correct.)

**`CGEventSource.flagsState(.privateState)` — i.e. CGEventSourceFlagsState(kCGEventSourceStatePrivate) — BLOCKS FOREVER. Measured: the process hung until SIGTERM at both 12 s and 120 s timeouts. `.combinedSessionState` and `.hidSystemState` both return promptly.**

> Never query flags state for the private state ID. To read the physically-held modifier state (needed to detect the still-held push-to-talk key) use `CGEventSource.flagsState(.combinedSessionState)` only.

**`CGEventSourceSetLocalEventsSuppressionInterval` does NOT import as a static func. It imports as a SETTER on an instance property (per CoreGraphics.apinotes: `setter:CGEventSource.localEventsSuppressionInterval(self:_:)`), so `CGEventSource.setLocalEventsSuppressionInterval(src, 0.0)` fails to compile. Separately, the measured default interval is 0.25 s and the measured default filter mask on a fresh private source is 0 (permit nothing), meaning every injection would suppress the user's real keyboard and mouse for a quarter second.**

> `src.localEventsSuppressionInterval = 0.0` and explicitly `src.setLocalEventsFilterDuringSuppressionState([.permitLocalMouseEvents, .permitSystemDefinedEvents], state: .eventSuppressionStateSuppressionInterval)`. The getter is `src.getLocalEventsFilterDuringSuppressionState(.eventSuppressionStateSuppressionInterval)`.

**When the process is NOT Accessibility-trusted, the system-wide element does not report .apiDisabled. Measured verbatim: `AXUIElementCreateSystemWide() -> kAXFocusedUIElementAttribute` returns **cannotComplete (-25204)**, and `kAXFocusedApplicationAttribute` also returns cannotComplete. Only the per-application element from `AXUIElementCreateApplication(pid)` returns **apiDisabled (-25211)**. Any code that detects "no permission" by checking for .apiDisabled will never see it on the systemWide route, and .cannotComplete is indistinguishable from a hung/unresponsive target app.**

> Gate on `AXIsProcessTrusted()` explicitly before any AX work; never infer permission state from an AXError. The AXErrors you must actually branch on for a write are: .success, .attributeUnsupported (-25205), .illegalArgument (-25201), .invalidUIElement (-25202), .cannotComplete (-25204), .noValue (-25212), .apiDisabled (-25211), .failure (-25200).

**`CGEvent.post(tap:)` returns Void and provides NO error channel whatsoever. Measured: while untrusted, `postCommandV` returned true, `UnicodeInject.type` reported chunks=1 failedChunk=nil, and both were complete no-ops — every event was silently discarded. This is exactly the failure mode the blog post describes, and it applies to Strategies B and C, not just to AX.**

> Pre-flight with `CGPreflightPostEventAccess()` (and `IsSecureEventInputEnabled()` from Carbon.HIToolbox — verified callable, currently false — because secure input, e.g. a focused password field, drops all posted events regardless of permission). Then post-verify with an AX read-back fingerprint poll (PostInjectVerifier snippet). There is no other way to know a paste landed.

**`NSPasteboard.PasteboardType.fileContentsType(forPathExtension: "")` TRAPS at runtime: "Fatal error: Unexpectedly found nil while implicitly unwrapping an Optional value". It is an implicitly-unwrapped-optional bridge of a nullable ObjC return.**

> Never call it with an empty extension. Hardcode the promise-type UTI strings you need.

**`item.data(forType:)` returns nil for flavors that ARE listed in `item.types`. Measured: `public.utf16-external-plain-text` is listed but yields nil data, because the pasteboard synthesizes it lazily from public.utf8-plain-text. A naive snapshot doing `item.data(forType: t)!` CRASHES. Worse, after a restore the pasteboard regenerates those derived flavors, so a byte-perfect restore reports typesMatch=false / bytesMatch=false and looks broken.**

> Skip nil data instead of force-unwrapping, and maintain an explicit derived-type deny-list (public.utf16-external-plain-text, public.utf16-plain-text, NSStringPboardType, "CorePasteboardFlavorType 0x75747874"). Compare only the types you actually captured. With that fix, restore is VERIFIED byte-lossless across a 2-item clipboard carrying public.tiff + public.rtf + public.utf8-plain-text + public.file-url.

**An ad-hoc code signature (`codesign -s -`) produces the designated requirement `cdhash H"18ed0074..."` — verified with `codesign -d -r-`. TCC keys the Accessibility grant to that DR, so the grant is invalidated by EVERY rebuild. On this machine (`security find-identity -v -p codesigning` => 0 valid identities, no Developer ID) that means the user must delete and re-add Edict in System Settings > Privacy & Security > Accessibility after every single build. Note also that SwiftPM already ad-hoc signs arm64 binaries by default (Signature=adhoc, Identifier=probe-inject).**

> Verified working alternative: create a self-signed codeSigning certificate, import it into a keychain, and sign with it. It reports CSSMERR_TP_NOT_TRUSTED and `find-identity -v` shows 0 valid identities, but `codesign --keychain <kc> --sign "Edict Dev Self Signed" --identifier dev.edict.injectprobe` still succeeds and yields the REBUILD-STABLE designated requirement `identifier "dev.edict.injectprobe" and certificate leaf = H"b47fc10c..."`. The Accessibility grant then survives rebuilds. Recipe that worked: openssl req -x509 with extendedKeyUsage=critical,codeSigning plus the Apple code-signing OID `1.2.840.113635.100.6.1.13=DER:0500`, then `openssl pkcs12 -export -legacy -macalg sha1 -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES` (a modern PKCS12 fails macOS import with "MAC verification failed"), then `security import ... -T /usr/bin/codesign -A`.

**Cold-start cost of the CoreGraphics event path. Measured per-call on a fresh process: CGEventSource(stateID:) #1 = 6-15 ms (#2 = 0.03 ms), CGEventSource.flagsState #1 = 34-35 ms, CGEvent(keyboardEventSource:) #1 = 44-50 ms (#2 = 0.00 ms), first post = 1.4 ms, AXIsProcessTrusted() #1 = 17-18 ms, first systemWide AX copy = 31-42 ms. Aggregate first create+post measured at 55-90 ms across three runs, with one 1422 ms outlier on a truly cold process. Warm median post is 0.005-0.007 ms. A fixed 150 ms clipboard-restore timer can therefore expire before the very first paste of a session is even delivered.**

> Pre-warm at app launch, off the hot path: create and retain a single long-lived `CGEventSource(stateID: .privateState)`, create and discard one CGEvent, and call AXIsProcessTrusted() plus one systemWide AX read. Reuse the retained source for every injection. Never use a fixed restore delay — use the verify-poll-then-restore shape.

**A freshly created CGEvent has default flags 0x20000000 (an undocumented bit, not in the public CGEventFlags list) regardless of which of the three source state IDs created it, and regardless of a nil source. Assigning `.flags = .maskCommand` wipes it, leaving exactly 0x100000. NOTE: I could not observe modifier inheritance from held hardware keys because the measured hardware flag state was 0 the whole time — this half is unverified.**

> Always ASSIGN `.flags`, never OR into the existing value. Combined with a `.privateState` source (independent modifier state table) and a pre-post wait for `CGEventSource.flagsState(.combinedSessionState)` to clear the dangerous bits, that is the belt-and-braces defence against push-to-talk modifier contamination.

**Hardcoding `kVK_ANSI_V` (9) for the synthetic Cmd-V. On non-QWERTY layouts keycode 9 is a different character; on some layouts Cmd-<keycode 9> is Cmd-W, which closes the frontmost browser tab. This is destructive, not merely broken.**

> Resolve the keycode from the user's live layout with TISCopyCurrentKeyboardLayoutInputSource + UCKeyTranslate scanning keycodes 0..127 (Keycodes snippet). Verified on this machine: v=9, a=0, z=6, q=12. Re-resolve on kTISNotifySelectedKeyboardInputSourceChanged rather than caching forever.

**`NSPasteboard.changeCount` does NOT increment when an app READS/pastes the clipboard — only when something writes. So changeCount polling cannot verify that a paste happened. Measured: our writeTransient bumped 306->307, restore bumped 307->308; a paste contributes nothing.**

> Use changeCount for the OTHER job it is good at: if `pb.changeCount != ourChangeCount` at restore time, a clipboard manager, the target app, or the user wrote after us — SKIP the restore entirely rather than clobbering them. For paste success, use the AX read-back verifier.

**Restoring a `public.file-url` flavor emits a benign stderr line `sandbox_extension_consume failed: 1 (Operation not permitted)`. It is a red herring: the restore still reported ok=true and the bytes compared identical.**

> Do not treat that log line as a failure signal; rely on `pb.writeObjects` returning true plus your own byte comparison.

**AXValue CFRange locations and lengths are UTF-16 code units, not Swift Characters and not grapheme clusters. Using `text.count` to advance the caret after inserting text containing emoji or combining marks puts the caret in the wrong place, and the verification delta check then reports a false silent-failure.**

> Always use `text.utf16.count`. Verified: AXValueCreate(.cfRange)/AXValueGetValue(.cfRange) round-trips exactly for (0,0), (7,0), (12,5), (2147483647,3) and (1000000,999), AXValueGetType returns 4, CFGetTypeID matches AXValueGetTypeID, and reading the same AXValue as .cgPoint correctly returns false rather than garbage.

### Recommendations

- ADOPT THIS LADDER. Rung 0: gate on AXIsProcessTrusted() && CGPreflightPostEventAccess() && !IsSecureEventInputEnabled(); if any is false, go straight to rung 4. Rung 1 (only when the per-bundle policy is axFirst): AX direct insert, attempted ONLY if AXUIElementIsAttributeSettable(kAXSelectedTextAttribute)==true AND the element exposes AXValue or AXSelectedTextRange; accept the result ONLY on read-back-confirmed insertion. Rung 2: pasteboard + layout-correct synthetic Cmd-V, with an AX fingerprint poll between the post and the clipboard restore. Rung 3 (opt-in, per-app): synthetic Unicode keystrokes. Rung 4: leave the text on the clipboard, show a persistent, dismissible notice naming the app that refused, and offer a one-click 'add to paste-only list'.
- THE DECISION RULE FOR 'IS AX INSERT TRUSTWORTHY HERE': trust it if and only if (a) the per-bundle policy is not pasteOnly, AND (b) AXUIElementIsAttributeSettable(el, kAXSelectedTextAttribute) returns .success with settable==true, AND (c) at least one of kAXValueAttribute / kAXNumberOfCharactersAttribute / kAXSelectedTextRangeAttribute is readable, AND (d) the post-write read-back shows the expected change. Verification strength ranking, strongest first: AXValue string compare (length delta AND content hash) > AXNumberOfCharacters delta > AXSelectedTextRange caret advance. If (c) fails the element is permanently untrustworthy for AX insert — cache that per (bundle id, AXRole) and never try AX there again this session.
- MAKE THE VERDICT STICKY AND LEARNED. Persist a per-bundle-id map {bundleID: InjectPolicy} in Edict's settings, seeded with the known-bad list and mutated at runtime: any app that produces confirmedNotInserted or cannotVerify gets demoted to pasteOnly permanently. This turns the blog post's complaint into a self-healing system instead of a hardcoded blocklist you have to maintain. Key on bundle id from NSWorkspace.shared.frontmostApplication.bundleIdentifier, and fall back to pasteOnly when bundleIdentifier is nil (unbundled/helper processes).
- KNOWN-BAD APP FAMILIES FOR AX INSERT (default these to pasteOnly): Electron/Chromium — Cursor (com.todesktop.230313mzl4w4u92), VS Code, Slack, Discord, Notion, Figma, Obsidian, Linear, Postman, Spotify; browsers where the target is a web text area — Safari, Chrome, Edge, Brave, Firefox; terminals — Terminal, iTerm2, Warp, kitty, Alacritty, WezTerm, Ghostty; Java/Qt/custom text engines — the JetBrains IDEs, Sublime Text, Microsoft Word/Excel. Terminals additionally need newlines stripped or converted to spaces before pasting, because a newline in a shell executes the line.
- DO NOT USE A FIXED SLEEP BEFORE RESTORING THE CLIPBOARD. Use the pasteVerified shape: post Cmd-V, sleep a 30-40 ms floor, then poll the focused element's AX fingerprint every 20 ms up to 400 ms, then restore. The poll time IS the settle delay, so native apps finish in ~40 ms while Electron gets the full budget. Restoring before the target has lazily read the pasteboard on its own run loop is precisely what produces the 'Cmd-V pasted my OLD clipboard' bug. And if pb.changeCount has moved when you get to the restore, skip the restore.
- AVOID CLOBBERING CLIPBOARD MANAGERS in three ways simultaneously: (1) mark our pasteboard item with the nspasteboard.org empty-data flavors org.nspasteboard.TransientType and org.nspasteboard.AutoGeneratedType so cooperating managers ignore it; (2) snapshot ALL types of ALL items and restore them byte-for-byte (verified lossless for TIFF/RTF/plain-text/file-url); (3) never restore when changeCount moved. Consider making 'restore the clipboard' a user preference — some users prefer the transcription to simply stay on the clipboard.
- STRATEGY C IS VIABLE ONLY AS A NARROW LAST RESORT. The event payload is not the constraint: CGEventKeyboardSetUnicodeString retained 4096 UTF-16 units intact (verified by reading back with keyboardGetUnicodeString), so the widely repeated '20 character limit' is about delivery, not the buffer. Recommended settings anyway: chunk on GRAPHEME boundaries at 20 UTF-16 units with a 2 ms inter-event delay, post down+up pairs with virtualKey 0 and flags cleared to []. Expect it to be the slowest rung and to be mangled by apps with input-method or auto-complete logic. Do not enable it by default; expose it as a per-app 'type character by character' escape hatch.
- PRE-WARM THE INJECTION PATH AT LAUNCH. Retain one CGEventSource(stateID: .privateState) for the app's lifetime, create and discard one CGEvent, call AXIsProcessTrusted(), and do one throwaway systemWide AX read. Otherwise the first dictation of a session pays 55-90 ms (once observed 1422 ms) of window-server and TCC bootstrap right when the user is watching, and any fixed-delay clipboard restore will fire before the paste is delivered.
- SIGN EDICT WITH A STABLE SELF-SIGNED CERTIFICATE FROM DAY ONE, not ad-hoc. Verified: ad-hoc gives designated requirement `cdhash H"..."` (Accessibility grant dies on every rebuild), self-signed gives `identifier "..." and certificate leaf = H"..."` (grant survives). Generate the cert once, keep it in a dedicated keychain, and make it part of the build script. This will save enormous friction because Edict must be re-granted Accessibility otherwise, and every re-grant needs the user to visit System Settings.
- HANDLE THE PUSH-TO-TALK MODIFIER EXPLICITLY. Before posting anything synthetic, poll CGEventSource.flagsState(.combinedSessionState) until shift/control/option/command/fn/capslock are all clear (10 ms steps, 400 ms cap), then post from a .privateState source with .flags ASSIGNED rather than OR'd. If the timeout expires with modifiers still held, log it and prefer rung 1 or rung 4 over posting a contaminated Cmd-V.

### Still unknown

- UNVERIFIED, THE CENTRAL QUESTION: does AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute, ...) actually return .success on elements that ignore it? I could not test this — AXIsProcessTrusted()==false and I cannot grant Accessibility non-interactively (the Accessibility TCC store is root-owned and I have no Full Disk Access; every AX read returned cannotComplete or apiDisabled). The verification machinery is built, compiled and wired in, but the claim itself remains reputational. NEXT STEP for an interactive session: the harness is ready at <scratch> (ad-hoc signed, bundle id dev.edict.injectprobe). Add it to System Settings > Privacy & Security > Accessibility, then run `EdictInjectProbe.app/Contents/MacOS/probe-inject focus` and `... delayed 6 "hello"` with TextEdit, Cursor, Slack, Safari and Terminal focused in turn. `focus` dumps every attribute with its read error and settable flag, which is exactly the per-app table Edict's policy list should be seeded from.
- Which apps expose a READABLE kAXValueAttribute versus returning attributeUnsupported or noValue is entirely unmeasured here, so the practical reach of the read-back verifier is unknown. The specific cases worth measuring first: Chromium <input> vs <textarea> vs contenteditable; Monaco's hidden textarea in VS Code and Cursor; Slack's Quill composer; Safari web areas; Terminal and iTerm2 (I expect no readable value at all, which would make rung 2 permanently unverifiable there).
- Whether the window server truncates a CGEventKeyboardSetUnicodeString payload on DELIVERY is untested. The event object holds 4096 UTF-16 units intact, but I could not post. The 20-unit chunk recommendation is therefore conservative folklore, not measurement — worth a direct sweep once permission exists.
- Modifier contamination could not be observed because the measured hardware flag state was 0 throughout: I never had a physically-held key to contaminate with. Specifically untested: whether a .privateState source genuinely isolates from held hardware modifiers, or whether the window server merges combinedSessionState at post time regardless of the source's state table. The mitigation (wait for clean flags, then assign flags explicitly) is correct either way, but the underlying mechanism is unconfirmed.
- How long real apps actually take to read the pasteboard after Cmd-V is unmeasured, so the 30 ms floor / 400 ms cap are guesses. Once permission exists, instrument the verify poll and record the observed latency per bundle id — that data should drive per-app settle budgets.
- The undocumented 0x20000000 default event flag bit: I do not know what it means or whether wiping it by assigning .flags matters to any consumer. Every working implementation assigns flags anyway, but if a specific app rejects synthetic pastes it is worth trying `ev.flags = CGEventFlags(rawValue: 0x20000000).union(.maskCommand)` as an experiment.
- Side effect to disclose: my clipboard probes overwrote the user's clipboard (it had held WebKit HTML). I left it cleared rather than holding probe junk. Also, a self-signed certificate now exists in a standalone keychain at .../scratchpad/certtest/probe.keychain — it is NOT in the user's keychain search list (I added it briefly and restored the original list, verified), but if the self-signed-signing approach is adopted the cert should be regenerated properly rather than reusing this throwaway.

### Verified snippets

- `inject--…` — AXBridge — exact CFTypeRef / AXValue bridging from Swift: Strategy A plumbing. These are the precise spellings that compile under Swift 6 strict concurrency. Note AXValueGetValue needs withUnsafeMutablePointer, AXValueCreate needs withUnsafePointer, and unsafeDowncast (not unsafeBitCast — release-mode Swift 6.3 warns on unsafeBitCast from AnyObject to a CF type). AXUIElementCopyAttributeValue is +1 retained into a CFTypeRef? var; Swift's ARC handles the release. Range locations/lengths are UTF-16 code units, NOT Characters.
- `inject--…` — AXFocus — three-route focused-element discovery: systemWide -> kAXFocusedUIElementAttribute is the documented route but returns cannotComplete on unresponsive/hardened apps. Fall back through kAXFocusedApplicationAttribute and then AXUIElementCreateApplication(NSWorkspace frontmost pid). Also carries the pid/bundle id needed for the per-bundle override table.
- `inject--…` — AXInsert — Strategy A with the silent-failure gate and read-back verification: The whole answer to item 2. `looksInsertable` is the pre-flight decision rule: only attempt AX insert when AXUIElementIsAttributeSettable(kAXSelectedTextAttribute) says true AND at least one readable channel exists (AXValue or AXSelectedTextRange), because without a readable channel a .success return is unfalsifiable. `insert` snapshots AXValue/AXNumberOfCharacters/AXSelectedTextRange, writes, re-reads, and returns confirmedInserted / confirmedNotInserted / cannotVerify. Only confirmedInserted stops the ladder.
- `inject--…` — PasteboardIO — byte-lossless all-types snapshot / restore, verified: Strategy B half one. VERIFIED byte-lossless against a real 2-item clipboard holding public.tiff + public.rtf + public.utf8-plain-text + public.file-url. Two traps baked in: derived flavors (public.utf16-external-plain-text) appear in item.types but data(forType:) returns nil and the pasteboard regenerates them, so they must be excluded or a perfect restore looks lossy; and promise types cannot be captured at all. writeTransient marks our item with nspasteboard.org types so clipboard managers skip it.
- `inject--…` — PasteInject — modifier-clean synthetic Cmd-V with verify-then-restore: Strategy B half two, plus the answers to the timing and modifier-contamination questions. waitForCleanModifiers polls CGEventSource.flagsState(.combinedSessionState) until the physically-held push-to-talk key is released (never call flagsState(.privateState) — it hangs forever). Events come from a .privateState source with an independent modifier state table, and .flags is ASSIGNED (not OR'd) so nothing leaks in. pasteVerified runs the verify poll BETWEEN posting and restoring, so the poll doubles as an adaptive settle delay; restore is skipped entirely if changeCount moved, which is how you avoid clobbering a clipboard manager.
- `inject--…` — PostInjectVerifier — the only success signal Strategy B and C have: CGEvent.post returns Void and drops events silently when untrusted (measured: postCommandV returned true while the process was untrusted and nothing happened). So fingerprint the focused AX element before posting and poll it after. This works even in apps where WRITING AXSelectedText is a silent no-op, because those apps still READ correctly — Chromium exposes AXValue on input/textarea, Monaco exposes AXNumberOfCharacters on its hidden textarea. Returns nil when the element exposes nothing readable.
- `inject--…` — Keycodes — layout-aware lookup for the 'v' key: Hardcoding kVK_ANSI_V (9) is a destructive bug: on Dvorak keycode 9 is '.', on some layouts it is 'w', and Cmd-W in a browser closes the tab. Scan every virtual keycode with UCKeyTranslate against the user's current layout. VERIFIED: returns v=9, a=0, z=6, q=12 on this machine's layout, and layout data is available.
- `inject--…` — UnicodeInject — Strategy C with grapheme-safe chunking: Last-resort synthetic Unicode typing. The chunker splits on grapheme-cluster boundaries, which is mandatory: chunking by raw UTF-16 index cuts surrogate pairs, combining sequences, regional-indicator flags and ZWJ families in half and produces tofu. VERIFIED lossless over a ZWJ family emoji + JP flag + combining Latin, CJK, and long ASCII. Flags are cleared to [] so a held push-to-talk modifier cannot turn every character into a menu shortcut.
- `inject--…` — InjectLadder + AppPolicy — the recommended fallback ladder: Item 5. Gate on AXIsProcessTrusted() first (never infer permission from an AXError). Identify the frontmost app via NSWorkspace.shared.frontmostApplication for the per-bundle-id override. Rung 1 AX-with-proof, rung 2 pasteboard+Cmd-V with AX post-verify, rung 3 opt-in Unicode typing, rung 4 leave it on the clipboard and TELL THE USER. Only confirmedInserted stops rung 1; cannotVerify falls through, which is the whole point.

---

## Microphone capture and the analyzer audio bridge

**Verified:** True

### Summary

Built and ran a Swift 6 SwiftPM package at <scratch> (14 probe subcommands, zero warnings in Swift 6 language mode) and proved the whole mic->transcript path end to end on this machine. Hardware input format is device-dependent and must be read at runtime: the current default input (AirPods Pro) reports 24000 Hz / 1 ch / Float32 / non-interleaved; MacBook Pro Microphone and the two virtual devices report 48000 Hz. SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[SpeechTranscriber(locale:en-US)]) returns 16000 Hz / 1 ch / **Int16 / interleaved** / isStandard=false (the only other compatible format is the same at 8000 Hz), so AVAudioConverter is ALWAYS required — it is both a sample-rate change and a float32->int16 + deinterleaved->interleaved change. A reused AVAudioConverter with capacity = ceil(inFrames * outSR/inSR) + 32 and the one-shot input-block pattern converts a 170 ms tap buffer in <=125 us and returns .inputRanDry (normal, not an error); over 14 s it produced 4.094 s of output per 4.096 s of input (converter priming only). The tap block does NOT run on a real-time render thread (measured: non-main, QOS_CLASS_DEFAULT, sched_priority 31, SCHED_OTHER, 2 distinct tids over 15 callbacks) and heap allocation there costs 12-49 us while AsyncStream.Continuation.yield costs <=50 us, so yielding directly from the tap is safe and no lock-free hop is needed. Tap buffers are freshly allocated per callback and own their data — retaining 40/40 buffers over 4 s produced 40 distinct objects, 40 distinct mData pointers and zero content changes — but you convert into your own buffer anyway, so the copy question is moot in the real pipeline. installTap's bufferSize is advisory and hard-clamped to [100 ms, 400 ms] (verified: 1200 frames -> 2400; 12000 and 24000 frames -> 9600), which caps per-buffer metering at 2.5-10 Hz and forces UI-side ballistics. Starting the engine on keydown loses only 14-27 ms of real audio (fresh engine) or 22-40 ms (cached engine reused across stop/start) measured from AVAudioTime.hostTime of the first buffer's first sample; time-to-first-*delivery* is 115-240 ms but that is chunking latency, not loss. NOTE: the e2e probe recorded ambient speech from a live conversation in the room and transcribed it accurately (proof the pipeline works); I have not reproduced any of that content and the transcript file lives only in the scratchpad task log.

### Traps

**`AVAudioEngine().inputNode.outputFormat(forBus: 0)` — the idiomatic one-liner for reading the hardware format — SEGFAULTS. Crash report: EXC_BAD_ACCESS in AVAudioIONodeImpl::GetOutputFormat via -[AVAudioNode outputFormatForBus:]. The temporary engine is released before the node method runs.**

> Bind the engine to a local and keep it alive: `let e = AVAudioEngine(); let f = e.inputNode.outputFormat(forBus: 0); withExtendedLifetime(e) {}`. See EdictFormat.hardwareInputFormat().

**Conversion is NOT optional here and it is not just a resample. Hardware gives 24000 Hz Float32 non-interleaved (AirPods) or 48000 Hz (built-in); bestAvailableAudioFormat gives 16000 Hz **Int16 INTERLEAVED**, isStandard=false. A naive implementation that yields the raw tap buffer, or that only resamples, feeds the analyzer garbage.**

> Always build an AVAudioConverter when `hwFormat != analyzerFormat` and let it do rate + depth + interleaving in one step. Verified round-trip: 4.096 s in -> 4.094 s out.

**`AVAudioConverterInputBlock` is annotated NS_SWIFT_SENDABLE in AVAudioConverter.h (and so is AVAudioConverter itself), so under Swift 6 the input block is @Sendable and CANNOT capture the non-Sendable AVAudioPCMBuffer or a mutable `var supplied = false`. You get 'capture of input with non-Sendable type' plus 'mutation of captured var in concurrently-executing code'.**

> Route the buffer and the one-shot flag through a small `final class ... : @unchecked Sendable` box (OneShotFeed above). The block runs synchronously inside convert(), so this is genuinely race-free.

**`installTap(onBus:bufferSize:format:)`'s bufferSize is advisory and hard-clamped to [100 ms, 400 ms] (documented in AVAudioNode.h, verified: 1200 frames -> 2400 delivered; 2400 -> 2400; 4800 -> 4800; 9600 -> 9600; 12000 -> 9600; 24000 -> 9600). You cannot get sub-100 ms buffers, so per-buffer level updates arrive at only 2.5-10 Hz.**

> Request 4800 frames (100-200 ms depending on device rate). Never animate the VU needle from the tap — the needle would move in 100-400 ms steps. Store latest RMS/peak in a Mutex and run the ballistics on a 60 Hz UI tick.

**Passing an explicit AVAudioFormat to installTap after anything changed the device throws an UNCATCHABLE ObjC exception ('Failed to create tap due to format mismatch') that aborts the process — Swift cannot catch NSException.**

> Pass `format: nil` (use the bus's own format) and read the real format off `buffer.format` inside the callback.

**AVAudioEngine cannot be pinned to a non-default input device on this OS. Setting kAudioOutputUnitProperty_CurrentDevice or calling inputNode.auAudioUnit.setDeviceID() makes inputFormat report the new rate (48000) while outputFormat stays at the old rate (24000), and engine.start() then fails with -10868 (kAudioUnitErr_FormatNotSupported, AUGraphParser::InitializeActiveNodesInInputChain). All four orderings tried failed (set-then-read, read-then-set, set-before-any-format-read, explicit connect to a sink mixer).**

> Do not offer a device picker that changes the engine's device. Use the system default input device, read its format at runtime, and rebuild the entire AVAudioEngine + AVAudioConverter when AVAudioEngineConfigurationChangeNotification fires.

**`Notification.Name.AVAudioEngineConfigurationChange` has rawValue "AVAudioEngineConfigurationChangeNotification" — not "AVAudioEngineConfigurationChange". Hand-typing the obvious string produces an observer that never fires, and the engine silently stays stopped forever after a route change.**

> Use the typed constant `.AVAudioEngineConfigurationChange`. Also: AVAudioEngine.h explicitly warns the engine must NOT be deallocated inside the handler (internal dispatch queue, deadlock on synchronous teardown) — bounce to the main actor.

**`.bufferingNewest(n)` discards the OLDEST queued element, not the newest. Verified with ints: policy newest(3), yielding 1...8, the consumer saw [6, 7, 8] and yield returned .dropped(1) ... .dropped(5). For dictation that means a consumer stall silently deletes the BEGINNING of the utterance and the transcript looks like a model failure. `.bufferingOldest(3)` is worse — consumer saw [1, 2, 3] and everything after was discarded.**

> Use `.bufferingNewest(N)` sized in SECONDS not in 'a small n'. 16 kHz mono Int16 is 32 KB/s, so 100 s of headroom costs ~3 MB. Count `.dropped` in the tap and surface a 'transcript may be incomplete' flag whenever it is non-zero. Confirmed working: with capacity 4 and a 6x-slow consumer, 27 of 37 buffers were dropped; with capacity 100, zero drops.

**AssetInventory.status(forModules:[SpeechTranscriber(en-US)]) returns `.supported`, NOT `.installed`, even though SpeechTranscriber.installedLocales lists en_US (plus en_GB/AU/CA/IE/IN/NZ/SG/ZA) and transcription works perfectly. Gating startup on `status == .installed` would show a bogus 'downloading model' state forever.**

> Call `AssetInventory.assetInstallationRequest(supporting:)`; if it returns nil the assets are ready. Do not branch on `status`.

**TCC identity: the SAME binary reports `.authorized` when run from a terminal (responsible process is the terminal, which already has mic access; bundleIdentifier is nil, no Info.plist, no prompt) and `.notDetermined` when the .app is launched via LaunchServices (`open`, ppid=1). Probe results about permissions from a CLI are therefore meaningless for the shipping app.**

> Test permission behavior only from a real .app launched by LaunchServices/Finder. NSMicrophoneUsageDescription is mandatory in the bundle or TCC kills the process on requestAccess.

**With no Developer ID on this machine (`security find-identity -v -p codesigning` => 0 valid identities), the ad-hoc designated requirement is literally `cdhash H"..."`. Verified: re-signing after a rebuild changed the cdhash from 98eb5941... to 3b26b521.... TCC keys the grant to that cdhash, so EVERY rebuild is a new TCC subject and macOS will re-prompt for Microphone (and later Accessibility, which Edict also needs for text injection).**

> Create a self-signed code-signing certificate in the login keychain and sign with a stable `--identifier`, so the designated requirement becomes identifier+cert rather than a per-build cdhash. NOT verified empirically (would require creating a keychain certificate); budget a probe for it, and expect repeated permission prompts during development regardless.

**Reusing one AVAudioEngine across stop()/start() is SLOWER than building a fresh one, not faster: audio lost was 22-40 ms (cached) vs 14-27 ms (fresh), and time-to-first-buffer p50 was 141 ms vs 116 ms over 8 trials each.**

> Do not cache a stopped engine as a latency optimization. Either keep the engine RUNNING (pre-warm) or build a fresh one per utterance.

**AVAudioTime.hostTime is mach_absolute_time TICKS, not nanoseconds. Dividing by 1e9 produced a 393,652,633 ms 'capture time'. On Apple silicon the timebase is 125/3.**

> Use `AVAudioTime.seconds(forHostTime:)`. It shares the epoch with DispatchTime.uptimeNanoseconds, so the two are directly comparable. `when.isSampleTimeValid` is true and `sampleTime` restarts at 0 on every engine.start().

**The tap block's AVAudioPCMBuffer object identity is NOT stable, and it can be delivered on more than one thread over the life of a session (2 distinct pthread tids over 15 callbacks, though never concurrently).**

> Never use thread-local state in the tap. Guard every piece of shared state with a lock (Synchronization.Mutex works fine here — measured cost is trivial against a 100 ms buffer period).

### Recommendations

- PRE-WARM THE ENGINE AND GATE THE STREAM — but make it a user-visible mode, not the default. Measured facts: starting on keydown loses only 14-27 ms of real audio (fresh engine, from AVAudioTime.hostTime of the first buffer's first sample vs the engine.start() call). A pre-warmed engine loses 0 ms and additionally gives you a free pre-roll (verified: 1.0 s of pre-keypress audio sitting in a ring buffer at the moment of the simulated keypress). The privacy cost is that the orange mic indicator in the menu bar stays lit for the entire session, which for a dictation tool reads as 'this app is always listening' and is the single most likely reason a user uninstalls it. RECOMMENDATION: default to start-on-keydown (mic indicator only lit while the key is held; 14-27 ms of clipped leading audio is well inside human press-then-speak reaction time), and offer a 'Low-latency mode (mic stays active)' preference that pre-warms plus flushes a 300-500 ms pre-roll for users who complain about clipped first syllables.
- Do not fight the 100 ms tap granularity. Request bufferSize 4800 (200 ms at 24 kHz, 100 ms at 48 kHz). Transcription does not care — SpeechTranscriber emitted volatile results continuously with 170 ms buffers. The only consumer that cares is the VU meter, which must interpolate.
- VU BALLISTICS (validated numerically at a 60 Hz tick): one-pole `needle += (target - needle) * (1 - exp(-dt/tau))` with attackTau = 0.065 s reaches 0.9901 of full deflection at exactly 300 ms, matching the ANSI C16.5 VU integration time. Use releaseTau = 0.150 s (needle falls to 0.0164 in 600 ms) for a needle that does not chatter, or set releaseTau = attackTau for a spec-exact symmetric VU. Map -54 dBFS (rest) to 0 dBFS (full deflection) onto the sweep; mark '0 VU' at -18 dBFS (needle 0.667) and the red zone above -6 dBFS (needle 0.889). Peak indicator: hold 1.5 s then fall at 20 dB/s (verified decaying from 1.000 to 0.473 over the following 1.3 s). Measured room/voice levels for calibration: quiet room RMS -61 to -48 dBFS, speech RMS -18 to -13 dBFS, peaks up to +1.7 dBFS.
- UPDATE RATE: run the ballistics on a 60 Hz main-actor tick reading the last RMS/peak out of a Mutex. Driving the same ballistics from the tap instead reaches full deflection in 8 callbacks (683 ms) in visible 100-400 ms steps — proven in the probe. The tap writes a `(rmsDB, peakDB, seq)` struct under a lock at 2.5-10 Hz; the UI interpolates. Do NOT publish an @Observable/@Published value per buffer and do NOT publish per UI frame from the audio side.
- YIELD DIRECTLY FROM THE TAP. No hop needed. The tap is not a real-time render thread — measured non-main, QOS_CLASS_DEFAULT, sched_priority 31, SCHED_OTHER; an AVAudioPCMBuffer allocation inside it costs 12-49 us and AsyncStream.Continuation.yield costs <= 50 us, against a >= 100 ms budget. Adding a lock-free ring + dispatch hop would only add latency and a second failure mode.
- COPY QUESTION, DEFINITIVE ANSWER: you do not have to copy, but in Edict you always will anyway. AVAudioNode.h documents the tap block as receiving 'copies of the output of an AVAudioNode', and empirically retaining all 40 tap buffers over 4 s produced 40 distinct objects, 40 distinct mData pointers, and 0 content changes — the engine allocates a fresh buffer per callback that owns its data. (Earlier confusion: with only 8 buffers pinned, 17 callbacks showed 9 distinct addresses — that is malloc reusing freed addresses, not the engine reusing a live buffer.) Since the analyzer format differs from hardware, every buffer goes through AVAudioConverter into a buffer you allocated, so the yielded buffer is yours by construction. Rule for the codebase: NEVER yield or store the tap's buffer object; always yield the converter output (or EdictCapture.deepCopy for the no-conversion path).
- ONE AVAudioConverter INSTANCE, reused across every buffer of an utterance, touched only from the tap. Creating a converter per buffer resets the polyphase resampler state and inserts a discontinuity at every 100-400 ms boundary. Create a fresh converter whenever you rebuild the engine (device change), because the input format changed.
- Handle the `bestAvailableAudioFormat == nil` case by falling back to `transcriber.availableCompatibleAudioFormats` (returns [16 kHz Int16, 8 kHz Int16] here; pick the highest rate) and only then to the hardware format unchanged. Never force-unwrap it.
- STREAM LIFECYCLE: one AsyncStream + one SpeechAnalyzer per utterance. `continuation.finish()` on key-up is what makes `analyzer.finalizeAndFinishThroughEndOfInput()` return; verified working over a 14 s session producing 5 final results and a complete transcript. Keep the gate flag and the continuation under a single Mutex — reading them separately races into yielding onto a finished stream.
- Instrument `dropped` and `conversionFailures` from day one and surface them in the history UI. A garbled transcript in this pipeline is almost always dropped buffers or a converter/format mismatch, not the model. In every clean run the counters were tapBuffers=87, yielded=87, dropped=0, convErrors=0.
- PRIVACY NOTE for the product: while running the end-to-end probe, the AirPods mic picked up and accurately transcribed a live conversation happening in the room, not the synthesized test phrase. This is direct evidence of how much a pre-warmed mic captures. Whatever mode you ship, the history store must be local-only and easy to purge, and 'delete this transcript' should be one click.

### Still unknown

- Built-in MacBook Pro Microphone (48000 Hz, 512-frame HW buffer, 26-frame device latency) was never measured directly — AVAudioEngine refuses to target a non-default input device (-10868), and changing the system default input is a system-settings change I did not make. All timing numbers above are AirPods Pro (24000 Hz, 480-frame HW buffer, 240-frame = 10 ms device latency, Bluetooth). Expect the built-in mic to lose LESS than the measured 14-27 ms on keydown, and to deliver 100 ms rather than 200 ms buffers for a bufferSize of 4800. Re-run `probe-audio loss` and `probe-audio clamp` with the built-in mic as system default before finalizing the pre-warm decision.
- Whether a self-signed (non-ad-hoc) code-signing certificate actually stabilizes the TCC designated requirement across rebuilds. Verified that ad-hoc gives `designated => cdhash H"..."` and that the cdhash changes every rebuild; the fix is inferred, not tested, because it requires creating a keychain certificate.
- Behavior when the input device disappears mid-utterance (AirPods disconnect, USB mic unplug). AVAudioEngine.h says the engine stops itself and posts AVAudioEngineConfigurationChangeNotification, and EdictCaptureHost is written for that, but the notification was never observed firing — no hardware was unplugged. Also unknown: whether the in-flight SpeechAnalyzer should be finalized or cancelled on that path.
- Virtual and aggregate input devices (conferencing loopbacks, camera-app audio) can become the system default input while their host app is running, and at least one on the test machine reported a 6000-frame (125 ms) device latency. A device with that much latency would change the keydown-audio-loss numbers substantially. Untested.
- AnalysisContext.contextualStrings was set ([.general: [...]]) and did not error, but its effect on the user dictionary was not measured — no probe drove known-hard words through it. That belongs to the dictionary-correction probe, not this one.
- Whether SpeechAnalyzer tolerates a gap in the input stream (gate closed then reopened on the same stream) or whether a fresh analyzer per utterance is mandatory. The reference implementation creates a new stream + analyzer per utterance, which sidesteps the question but costs whatever prepareToAnalyze() costs on each keypress (not separately timed).

### Verified snippets

- `audio--…` — Package.swift: SwiftPM manifest that compiles Speech + AVFAudio under Swift 6 strict concurrency on this toolchain.
- `audio--…` — EdictAudio.swift (full reference implementation): Complete, compiled, and RUN mic->converter->AsyncStream<AnalyzerInput>->SpeechAnalyzer bridge plus VU metering, permission, and device-change handling. `probeReference` is the smoke test that actually produced a transcript. Zero warnings in Swift 6 language mode.
- `audio--…` — Ring-buffer pre-roll (pre-warmed engine): Proves a pre-warmed engine gives you audio from BEFORE the keypress for free. Ran: 'at simulated keypress: ring holds 24000 frames = 1.0 s of PRE-KEYPRESS audio'. Fold this into EdictCapture.handleTap so beginUtterance() can flush the pre-roll into the stream first.
- `audio--…` — Info.plist for the .app (verified by building and ad-hoc signing a real bundle): Minimum keys for the mic prompt to work. Verified: the same binary reports .authorized when launched from a terminal and .notDetermined when launched via LaunchServices, so only the real .app path exercises the prompt.

---

## Building a real, permission-stable .app

**Verified:** True

### Summary

Built, signed, installed and LAUNCHED a real SwiftUI .app from a bare SwiftPM executable target on this exact machine (macOS 27.0 / Xcode 26.5 / Swift 6.3.2, zero signing identities). Confirmed window + Dock-regular activation policy + full app menu (["Edict","File","Edit","View","Window","Help"]) + a simultaneous NSStatusItem, all with LSUIElement absent. Ad-hoc signing works but its designated requirement is `cdhash H"..."` ONLY, so TCC forgets Accessibility/Input-Monitoring on every rebuild; worse, clean rebuilds of identical source are NOT bit-identical (the linker embeds the .o mtime in the N_OSO debug-map stabs, which then perturbs LC_UUID). `-Xlinker -S` makes the build byte-reproducible and the cdhash stable across 3 clean rebuilds — but `-Xlinker -no_uuid` is a trap: dyld on macOS 27 refuses to load ("missing LC_UUID load command"). The real answer is a locally generated self-signed cert: creatable fully non-interactively with NO sudo and NO admin password, and its DR is `identifier "com.edict.app" and certificate root = H"<cert sha1>"` — invariant across source changes, verified by mutating source and rebuilding. Two hard non-obvious blockers found: (1) `security set-key-partition-list` is mandatory or `codesign` hangs forever on an invisible GUI keychain prompt, and `security find-identity -v -p codesigning` still reports "0 valid identities" even though signing works (the cert is untrusted — CSSMERR_TP_NOT_TRUSTED — and trusting it via `add-trusted-cert` DOES need an interactive admin prompt, which is unnecessary); (2) SwiftPM `resources:`/`Bundle.module` is fundamentally incompatible with a signed .app, because the generated accessor looks for `<App>.app/<Target>_<Target>.bundle` at the bundle ROOT and codesign then fails with "unsealed contents present in the bundle root". Icon pipeline (CoreGraphics PNG -> sips -> iconutil -> .icns) works and the icon renders in the Dock with the system's standard shadow treatment.

### Traps

**A file named `main.swift` makes `@main struct EdictApp: App` a hard compile error: "'main' attribute cannot be used in a module that contains top-level code".**

> Name the file anything else (EdictApp.swift). Verified.

**Declaring `resources: [.process("Resources")]` on the app target generates `Bundle.module`, whose accessor resolves to `Bundle.main.bundleURL/Edict_Edict.bundle` — i.e. `Edict.app/Edict_Edict.bundle`, at the bundle ROOT. Putting it there makes codesign fail outright: "ProbeBundle.app: unsealed contents present in the bundle root", exit 1. So SwiftPM resource bundles and a signable .app are mutually exclusive.**

> Do not declare `resources:` on the app target. Keep asset files OUTSIDE Sources/ (e.g. a top-level Resources/ dir) and have build-app.sh copy them into Contents/Resources; read them with Bundle.main. Note that `Bundle.module` also stops compiling when no resources are declared ("type 'Bundle' has no member 'module'"), which is a useful tripwire.

**The Bundle.module accessor has a HARDCODED ABSOLUTE FALLBACK to the .build directory. Verified: an assembled .app with no resource bundle at its root silently resolved `Bundle.module` to `/private/tmp/.../.build/arm64-apple-macosx/release/Edict_Edict.bundle`. It works on the dev machine and `fatalError`s ("could not load resource bundle") anywhere else, or after `rm -rf .build`.**

> Never rely on Bundle.module in a hand-assembled .app. Use Bundle.main only.

**Clean rebuilds of byte-identical source do NOT produce byte-identical binaries. Three clean builds gave three different sha256s and three different cdhashes. Root cause located precisely: 115 differing bytes, of which the meaningful ones are a little-endian unix timestamp (0x6a8bb61e vs 0x6a8bb62b) in the N_OSO debug-map stabs — the .o file mtime — plus the derived LC_UUID and the linker's own ad-hoc signature.**

> `swift build -c release -Xlinker -S` -> bit-identical across 3 clean rebuilds. (`-Xswiftc -gnone` also works.) With a self-signed cert this does not matter at all, so only bother if you insist on ad-hoc signing.

**`-Xlinker -no_uuid` is a trap. It DOES make the binary reproducible (verified identical sha256 x3), but the resulting app will not run: `dyld[83827]: missing LC_UUID load command in .../Contents/MacOS/ProbeApp`.**

> Use `-Xlinker -S` instead, which keeps a real (and now deterministic) LC_UUID. Note `-Xlinker -S` prints a harmless `warning: no debug symbols in executable (-arch arm64)` from dsymutil and yields no usable dSYM.

**Ad-hoc signing pins the TCC identity to the binary hash. `codesign -d -r-` on an ad-hoc-signed .app yields `designated => cdhash H"..."` and nothing else — no identifier clause. Any source change therefore makes macOS treat the app as a different program and silently drop Accessibility / Input Monitoring.**

> Sign with a local self-signed cert instead. Verified DR becomes `identifier "com.edict.app" and certificate root = H"<cert sha1>"`, which stayed byte-identical across a clean rebuild AND across a deliberate source mutation (cdhash changed from 48473a91… to 9c491e79…, DR unchanged).

**`codesign -s "Edict Local Signing"` HANGS FOREVER (killed at 25s and 30s) after printing "replacing existing signature". It is blocked on an invisible/orphaned GUI keychain-access prompt (SecurityAgent spawns). `security import ... -A -T /usr/bin/codesign` alone is NOT enough on this OS.**

> Run `security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KEYCHAIN_PW" "$KEYCHAIN"` after importing. With that one line, codesign completes instantly and non-interactively. This is why the identity must live in a DEDICATED keychain with a script-known password — doing it in login.keychain would require the user's real login password.

**`security find-identity -v -p codesigning` still reports "0 valid identities found" with the working self-signed cert installed — because the cert is untrusted (`security find-identity -p codesigning` without -v shows `1) 54145D02… "Edict Local Signing" (CSSMERR_TP_NOT_TRUSTED)`). This looks like failure but is not.**

> Ignore find-identity -v; it is not the right check. Codesign works fine with an untrusted codeSigning cert. Do NOT try to fix it with `security add-trusted-cert`: attempted in the user domain (no -d, no sudo) and it hung on a GUI authorization prompt until killed at 25s, leaving an orphaned SecurityAgent dialog and no trust settings written. Trust is unnecessary. If you ever genuinely want it, that command needs the user to type their password: `security add-trusted-cert -d -r trustRoot -p codeSign -k /Library/Keychains/System.keychain <cert.pem>` (requires sudo — hand it to the user, do not automate).

**An interrupted/killed codesign run leaves a `Contents/MacOS/Edict.cstemp` file that gets sealed into CodeResources, after which `codesign --verify --strict` fails with "a sealed resource is missing or invalid / file missing: …Edict.cstemp".**

> `find "$APP" -name '*.cstemp' -delete` immediately before signing (in the script), or rebuild the bundle from scratch each time (the script does `rm -rf "$APP"`).

**Setting `LSUIElement` to true flips `NSApp.activationPolicy()` from .regular to .accessory: no Dock icon and no menu bar. Verified by A/B test on the signed app.**

> Leave LSUIElement out entirely. An NSStatusItem menu-bar extra needs no plist key at all — the probe showed activationPolicy=regular, a full 6-item app menu, the main window, AND the status item simultaneously (NSApp.windows.count == 2, an AppKitWindow at level 0 plus NSStatusBarWindow at level 25). If you later want to hide the Dock icon at runtime, call NSApp.setActivationPolicy(.accessory) instead.

**Removing CFBundleIdentifier does NOT stop the app from launching — it launches happily with `Bundle.main.bundleIdentifier == nil`. That silently destroys the TCC identity, UserDefaults suite scoping, `open -b`, and single-instance behaviour. A/B tested: every other plist key (NSPrincipalClass, LSApplicationCategoryType, CFBundleName, CFBundlePackageType, LSMinimumSystemVersion, CFBundleInfoDictionaryVersion, NSHighResolutionCapable, even CFBundleExecutable) could be removed and the app still launched as a regular app.**

> Treat CFBundleIdentifier as the one load-bearing key and assert on it in a smoke test. Keep the rest anyway (NSPrincipalClass=NSApplication and NSHighResolutionCapable are conventional; LSApplicationCategoryType only affects Finder/App-Store categorisation and is cosmetic here).

**Signing with `com.apple.security.app-sandbox = true` gives the app a container: NSHomeDirectory() was redirected to ~/Library/Containers/com.example.probebundle/Data, and that directory is unreadable AND UNDELETABLE from a normal shell ("Operation not permitted" even for rm -rf).**

> Ship non-sandboxed (app-sandbox = false), and never even test-sign a sandboxed build using the production bundle id — the stale container survives and can only be removed from Finder or by a process with Full Disk Access. I left one behind at ~/Library/Containers/com.example.probebundle from this probe; the user can delete it in Finder.

**Running the executable directly (`swift run` / `.build/release/Edict`) is NOT a valid dev loop for this app: verified bundleIdentifier=nil, all Info.plist keys nil, Bundle.main resources MISSING, and activationPolicy=.accessory (no Dock icon, no real menu bar).**

> Always iterate through ./scripts/build-app.sh. Incremental swift build + reassemble + re-sign takes ~1s here.

**`spctl -a -t exec Edict.app` reports `rejected / origin=Edict Local Signing` — a self-signed app is not notarized.**

> Irrelevant for a locally built app: `xattr -l` showed no com.apple.quarantine, so Gatekeeper is never consulted and `open` works. It only bites if the .app is zipped/AirDropped/downloaded; then the recipient needs right-click > Open once, or `xattr -dr com.apple.quarantine Edict.app`. The build script already runs `xattr -cr` before signing.

**`iconutil -c icns` fails with the unhelpful "Edict.iconset:Failed to generate ICNS." when NOTHING in the directory lands in a slot (I hit it when a shell quoting bug produced a single file literally named ".png").**

> **Corrected.** The original entry read this as "if any of the ten expected filenames is wrong or
> missing" and recommended emitting exactly ten names. That was wrong, and it was reproduced wrong
> twice — once by the incident, once by a later reader who designed around it. Measured: a SUBSET
> converts fine (a one-file iconset produced a valid 621,571-byte icns); the digits in the filename are
> IGNORED, because `iconutil` picks the slot from the file's real pixel dimensions plus the `@2x`
> suffix; and files it cannot place are dropped SILENTLY. So the failure means "no file landed
> anywhere", not "one name was wrong".
>
> The ten canonical names are still what to emit — they cover every slot the OS asks for, and naming
> them makes the script readable. Just do not believe the rule is enforced.
>
> Still true and still worth the line: avoid `set -- $spec` inside the loop under zsh; make-icon.sh
> uses a `while read name px` heredoc instead.

**SwiftPM emits `warning: 'edict': found 1 file(s) which are unhandled; explicitly declare them as resources or exclude from the target` for any non-source file left under Sources/.**

> It is only a warning, but keep assets in a top-level Resources/ directory outside Sources/ so it never appears. (Alternative: `exclude:` in the target.)

**`NSStatusBarWindow` is not a public type — `$0 is NSStatusBarWindow` is "cannot find type ... in scope".**

> Filter with `NSApp.windows.first { $0.canBecomeMain }` to find the real app window.

**Using `osascript -e 'tell application id "..." to quit'` in the build script to close a running copy would trigger a macOS Automation consent prompt for the terminal.**

> Use SIGTERM to the pids from `pgrep -f "/Edict\.app/Contents/MacOS/Edict"`, poll for exit, then SIGKILL as a fallback. No permission needed. The pgrep pattern deliberately matches both ./build/Edict.app and ~/Applications/Edict.app.

**`--options runtime` (Hardened Runtime) enables library validation, so the app can then only load code signed by the same certificate or Apple.**

> Fine for Edict (system frameworks only), and verified the app launches with it and the DR is identical with or without it. If you ever load a third-party dylib or plugin, either drop `--options runtime` or add `com.apple.security.cs.disable-library-validation`.

### Recommendations

- Deliver via a hand-assembled .app + a stable SELF-SIGNED certificate, not ad-hoc. This is the single highest-value decision: it makes the TCC designated requirement `identifier "com.edict.app" and certificate root = H"..."`, so the Accessibility and Input Monitoring grants survive every rebuild, and it means you do not need reproducible builds at all.

  **Amended on the symbols.** This used to end "(keep your debug symbols)", and build-app.sh now strips
  them, so the authoritative document was recommending the opposite of what the build does. Measured:
  `strip -S -x` removes ~4.6 MB of `__LINKEDIT` (84,969 symbols down to 6,612; `__LINKEDIT` 5,311,640
  to 729,160) with `__TEXT,__text` and all eleven `__swift5_*` sections BYTE-IDENTICAL, and `LC_UUID`
  unchanged — so symbolication against the unstripped copy still works. The strip must run BEFORE
  codesign: run after, it prints "warning: changes being made to the file will invalidate the code
  signature", **exits 0** so `set -e` catches nothing, and `codesign --verify --strict` then reports
  "plist or signature have been modified" while the process is SIGKILLed on first page-in. The grants
  themselves are not at risk from this — the DR is cert-root plus bundle id, not a cdhash — so the cost
  of getting the order wrong is an app that cannot launch until re-signed, not a re-grant.
- Provision the identity into a DEDICATED keychain (~/Library/Keychains/edict-signing.keychain-db) with a password baked into the script, and always follow `security import` with `security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k <pw> <keychain>`. Pass `--keychain <path>` to codesign so the user's keychain search list is never modified (verified working with the keychain absent from the search list). Zero sudo, zero GUI prompts, verified from a completely clean state.
- Back up (or commit, encrypted) the .p12 of that certificate — or at least document that deleting the keychain forces a new cert and therefore a one-time re-grant of Accessibility/Input Monitoring. This is now the only thing that can break the dev loop.
- Never declare `resources:` on the app target. Put assets in a top-level Resources/ dir, copy them into Contents/Resources in build-app.sh, and read them with Bundle.main. Add a startup assertion that Bundle.main.bundleIdentifier != nil and that a known seed resource resolves, so a broken bundle fails loudly instead of at first use.
- Ship non-sandboxed with `com.apple.security.app-sandbox = false`, `com.apple.security.device.audio-input = true` (required by the hardened runtime, harmless otherwise), and `com.apple.security.automation.apple-events = true` only if you actually fall back to AppleEvents for text insertion. Do not test-sign a sandboxed build with the production bundle id — the container it creates is undeletable from a shell.
- Do not set LSUIElement. Edict is a regular windowed app that also shows a menu-bar extra; both were verified to coexist with activationPolicy == .regular. Use NSApp.setActivationPolicy(.accessory) at runtime if you later want an optional "hide Dock icon" preference.
- Install to ~/Applications with `ditto` (preserves the signature), then `lsregister -f` so Finder/Dock pick up the new icon and Info.plist. Grant permissions against the installed path, not ./build, so the path shown in System Settings is stable.
- Have build-app.sh refuse to overwrite a running copy: pgrep on the executable path, prompt when on a tty, `die` when not, and honour EDICT_KILL=1 for CI/agents. Both branches were exercised.
- Keep the CoreGraphics icon generator in-repo (scripts/make-icon.sh) rather than committing a binary .icns; it regenerates in ~2s, needs no design assets, and the build script auto-invokes it when Resources/AppIcon.icns is missing.
- Do not iterate with `swift run` — a bare binary has no bundle identifier, no Info.plist, no resources, and comes up as an .accessory app. Make ./scripts/build-app.sh the only way anyone launches Edict.

### Still unknown

- I did NOT empirically confirm that a TCC grant actually persists across a rebuild, because granting Accessibility/Input Monitoring requires the user to click in System Settings. The evidence is strong but indirect: `codesign -d -r-` shows the designated requirement is cert+identifier based and stayed byte-identical across a clean rebuild and a deliberate source change. Worth a 2-minute manual confirmation: grant Accessibility, rebuild, re-check that AXIsProcessTrusted() is still true.

  **Observed 2026-11-26.** A bundle rebuilt six minutes earlier — new binary hash, same designated
  requirement — passed the Input Monitoring gate and created its consuming tap within a second of
  its first launch. See "A second installed copy is an old build writing the user's history".
- Whether `com.apple.security.device.audio-input` is strictly required for mic access on a NON-sandboxed app under `--options runtime` was not tested, because doing so would pop a microphone consent dialog at the user. It is included (harmless) and verified to embed correctly. If the mic probe elsewhere in this project already exercised AVAudioEngine input from an .app, that answers it.
- Whether CGEventTapCreate / AXUIElement text injection works under this exact self-signed + hardened-runtime configuration was not exercised here (it needs Input Monitoring and Accessibility grants). The non-sandbox requirement is established from the sandbox container redirection, not from a failed tap.
- macOS 26+ also supports the new Icon Composer `.icon` asset format. The classic `.icns` route works and the system applies its standard shadow/masking treatment, but I did not test whether a `.icon` file yields a better result on Tahoe-style icon rendering (liquid glass / tinted modes).
- `-Xlinker -S` discards debug symbols and produces no usable dSYM (`warning: no debug symbols in executable`). With the self-signed-cert route it is unnecessary, so this only matters if you want BOTH ad-hoc signing and symbolicated crash reports — in that case you would need to patch LC_UUID to a content-derived value post-strip, which I did not build.
- Leftover from this probe that I could not remove: ~/Library/Containers/com.example.probebundle (created by the sandbox A/B test; "Operation not permitted" from a shell). Delete it from Finder if you want a clean machine. Everything else was cleaned up: keychains removed, keychain search list restored to the original two entries, ~/Applications/Edict.app removed, `security find-identity -v -p codesigning` back to 0 identities.

### Verified snippets

- `bundle--…` — Package.swift: SwiftPM manifest for a GUI app target. Note: NO `resources:` — declaring them creates Bundle.module, which cannot live inside a signable .app.
- `bundle--…` — Sources/Edict/EdictApp.swift: Minimal @main SwiftUI app + AppDelegate with an NSStatusItem menu-bar extra, compiled in Swift 6 language mode and verified to launch as a regular Dock app. FILENAME MUST NOT BE main.swift.
- `bundle--…` — Resources/Edict.entitlements: Minimal entitlements. MUST be non-sandboxed. Verified to embed correctly and the app runs with them, with and without --options runtime.
- `bundle--…` — Contents/Info.plist (generated): The complete Info.plist that was actually signed and launched. Empirically: only CFBundleIdentifier is truly load-bearing (removing it leaves Bundle.main.bundleIdentifier == nil, which destroys TCC identity); every other key here is optional for launch but keep them all.
- `bundle--…` — scripts/make-icon.sh: Generates Resources/AppIcon.icns from nothing (no design assets). Verified: renders, converts, and the Dock shows it with the system shadow treatment.
- `bundle--…` — scripts/build-app.sh: swift build -> signed, launchable Edict.app, plus `install` to ~/Applications. Ran end-to-end from a totally clean state (no keychain, no .build, no icon): bootstraps the signing identity, builds, generates the icon, signs, installs, verifies. Idempotent (3 consecutive runs -> identical designated requirement), no sudo, no GUI prompts.
- `bundle--…` — ad-hoc fallback (only if you refuse the cert): If you insist on ad-hoc signing, this is the ONLY way to keep the cdhash (and therefore TCC grants) stable across clean rebuilds of identical source. Verified: 3 clean rebuilds -> identical bundle cdhash 43c1fdeb17a62a0c17791d801eb9d7a4e7042825.

---

## File transcription — module choice, measured (integration pass)

**Verified:** True — measured on this machine during the file-import integration, with a probe that
ran both modules over the same files through `SpeechAnalyzer(inputAudioFile:)`, and then end to end
through the shipped `Edict.app`.

### Summary

**§1's "use `DictationTranscriber`, never `SpeechTranscriber`" is correct for *live dictation* and
wrong for *file import*.** The two conclusions do not conflict, because they rest on different
measurements: §1 measured vocabulary biasing (which only works on `DictationTranscriber`), and this
section measures bulk accuracy and throughput on a whole file, where biasing is not the deciding
factor and there is no speech onset to hide its setup cost behind.

Same 377 s English script (`long.aiff`, `say`-generated), same explicit
`attributeOptions: [.transcriptionConfidence, .audioTimeRange]`, word error computed by Levenshtein
against the source script:

| module                 | word error | wall  | realtime | final results |
|------------------------|-----------:|------:|---------:|--------------:|
| `DictationTranscriber` |     10.1 % | 25.0s |    15.1x |             7 |
| `SpeechTranscriber`    |  **4.2 %** |  5.7s | **66.4x**|            64 |

`DictationTranscriber` produced "It is a push to talk. Dictation tool for macOS" and "the text
appears that the cursor"; `SpeechTranscriber` produced "Edict is a push to talk dictation tool for
macOS" and "the text appears at the cursor". The ~9x higher final-result count also matters for
subtitles, since a cue can only be cut at a result boundary.

End to end through the running app (drop/`open -a`, `AVAssetReader` → the streaming
`AsyncStream<AnalyzerInput>` path → history), `SpeechTranscriber`, en-US:

| file                        | audio   | wall  | realtime | segments | note                |
|-----------------------------|--------:|------:|---------:|---------:|---------------------|
| `short-mono.wav` 16 kHz mono|   6.05s | 0.53s |    11.5x |       16 | first file, cold    |
| `short.m4a`                 |   6.05s | 0.26s |    23.1x |       16 |                     |
| `video_audio.mp4`           |   6.00s | 0.22s |    27.4x |       17 | video container     |
| `short.mp3`                 |   6.11s | 0.36s |    17.0x |       16 |                     |
| `long.m4a`                  | 377.46s | 5.00s |    75.5x |     1007 | 4.1 % word error    |
| `indonesian.aiff` (id-ID)   |  18.81s | 0.59s |    31.9x |       38 | dictation fallback  |

### Traps

**`SpeechTranscriber` covers 45 locales against `DictationTranscriber`'s 54, and Indonesian is in
the gap: `SpeechTranscriber.supportedLocale(equivalentTo: id-ID)` returns nil.** Refusing the file
would be the obvious bug; silently transcribing it with the wrong locale would be the worse one.

> `SpeechEngine.resolveImportModule(preferGeneral:localeIdentifier:)` falls back to
> `DictationTranscriber`, which transcribed an 18.8 s Indonesian clip word-perfect at 31.9x realtime.
> It also falls back when `SpeechTranscriber` supports the locale but its assets are **not
> installed** — downloading inside an import would stall a queue the user is watching for an
> unbounded time.

**On `id_ID`, `DictationTranscriber` returns `audioTimeRange` on every attribute run and
`transcriptionConfidence` on NONE of them.** Measured: 38 runs, 38 with a time range, 0 with a
confidence — with both attributes asked for explicitly. Code that requires confidence in order to
collect a run therefore drops every Indonesian word, which produces an **empty `segments` array**
and makes subtitle export impossible for that language while nothing looks broken. This was a real
bug in the first integration pass, caught only because the Indonesian file was actually run.

> Collect a run when it carries *either* attribute. `WordConfidence.confidence` is `Double?` for
> exactly this reason, and a run with no confidence is not offered to the dictionary as a
> low-confidence suggestion (`(word.confidence ?? 1) < threshold`).

**`SpeechTranscriber.TranscriptionOption` has exactly one case, `etiquetteReplacements` (profanity
masking) — there is no `.punctuation`.** It punctuates and capitalises by default; measured output
"Hold the right option key, speak, and release, and the text appears at the cursor." Do not go
looking for the option `DictationTranscriber` has.

**The named `SpeechTranscriber` presets carry the same `attributeOptions == []` problem as
`DictationTranscriber`'s** (§7). `.timeIndexedTranscriptionWithAlternatives` exists and looks like
the right thing, but the explicit initializer is still what the code uses, because it is the only way
to be sure both attributes are on.

### Recommendations

- Live dictation stays on `DictationTranscriber` — §1 stands. Imports default to `SpeechTranscriber`
  where the locale allows, with `Settings.importUsesGeneralModel` to put them back on the dictation
  model for a user who would rather have the vocabulary biasing.
- The correction pass (layer 2 of the dictionary) runs for both modules, and it is the only
  dictionary layer an import gets when the general model is in use.
- One module and one analyzer per file, never reused — §3 applies unchanged, and `ImportQueue` is
  serial partly because of it.

---

## File transcription — the Whisper route (2026-11-26)

**Verified:** partly. What was run on this machine (Apple M5 Pro, 24 GB) is listed first; what was
not is listed last, and the second list is the longer one.

Edict hands an imported file to the external `transcribe-meeting` command and reads back the JSON it
writes (CONTRACTS amendment 51). The method's own measurements — pieces against whole-file runs,
large-v3 against large-v2, what a prompt does — are in that tool's README and were not repeated here.

### Run here

| What | Result |
|---|---|
| The tool alone, 150 s cut from a real two-voice meeting | 37 s wall: large-v3 17.6 s, large-v2 18.9 s, speakers 0.6 s |
| `MeetingLiveTests.endToEnd`: 14.3 s of `say` speech through `ImportQueue` and the installed tool, started with `PATH=/usr/bin:/bin:/usr/sbin:/sbin` | 8.1 s wall, 44 words, 44 segments, quality `good`, no warning |
| Same run, the name "Contoso" | came back "Contazo" from both models — the synthetic voice, so the test does not require it |
| Offline suite | 24 tests across three suites pass with a shell script standing in for the tool |
| SIGTERM to the real tool mid-run, 20-minute clip | tool exited 143 and its `whisperkit-cli` child was gone within 3 s |

The bare `PATH` matters: an app started from Finder gets exactly that, and the tool finds `python3`,
`whisperkit-cli` and `ffmpeg` by name. `MeetingTool.childEnvironment` puts `~/.local/bin`,
`/opt/homebrew/bin` and `/usr/local/bin` in front.

The 8.1 s figure is with both models already in the file cache from the run before it. The queue's
progress estimate assumes 20 s of start-up plus the audio's length divided by 3.3; the 3.3 is the
tool's own figure for a 2 h 19 min recording (about 42 minutes), not one taken through Edict.

### Traps

**`Process.terminate()` reaches only the tool, not what it started.** `transcribe-meeting` is a
Python script that runs `whisperkit-cli`; SIGTERM to Python leaves the child reading 3 GB models on
the Neural Engine for as long as the pass had left to run. The tool now answers SIGTERM by sending
it to its own children before it exits. `cancelTerminatesTheTool` proves Edict's half with a script
that sleeps. The tool's half was checked by hand: started on a 20-minute clip, sent SIGTERM seven
seconds in with `whisperkit-cli` running as its child, and three seconds later both were gone and the
tool had exited 143.

**The tool's step lines name the file.** Its first line is `<filename>: <length> long`, and its last
is the output path. Only lines matching a known step become anything a caller sees
(`MeetingTool.step(fromLine:)`), and a failure reason is logged `.private`.

**`ImportQueue.cancel` aborts the speech engine for the running item.** That is right for an Apple
import and wrong for this one, which never held the engine: a user dictating while a forty-minute
job is cancelled would have lost the dictation. `runningIsMeeting` gates it, and
`cancelStopsTheJob` asserts the engine was not touched.

**Quitting does not cancel a task.** The process exits before a cancellation is delivered, so a
Whisper run outlived Edict on Cmd-Q and its `--out` folder (the transcript, several times over)
stayed in the temporary directory. `AppModel.shutdown` now calls `MeetingTool.stopAllRuns()`, which
sends SIGTERM to every running tool and deletes its folder synchronously; folders older than a day
left by a crash or a force-quit are removed at the start of the next run. `stopAllRuns` is
process-wide, which is why the test suite that runs real processes is `.serialized`: in a suite of
its own the quit test killed a parallel test's tool.

**Two Edict processes are two writers on `history.json`.** Each reads the file once and saves its
whole in-memory array over it, and each installs a hotkey tap. `build/Edict.app` has the same bundle
id as the installed copy and is registered with LaunchServices, so Spotlight can open it. Since
2026-11-27 a second process activates the first and exits in `applicationWillFinishLaunching`,
before either store is read. Measured: `open -n build/Edict.app` with the installed copy running
logged "another Edict is running (pid 75425); handing over and exiting" 3 s after launch, one Edict
process remained, and `history.json` and `dictionary.json` were byte-identical before and after.
Files the second process was opened with are dropped, not forwarded.

**History is loaded by the main window's `.task`.** A file opened from the Finder or the Dock, or
through File › Open, can reach the queue first, and an import finishing before the load would save a
history of one entry over the file. Those two routes now go through `enqueueImportsOnceLoaded`,
which holds the files until `bootstrap` has read both stores. This was not reproduced; it was found
by reading the code, and the hold is not covered by a test.

### Not verified

- **Nobody has dropped a file on the built app.** The route was driven from a test process. The
  installed `Edict.app` was built and signed with this code and never launched by an agent.
- A real meeting through Edict. The longest audio that went through Edict's code is 14.3 s of
  synthetic speech.
- Cancelling a real run *from Edict's Cancel key*. The signal was sent by hand, not by the app.
- `--language id`. Every figure in the tool's README was taken with the base pass forced to
  English. An `id-ID` row sends `id`, which is the same pipeline in a configuration nobody measured.
- A recording that switches between Indonesian and English. The tool handles that with a second
  pass over hand-picked ranges, which Edict does not run: the transcript is one forced language
  throughout, and Whisper translates the other one into it.
- A missing model, a missing `whisperkit-cli`, and a tool older than the JSON layout, other than
  through the stand-in script.
- The proof sheets `pane-import-whisper` and `settings-import-whisper` were rendered and looked at
  in light appearance only.

---

## Findings from building and running the app

Everything above came from probes written before the app existed. Everything below was found by
*running* Edict on a real machine with permissions actually granted — which is where the probes' two
biggest unknowns finally got answered, and where several things the probes could not have predicted
turned up.

### The push-to-talk key, finally observed

**Karabiner DOES preserve the left/right device bit.** This was the single highest-risk open question
in the whole project: the probe could not observe one real keystroke, and if Karabiner's DriverKit
virtual keyboard normalised the device bits, Right Option could never be distinguished. Measured with
a tap running from a terminal that holds Input Monitoring:

    press    keyCode=61  raw=0x00080140    <- 0x40 present, right Option
    release  keyCode=61  raw=0x00000100
    (left control, for comparison)  keyCode=59  raw=0x00040101

**But every synthesized event carries an extra bit: `0x100`, `kCGEventFlagMaskNonCoalesced`.** Note it
is present even on release, where all modifiers are otherwise clear. So the expected `0x00080040`
arrives as `0x00080140`.

> Consequence: **bit-test, never compare raw flag values for equality.** Any code that matches an
> expected raw word will silently never fire on a machine with a keyboard remapper. `isHeld` is a
> bit test and was correct; anything new must be too.

**A live tap is diagnosable without any permission.** `CGGetEventTapList` needs nothing, reports every
tap's owning pid, whether it is enabled, and the mask it was actually granted. On this machine a
healthy Edict reads:

    pid    enabled  mask      process
    41381  YES      0x1c00    Edict            <- keyDown|keyUp|flagsChanged, nothing stripped
    24968  YES      0x4c00    BetterTouchTool

That single call distinguishes "permission denied" (mask stripped to `0x1000`, or a dead port) from
"permission fine, bug is ours" in about a second. It is the first thing to run on any "the hotkey does
nothing" report.

### `AsyncStream` has exactly one consumer, and RESTART broke it

`HotkeyMonitor.events` returned a **single stored `AsyncStream`**. `startHotkey()` cancelled the
existing consumer task and started a new one over that same stream — so after the user pressed RESTART,
the replacement iterator received nothing, for ever.

The symptom was maximally misleading. The monitor kept working perfectly and logged so:

    hotkey armed
    hotkey released after 7365 ms

Tap alive, keycode matched, device bit intact, arm and release clean — while the controller sat behind
a dead iterator, so `begin()` was never reached and **not one error appeared anywhere**. The key simply
did nothing.

> Fix: create the consumer **once** and never cancel it on a restart. Safe because the continuations
> are finished only in the monitor's `deinit`, so one long-lived iterator survives any number of tap
> stop/start cycles. Generally: an `AsyncStream` is not a broadcast channel, and a stored one must
> never be handed to a second iterator.

### The speech session leaked, and a bounded wait was the wrong fix

Users saw "I press the key, it opens, then closes after a few seconds" — on alternating presses.

    17:24:21.717  utterance done: 3 words, injection paste
    17:24:23.836  hotkey armed
    17:24:25.395  previous session still active after 1.5 s; refusing to start a second
    17:24:27.015  hotkey armed
    17:24:27.205  capture started              <- the next press works

`activeSession` was still held **3.7 s after `utterance done`**. Root cause: `beginSession` awaits an
asset check, a format query and `prepareToAnalyze` *between* testing `activeSession == nil` and
assigning it. Two presses could both pass the gate, both build an analyzer, and the second overwrite
the first — orphaning a live analyzer and wedging the engine.

> Fix: claim the slot **before** any of those awaits. The 1.5 s ceiling that predated this is a safety
> valve for a genuinely wedged analyzer, not the fix — finalize measures 0.15–0.53 s, so a healthy
> hand-back has ~3x headroom. A first attempt that merely widened that ceiling treated a leak as a
> race and would have delayed the same failure.

### `WindowGroup` multiplies windows; use `Window`

`WindowGroup` is a *template*. Every `application(_:open:)` file-open request instantiated another copy,
and SwiftUI restored all of them on the next launch, so the count compounded — **18 windows** after a
handful of test imports. Edict has exactly one main window and is not a document app.

> Fix: a plain `Window` scene. Also purge `~/Library/Saved Application State/<bundleid>.savedState`
> once, or the accumulated windows come back.

### XML comments in an entitlements file break codesigning

`codesign` parses entitlements with `AMFIUnserializeXML`, **which rejects XML comments**, while
`plutil -lint` passes the same file happily. The failure is
`AMFIUnserializeXML: syntax error near line 10` and no `.app` gets signed at all.

> Fix: no comments in `.entitlements`. Put the rationale in the build script. `plutil -lint` is not a
> sufficient pre-flight check — grep for `<!--` as well.

### Text Input Services must be called on the main thread

`TISGetInputSourceProperty` (used for the layout-correct Cmd-V keycode lookup, RECON §15) reaches
`dispatch_assert_queue(main)` and **`SIGTRAP`s** rather than returning an error. `TextInjector` is an
actor on its own queue, so the lookup crashed the app 1.6 s after launch on every pre-warm.

> Fix: mark the keycode lookup `@MainActor` and hop for it.

### `defaults delete` does not reach a running app

`cfprefsd` serves a cached value. This invalidated an experiment and produced a confident wrong
conclusion: deleting a saved window frame and relaunching gave a byte-identical frame every time, which
was read as proof that frame restoration was not involved.

> Fix: `killall -HUP cfprefsd` after any `defaults delete`, before measuring.

### An external Accessibility client resizes this app's windows

The window is created at exactly the requested size, and then three AX writes arrive:

    _AXXMIGSetAttributeValue -> SetAttributeValue
      -> NSAccessibilityEntryPointSetValueForAttribute
      -> -[NSWindow _setFrameCommon:display:fromServer:]

snapping it to a half-screen strip. A 40-line SwiftUI app reproduces it **only once placed in a signed
`.app` bundle**, and it beats a hard `.frame(width:height:)`, so no layout change prevents it. This
machine runs BetterTouchTool with snap areas enabled; the attribution is circumstantial but the
mechanism is proven.

> **Do not add code that fights the user's window manager** by re-asserting a size on a timer. That was
> tried during diagnosis and is not shippable. Diagnose window-size complaints by attaching a
> `didResize` observer and reading the backtrace before assuming the bug is ours.

### `SMAppService` works for a self-signed, non-notarized app

Verified with a signed probe bundle in `/Applications`: `register()` -> `enabled`, persisting across
process launches (the record lives in launchd), `unregister()` -> `notRegistered`.

> Also: do **not** mirror the state into a stored preference. `SMAppService.mainApp.status` is the truth,
> and the user can change Login Items behind the app's back, so a cached copy can only go stale.

### A test suite cannot clean up its own `UserDefaults` suites

`removePersistentDomain(forName:)` leaves a 42-byte `{}` plist; `synchronize` plus `removeSuite` changes
nothing; deleting the file makes it vanish and then **`cfprefsd` rewrites it about 4 s later**. No
`deinit` or per-test hook wins that race. 85 stray `com.edict.tests.<UUID>.plist` files accumulated in
`~/Library/Preferences`.

> Fix: a `UserDefaults` subclass holding values in memory that never touches
> `~/Library/Preferences` at all. A suite never written to leaves no file.

### Apple's on-device models are conservative, not merely worse

The most consequential finding for what this app can honestly claim. A real 70-minute business meeting —
two-plus speakers, Indonesian and English code-switched, far-field — produced **1,128 words for 4,197
seconds: about 16 words per minute**, against ~150 for normal speech. The output was largely filler and
empty runs.

It was not a pipeline fault. `droppedBuffers` 0, segments spanning 131 s to 4,117 s, mean level
−29.6 dB / −25.9 LUFS. Measured on a 300-second slice:

    clean synthetic speech, SpeechTranscriber en-US ....... 819 words   (the engine is fine)
    the real meeting, SpeechTranscriber en-US .............. 61 words
    the real meeting, conditioned +7dB/highpass/compress ... 75 words
    the real meeting, DictationTranscriber id-ID ........... 18 words   (fluent, CORRECT Indonesian)
    the real meeting, DictationTranscriber en-US ............ 0 words

> On far-field, overlapping, reverberant audio these models **emit nothing rather than guessing**. That
> is why a bad transcript is sparse rather than confidently wrong, and why `DictationTranscriber` — tuned
> for close-mic dictation — returned literally zero. **Audio conditioning does not rescue it** (61 -> 75),
> so do not build a de-noising pipeline. This class of recording needs a Whisper-class model, which this
> app deliberately does not ship. Note the Indonesian output, though tiny, was accurate: the models are
> not broken, they are quiet when unsure.

### Short sections make the model guess, so word count alone is a liar

Transcribing per-section (for language detection) raised a difficult slice from **91 to 245 words** while
mean confidence collapsed to **0.288 with 57% of words below 0.30** — against 0.94 and 0% on two clean
files.

> Consequence: more words is not better, and a words-per-minute quality metric can be fooled by the very
> feature meant to improve quality. Any quality verdict must gate on confidence as well as rate. And rate
> must be measured against *detected speech*, not wall clock, or a mostly-silent voice memo is slandered.

### Language detection over two transcripts is viable, with a measured margin

Each model is excellent on its own language and turns the other into phonetic mush that is not words in
either language, which is trivially separable without any ML. Function words and affixes — a few hundred
entries compiled into the binary — scored **8 of 8** on strings the two models actually produced, with a
worst true-positive margin of 0.767 against 0.263 for genuinely ambiguous input.

On a clean bilingual fixture, four alternating turns: 4 of 4 sections chose correctly and word error fell
from 41.5% (en-US alone) and 51.2% (id-ID alone) to **7.3%**. Cost is **4.3–5.1x**, not 2x — the overhead
is per-utterance finalize latency, not analyzer construction.

> A marker claimed by more than one language must be **discarded outright**. Loanwords are everywhere in
> this domain (team, revenue, persen) and counting them only dilutes the margin.

### Atomic writes protect against a torn file, not a wrong one

An automated verification run exercised the import path against the installed app — which writes to the
real `~/Library/Application Support/Edict` — and a user's transcript history came back with two entries
where there had been thirty. **No backup existed anywhere**: not in the support directory, not a temp
file, and Time Machine held only OS-update snapshots.

> Two fixes, both in `AppPaths`. `EDICT_SUPPORT_DIR` redirects every path, so automation is isolated by
> construction rather than by remembering. And `writeAtomically` keeps the outgoing version as
> `<name>.bak`. Anything automated that exercises the real app must set the override *before* it starts.

### Two things that constrain how UI can be verified

**Screen Recording is denied to any process an agent starts** — `screencapture -l` fails and
ScreenCaptureKit returns `-3811` even from a locally-signed bundle. Proof sheets are therefore
`ImageRenderer` output of the real views, not photographs of a live window.

**`ImageRenderer` does not rasterise a `ScrollView`'s contents** — lists and transcript trays come out
empty. Views that need proving offline expose an `unbounded` hatch used only by fixtures.

---

## On-device text refinement — `FoundationModels`

Post-dictation clean-up, bullets and summaries run on Apple's on-device model, which keeps the app's
central privacy property intact: nothing leaves the machine and there is no key to manage.

    SystemLanguageModel.default.availability ......... available
    contextSize ..................................... 8192 tokens on macOS 27
    supportsLocale(en_US) ........................... true
    supportsLocale(id_ID) .......................... FALSE

**`supportsLocale == false` means "no guarantees", not "refuse".** Indonesian clean-up measured
excellent despite the flag, so the feature stays enabled and captions the result instead of disabling
it. Never silently substitute a language.

**Latency, measured (M5 Pro):** clean-up 0.84–1.04 s, bullets 0.97–1.17 s, summary 0.78–0.88 s,
Indonesian clean-up 1.05–1.24 s.

**The cold cost is daemon-level, not per-process.** An early probe measured 2.89 s for the first call
and it was read as a per-process warm-up. It is not: the model runs in its own daemon, and the first
call in a brand-new process measures ~1.0 s whenever that daemon is resident. `prewarm()` helps a cold
machine, not a warm one.

**Build a fresh `LanguageModelSession` per refinement.** A reused session accumulates a transcript, so
the previous dictation conditions the next one — a correctness bug in this app, not an inefficiency.

**Use `@Generable` for the bullet list** rather than parsing markdown out of a string. Parsing a model's
own formatting is how bullet lists acquire stray dashes and empty items.

**Greedy sampling.** Temperature is the knob that decides whether the model paraphrases, and
paraphrasing is invention in a tool whose job is faithful transcription.

**Instruction bloat measurably dilutes rules on this ~3B model.** Adding a fourth clause to a
clean-up instruction fixed nothing and made a filler word reappear. Keep instructions short and put
anything deterministic in code.

**Capitalisation:** with the instruction "Repair punctuation, capitalisation and sentence breaks…
Preserve every fact. Add nothing. Answer in the same language as the input", sentence case *and*
proper nouns came back correct in 6 of 6 greedy runs across two fixtures — `Thursday`, `Mark`,
`Contoso`, `Azure`, `Microsoft`. An agent working from slightly different wording saw output stay
lowercase and added a deterministic sentence-case-and-terminator pass in `TextRefiner.tidy`; that pass
is a no-op on these fixtures and harmless either way. Worth re-measuring before trusting either claim
after an OS update.

**Cancellation is genuinely honoured.** `LanguageModelSession.respond` released its caller 0.40 s into
a multi-second generation when the task was cancelled, so no watchdog race is needed.

**Model-backed tests are gated behind `EDICT_MODEL_TESTS=1`**, mirroring `EDICT_SPEECH_TESTS`, so the
default suite stays fast and offline-deterministic.

**A Claude API path was considered and deliberately not built.** A claude.ai subscription is not API
access, Swift has no official Anthropic SDK (so it would be hand-rolled HTTP), and — decisively — it
would send dictated text off the machine for a marginal gain on this task. The local model is good
enough here; revisit only if long or subtle text proves otherwise.

---

## Accessibility support for *selection*, measured per app

The first real per-app table on this project, taken with Accessibility and PostEvent actually granted —
every earlier probe was blocked on exactly this.

| App | AX read | AX replace | Fallback |
|---|---|---|---|
| TextEdit | yes, 43 units | **verified** | ⌘C, 35 ms |
| Notes | yes, 59 units | **verified** | not reached |
| Safari `<textarea>` | yes, 43 units | **success, then ignored** | paste landed |
| Google Chrome | yes, 43 units | seeded paste-only | paste landed |
| Ghostty | yes, whole viewport | `settable == false` | ⌘C, 35 ms |
| Cursor (Electron) | **no focused element** | — | ⌘C found nothing |

**Safari settles the open question from the injection probe.** It reports `settable == true`, accepts the
write with `kAXErrorSuccess`, and changes nothing. Read-back caught it and the per-app demotion fired.
That is the silent-success failure the whole verified ladder exists for, finally observed.

Two rows changed the code. **Terminals do answer the read** — Ghostty returns the selected viewport, and
an honest `kAXErrorNoValue` when nothing is selected — so a terminal is not a dead end for reading.
And **an Electron app can have no focused element at all**, so nil focus must fall through to the
fallback rather than throw.

**A false negative worth knowing about:** in Ghostty the paste verifier reported `clipboardOnly` while the
text had in fact landed, because a terminal's `AXValue` is the whole scrollback and the fingerprint check
cannot see a local change in it. So the app would claim "left on your clipboard" after it had already
pasted. Terminals may deserve treating as unverifiable-by-design rather than as a provable failure.

**The `fn` + Right Option chord is observable**, contrary to the risk flagged earlier. Posted through a
listen-only session tap: 4/4 delivered, and nothing ahead of Edict consumed them — including Siri and
SiriNCService, which hold *consuming* `.defaultTap` taps on `flagsChanged` at the same tap point. No timer
is needed for the ordering rule, because the qualifier rides on the dictation key's own event:
`keyCode 61, raw 0x20880040` with the `fn` bit set. This machine's Karabiner profile claims only `fn+esc`
and `fn+N`, and with one input source installed the Globe key's default action has nothing to switch to.

> Caveat recorded honestly: every chord measurement came from **synthesized** events. An agent cannot
> press a physical key, so the user's own press is the real confirmation.

---

## Two more `AssetInventory` traps, found while adding per-import languages

**`assetInstallationRequest(supporting:)` takes a reservation as a side effect.** Merely *asking*
whether a locale's model is installed consumes one of the five slots. Measured: asking about `en-GB`
added `en_GB` to `reservedLocales`, and the sixth distinct locale in one process throws
`SFSpeechErrorDomain Code=11 "Too many allocated locales, 5 maximum"`.

> Consequence: an availability check is not free. Prune stale reservations before checking a new
> locale, or importing in more than four or five distinct languages in one app run starts failing —
> honestly, with "could not be checked", but failing.

**Installed-state depends on `attributeOptions`.** The same locale reports differently depending on
what you ask the module for: `fr-FR` on the general module reads **installed** with
`attributeOptions: []` and **missing** with `[.transcriptionConfidence, .audioTimeRange]` — which is
what this app always requests, because per-word confidence drives the quality verdict and the
dictionary suggestions.

> Consequence: only a module built with the *real* options can answer "is this installed". A cheap
> probe with empty options will tell you yes and then the import fails.

Measured on this machine: only `en-US` and `id-ID` have models for the modules Edict actually builds.
`en-GB` and `en-AU` are installed for the general module; `es-ES`, `de-DE`, `ja-JP` and `fr-FR` all
report missing and correctly fail an import with the download sentence.

**A killed `swift test` leaves orphans that poison later runs.** `swiftpm-testing-helper` processes
survive, holding `localspeechrecognition` XPC connections *and* locale reservations. Seven accumulated
during one debugging session and made every subsequent run stall globally. Check for and kill them
before concluding that a speech test is broken.

## Wall-clock assertions are the flakiest thing in this suite

Four timeout tests in `RefinePopupTests` and one in `RefinementSurfaceTests` passed 3/3 in isolation
(0.42 s) and failed in the full 546-test run: they slept past a deadline and then asserted, which is a
bet that the timer fires before the sleep ends. Parallel suites starve the run loop and the bet loses.

> Poll for the outcome instead of sleeping past it. The deadline stays real; the assertion stops
> caring about scheduling.

And one assertion was measuring the wrong thing: `LateLocaleTests` bounded the locale decision at
`window + 150 ms`, a 37.5% margin on a wall-clock wakeup, failing about one run in three at
0.556–0.602 s against a 0.55 s ceiling. The property that matters is that the settle beats the
**release** — that is what makes the HUD correct while speech is still in progress — so the ceiling is
now the release. A timer that only settles at the end of the hold still fails it.

After both fixes: **ten consecutive full-suite runs, all green.**

## A test that cannot fail, and a test that cannot run

Two failure modes cost more than any bug found in this audit, and neither shows up as a red test.

**A gated suite is not coverage.** `EngineReservationRecoveryTests` is behind
`EDICT_SPEECH_TESTS=1` and cannot run on this machine at all: it resolves `en-GB`/`en-AU`/`en-CA`,
whose general-module assets are absent here, so `resolveImportPass` falls through to the dictation
branch and calls `startDownload` — a real network model download, kicked off in a detached `Task`
*before* the `try #require` fires. Three production stubs shipped past 580 green tests while the suite
that asserted against two of them sat there unrunnable: `let isSecondary = true` hardcoded, an
`if false,` dead-coding a whole eviction branch (swiftc accepts that silently), and a `keepSet()` whose
one-line body contradicted its own ten-line doc comment. Prefer a test that runs on every machine over
a more faithful one that needs assets, hardware, or a network; if the faithful one must be gated, write
an ungated one that reaches the same defect through a public property as well.

**An assertion can be structurally incapable of failing.** `#expect(reserved.count <= 5)` cannot fail,
because the framework throws at six and `reserve` catches and evicts — a state where Edict has
permanently leaked all five slots satisfies it. Same shape:
`#expect(Array(out.utf8) == Array(dictated.utf8))` on an ASCII-only fixture, where byte equality and
Swift's canonical-equivalence `==` are the same predicate, so a pass-through that silently folded the
user's text with `precomposedStringWithCanonicalMapping` was invisible to both. One decomposed
character in the fixture fixed it.

The check that works: apply the one-line mutation the test claims to catch, watch it fail, restore.
Everything asserted in this audit was verified that way. Two mutations survived all fifteen tests of
the most consequential function in the app — `meanConfidence` dividing by the words *collected* rather
than the words *scored*, and deduping finals on their range *start* rather than the whole range.

## Testing the function is not testing the call site

Measured, and it is the more general form of the finding above: replacing
`let payload = Self.normalise(text, for: target.bundleID)` in `TextInjector.inject` with
`let payload = text` — so Edict stops collapsing newlines for terminals entirely — left every injection
suite green. `normalise` was thoroughly tested; nothing tested that anything *called* it. The
consequence of that regression is a user's dictated bullet list arriving in Ghostty as a run of shell
commands. The same was true of `demoteToPasteOnly`: replacing both call sites with `break` was green.

Closing it needed two injected closures (the rung-0 gate, and the clipboard write), not the protocol
pair it looked like — `payload` is computed *above* the gate, so a closed gate reaches the collapse
with no AX write, no posted keystroke, and no contact with the frontmost app. **Inject the gate rather
than reading it:** a dev machine has Accessibility granted, so an ambient gate takes the AX rung and
the test passes or fails depending on whose Mac ran it.

## A test that passed only where the terminal had Accessibility

`RefineGestureController.run()` refuses at `closedGate()` before it captures a key or shows a panel,
and that gate called `AXIsProcessTrusted()` for the test process itself. 33 assertions across
`RefineGesture` and `Spoken commands — gesture` therefore passed in a terminal that had been granted
Accessibility and failed everywhere else, including an agent's shell, where every gesture came back
`.refused("Edict needs Accessibility permission…")`. The gate is now an init parameter defaulting to
the real check; both rigs pass `{ nil }`, and `closedGateRefusesFirst` pins what a closed gate must
do: no key captured, no panel, no model call, no replacement. 2026-11-27: the full suite passed
three times in a row in a shell without Accessibility (871 tests).

## swift-testing parallelises across suites; `.serialized` only orders within one

Measured with two `.serialized` suites in this target: `peak=2`, interleaved as
`+A1 +B1 -B1 -A1 +A2 +B2 -A2 -B2` — the two suites ran concurrently with each other while each kept
its own tests in order. So process-global state is not protected by `.serialized`. This matters for
anything touching `AssetInventory`: a `pruneReservations()` call inside one suite releases every
reservation outside *that engine's* keep set, process-wide, and can pull a slot out from under a
concurrently running suite mid-test.

## AVAudioPCMBuffer aborts the process on a zero-channel format

Not a throw, not a nil — an uncatchable ObjC exception that takes the test process with it. So a
"zero channels" case cannot be written as a test at all. `AVAudioFormat` traps on channels > 0
similarly. A zero-`frameLength` buffer is fine and returns (0, 0).

## The interleaved-buffer test fails by faulting, not by failing

Worth knowing before reading `AudioBufferMathTests`: `audioPlanes` exists because the tap is installed
with `format: nil` (§18), so the buffer layout genuinely changes under the app. Walking
`0..<channelCount` on an interleaved buffer reads past the end of `channelData` — which means the
plane-bound regression does not produce a failed `#expect`, it **faults the test process** on an
unallocated `channelData[1]` read. A green run there is load-bearing in an unusual way.

## The signing keychain relocks every login session

`security set-keychain-settings` disables idle and sleep locking, **not** locking at the start of a
login session. So a keychain provisioned yesterday is locked today, and every branch of
build-app.sh's `ensure_identity()` used to touch the keychain *before* unlocking it, with both streams
sent to `/dev/null` — which suppresses the message, not the GUI panel. `securityd` attributes that
panel to the caller, which is why the dialog said "security" rather than "codesign".

The dangerous part is what a dismissal did: `find-certificate` exits non-zero, the `if` reads that as
"no certificate yet", and the script falls into the provisioning path — which skips `create-keychain`
because the file exists, writes settings on a still-locked keychain (prompting again), and then
`security import`s a **second identity with the same CN**. `codesign --sign` then fails as ambiguous,
and if the duplicate is ever used the certificate root changes — which *does* cost the TCC grants,
since the measured DR is `identifier "com.edict.app" and certificate root = H"..."`.

> Unlock first, then verify the unlock took, then touch. `security show-keychain-info` exits 0 only on
> an unlocked keychain, so it is the positive check. Never silence a keychain call's stderr while GUI
> interaction is still possible, and never read a non-zero `find-certificate` as "absent".

## AssetInventory: two more traps

**Asking whether a model is installed costs a reservation.**
`assetInstallationRequest(supporting:)` reserves as a side effect, so the sixth distinct locale in a
process throws `Code=11, 5 maximum`. An availability check is not free, and any seam built for testing
reservations has to wrap this call too — a reserve/release-only protocol leaves the primary exhaustion
route untestable.

**Installed-state depends on `attributeOptions`.** `fr-FR` reads *installed* with `[]` and *missing*
with the confidence + time-range options this app actually requests. Only a module built with the real
options can answer "is this installed"; a cheap probe will tell you yes and then the import fails.

## A second installed copy is an old build writing the user's history (2026-11-26)

`build-app.sh install` has only ever written `~/Applications/Edict.app`. A second copy sat in
`/Applications`, build 202608281430, which the script never put there, under the same bundle id.
Hours after a fresh install to `~/Applications`, the copy found running was that one: a build from
28 August, started at 20:24:50, which saved a dictation into `history.json` at 20:26:12.

**It lost nothing, and that was measured rather than assumed.** `writeAtomically` copies the
outgoing file to `history.json.bak` before every replace, so the `.bak` on disk was the store exactly
as it stood before that save. The two were compared by entry id, key set and value, printing counts
and key names only: 92 entries before, 93 after, the 92 identical in every key, the one addition
the dictation itself. That is luck in the data, not a property of the format. `load()` keeps only
the keys `Transcript` declares and `save()` re-encodes the whole array, and the working tree
declares `editCheck` where the August build does not; no entry carried one yet.

**The working tree's stores, then the rebuilt bundle, against the same files** — 5466d75 plus the
uncommitted change, 93 history entries, 11 dictionary entries. The first three rows are a scratch
executable linking the working tree's `EdictKit` (debug) and pointed at copies; the last two are the
installed release bundle.

| Run | Result |
|---|---|
| `HistoryStore.load()` | 93 entries, nothing recovered, nothing quarantined, no file written |
| `DictionaryStore.load()` | 11 entries (10 terms, 1 correction), no file written |
| `save()` on both | `history.json` and `dictionary.json` byte-identical to what was read; each `.bak` is the file as it stood before the save |
| Installed bundle on a copy, `open -g --env EDICT_SUPPORT_DIR=<dir>`, left 9 s | the copy's three files byte-identical; the real directory untouched; no `com.edict.app` default added, removed or changed |
| Installed bundle on the real directory, first 8 s | the three files byte-identical; no error or fault line from `com.edict.app` |

**The grants followed the bundle.** Both copies had the designated requirement
`identifier "com.edict.app" and certificate root = H"a3fc94d5…"`. With the `/Applications` copy
deleted, the rebuilt `~/Applications` copy logged `hotkey monitor live … trigger=live` and
`refine trigger tap installed (keyDown only, consuming)` within a second of launch. The first is
logged only past `PermissionProbe.inputMonitoringGranted`; the second is the tap whose failure path
reads "Accessibility is not granted".

> After `install`, list the copies — `mdfind 'kMDItemCFBundleIdentifier == "com.edict.app"'` — and
> check which one is running: `pgrep -lf '/Edict\.app/Contents/MacOS/Edict'`. `build/Edict.app` is
> always in that list, and after an `install` run it is the same build as the installed one.
>
> To exercise the installed bundle with its real grants and none of the real data, start it with
> `open -g --env EDICT_SUPPORT_DIR=<dir> ~/Applications/Edict.app`. `ps eww -p <pid>` shows whether
> the variable arrived, and the `support directory overridden` line in the log shows it was read.

**Two shell traps met on the way.** In zsh `log` is a builtin, so `log show … 2>/dev/null` prints
nothing and reads as an app that logged nothing: call `/usr/bin/log`. And `${PIPESTATUS[0]}` is
bash; zsh's is `$pipestatus[1]`, so a status check written the bash way printed an empty string
after a build that had succeeded.

### Not verified

- A dictation with the rebuilt bundle. No key was pressed and nothing was spoken.
- Whether any prompt appeared on screen. The run could not see the display; it saw only that both
  taps came up.
- What a build without `editCheck` does to an entry that carries one. Reasoned from `save()`, not
  run: expect the key to be dropped from every entry that build rewrites.
- Whether "Open at login" was registered against the deleted path. `SMAppService.mainApp.status`
  can only be read from inside the app.

## Redo in the other language, and the both-language reading (2026-11-28)

Measured with `EDICT_SPEECH_TESTS=1 swift test --filter MixedDictationEngine` on an M5 Pro, macOS 27.
The audio is synthetic: `say` with the voices Samantha (en-US) and Damayanti (id-ID), converted to
16 kHz Int16 mono and fed through `UtteranceAudio` exactly as a dictation's samples are kept. No
microphone and no human voice were used.

| Case | Result |
|---|---|
| An Indonesian sentence read as en-US (the mistake the redo exists to fix) | garbage; 12 of 12 words low-confidence |
| The same samples redone in id-ID | correct; 0 of 15 low-confidence; 0.338 s |
| 11.98 s of Indonesian then English, both-language reading | id-ID and en-US chosen in 3 sections; 0 of 23 low-confidence; 2.68 s |

What the both-language reading costs, seen in the same run: a word at a section boundary was cut
("Budi," came back as "bud"), and nothing puts punctuation between sections. This is why
`mixedLanguageDictation` is off by default and only replaces the ordinary transcript when it found
two languages.

Engine traps found while writing these tests:

- `AnalyzerInput(buffer:)` traps (SIGTRAP in `AnalyzerInput.data(from:)`) when handed a Float32
  buffer. `UtteranceAudio.append(buffer:)` checks the format before anything builds an input.
- An `AudioFileImporter` used as an unnamed temporary is released after `start()`, and its stream
  never finishes: the test hung for ten minutes. Bind it to a name and keep it alive.
- A fresh `AVAudioPCMBuffer` is not zeroed. A "silence" buffer has to be written with zeros.

### Not verified

- The ⌃⌥L chord was never pressed, and a redo has not replaced text in another app.
- Neither feature has heard a real voice or a real microphone.

## Meeting recording (2026-11-30)

Built for recording online calls: the user's microphone and the call app's sound as two tracks,
each transcribed live, with pointers and a running summary written on-device. Everything in this
section was measured with synthetic speech or by reading system state. Real calls came later: see
"Echo — the microphone hearing the call" and "Meeting notes by topic".

### Who is using audio, per process

`kAudioHardwarePropertyProcessObjectList` on the system object, then per process
`kAudioProcessPropertyPID`, `…BundleID`, `…IsRunningInput`, `…IsRunningOutput`, needs **no
permission**. On this Mac it listed 46 process objects; a read takes 48–65 ms the first time in a
process and ~18 ms after, ~11 ms when `kAudioProcessPropertyIsRunning` is checked first to skip idle
objects (that property agreed with "input or output running" on 46 of 46, measured once). Detection
polls this every 2 s.

At the moment of one probe, WhatsApp showed input **and** output running. Whether a call was in
progress is unknown, so the rule that WhatsApp must hold both for 10 s (to ignore voice notes) is
backed by a guess that it does not keep both open between calls; a stream held over 2 hours is
treated as stuck. Check this against a real WhatsApp idle period.

### Two meeting tracks plus a dictation, at once

M5 Pro, macOS 27.3, `say` voices Samantha (en-US) and Damayanti (id-ID) at 175 wpm, fed at 4x
realtime through `MeetingTrack` and `SpeechEngine`:

| | en-US (`SpeechTranscriber`) | id-ID (`DictationTranscriber`) |
|---|---|---|
| word error: me / others / dictation | 10.8 % / 7.6 % / 0 % | 5.9 % / 7.5 % / 3.8 % |
| dictation latency while both tracks ran | 0.045 s | 0.025 s |
| finalising both tracks | 0.15 s | 0.22 s |

One analyzer over ~10 minutes, fed at 10x: en-US 603 s gave 118 lines (10–15 a minute), word error
6.7 % in the first two minutes and 7.7 % in the last two, mean lag 3.0 s; id-ID 607 s gave 38 lines
(3–5 a minute, one per 15–20 s of speech), 5.0 % → 3.8 %, lag 2.3 s. Finalising took 0.05 s. Edict's
process stayed at 12–16 MB; the `localspeechrecognition` service sat at 66–406 MB. At realtime pace a
line appears 1.45 s (en-US, max 2.9 s) and 2.0 s (id-ID) after its last word.

Traps: a final result's range can start inside pause silence, so line times come from the words'
own time ranges (snapped 0.3 s to a resume point); pacing a test with a continuous clock dumps the
whole stream at once after the Mac sleeps — use `SuspendingClock`.

### Pointers and the running summary, on-device

`MeetingNotesWriter`, greedy, a fresh session per call, `EDICT_MODEL_TESTS=1` on synthetic English and
Indonesian meetings: a card took 0.7–3.4 s, a summary update 1.3–2.4 s (the slow end with other
builds running); cancellation released the caller in 0.20 s. Small talk gave an empty card in both
languages. Checks that fired on every run: an owner "You"/"Saya" removed; the model copying "already
noted" items back out (3 dropped); re-sending a covered stretch (6 of 6 dropped). Two prompt findings:
the card schema puts a small-talk flag, then decisions, actions, points — with points first the model
copied the opening greetings and never reached the decision; and "past tense" in the summary
instruction turned to-dos into finished events ("The revised quote was sent"), so it was removed.
Still weak: a name said in the meeting is sometimes avoided ("a specific person"), summaries can
repeat a figure, an action is sometimes dropped.

Superseded on 2026-12-02 by "Meeting notes by topic": the rolling summary and its update call are
gone, and so is the "already noted" list in the card prompt, which that section measured as the
cause of empty cards. The schema-order and past-tense findings still hold.

### Not verified

- The process tap has never run: whether a denied "System Audio Recording Only" permission fails the
  tap or records silence, and whether the codes mapped to "not permitted" are the right ones.
- The meeting microphone has never run, nor two `AVAudioEngine`s on one input (dictation during a
  meeting).
- Detection against a real Zoom, Teams, Webex, WhatsApp or browser call; the Accessibility reads of a
  browser tab address and Zoom window titles. Chromium browsers are asked for their page tree with
  `AXManualAccessibility` while they use the microphone, and a Meet tab is also recognised by its
  "Meet – abc-defg-hij" window title; neither has been seen to work.
- Echo: on speakers the microphone track hears the others too. Voice processing exists as an
  option in `MeetingRecorder` and is off; unmeasured. The live transcript is now filtered by text
  instead — see "Echo — the microphone hearing the call".
- An import in another language during a meeting could release the meeting's locale reservation
  (`SpeechEngine` keeps a budget); pinning it is not done.

### Not recording the user while they are muted in the call

Edict hears the microphone through its own audio engine, so muting in Zoom does nothing to Edict's
copy. The meeting's microphone track therefore follows the call app's mute state, read every 0.5 s:

1. **The app is not taking microphone input at all** (Core Audio's per-process list) → muted.
2. Otherwise **its mute control's label** through Accessibility — "Unmute…" / "Turn on microphone"
   / "Bunyikan" on screen means muted (`CallMuteLabel`, unit-tested on 34 labels). The control is
   found by a bounded search (2,500 elements, 0.15 s) of the app's windows, and Zoom's Meeting menu,
   then re-read directly on later polls.
3. **Unreadable → not recorded**, with a sentence on the board and a RECORD ME key for that meeting.
   The board's MUTE ME key overrides everything.

Because the state arrives up to a poll late, the microphone's audio waits in a 1.0 s holding buffer
(`MicHoldingBuffer`) before it reaches the transcriber or `me.m4a`; closing the gate discards what is
held. Cost: the user's own lines appear about a second later than the others'. A muted stretch is
silence in `me.m4a`.

**Not verified:** none of the apps' controls has been read in a real call. The labels are the
documented and commonly seen ones, not ones read off this Mac; an app whose control carries another
label (or none) lands in "unsure", which records nothing of the user until RECORD ME.


### Call audio at half speed (2026-12-01)

A real 9 min 14 s Teams meeting produced an `others.m4a` of 18 min 28 s — exactly twice as long —
and the other people's lines came out garbled. Measured with
`CallTapRateProbeTests` (`EDICT_CALL_TAP_TESTS=1`): `kAudioTapPropertyFormat` reported **48 kHz**, while
the aggregate device the tap runs in — clocked by the default output, the MacBook Pro speakers — ran
at **96 kHz**. The IOProc delivers frames at the aggregate's rate, and they were labelled with the
tap's, so every second of call audio was stored and transcribed as two.

- **Fix:** buffers carry the aggregate's `kAudioDevicePropertyNominalSampleRate` in the tap's
  layout (`CallAudioTap.deliveredFormat`).
- **Backstop:** `CallAudioTap.RateWatch` counts frames per second of host time over 2 s windows; a
  rate more than 10 % from the label is snapped to the nearest standard rate and used from then on,
  logged at `error`. This also follows an output device changing rate mid-call.
- The `call tap started` line is now `notice`, so the rate survives in the system log; at `info` it
  was not kept, which is why the meeting's own log could not show it.
- The test process delivered **no buffers** (it lacks System Audio Recording), so the delivered rate
  itself was not measured here — only the two properties that disagree. The fix has not yet been
  through a real call.

Two smaller faults from the same meeting: a late-finalized line of the user's (07:26) was appended
after a line from 08:31 — lines are now inserted by start time (`MeetingLine.insert`); and `me.m4a`
was 7 min 32 s because a track that ends muted was never padded — tracks are now padded to the
meeting's end at stop. The meeting's call audio was recovered at the right speed with
`asetrate=32000,aresample=16000` (553.98 s).


### Microphone silenced by a WhatsApp call (2026-12-01)

A 16 min 36 s meeting started by hand 7 s into a WhatsApp call produced a `me.m4a` that is digital
silence (below −90 dB) from 0 to 899 s; the whole track averages −61 dB, peaking at −15 dB only after
the call ended. The system log shows WhatsApp opening the built-in microphone with Apple's voice
processing at the call's start and releasing it at its end, one second before real audio reached
Edict. Edict's own engine (voice processing off) kept receiving buffers throughout — every sample
zero. No permission error, no Bluetooth device. Follow-the-mute did not apply: a meeting started by
hand is "other".

- **Watch:** `MicSilenceWatch` takes each tap buffer's peak; 10 s with nothing above 1e-5 (≈ −100 dBFS)
  reopens the microphone, at most every 30 s, and the board shows why. Every second reopening flips
  voice processing, the mode WhatsApp held the device in.
- **Not verified:** whether a reopened engine — with or without voice processing — gets real audio
  while WhatsApp still holds the microphone. Needs a live WhatsApp call. If neither does, the warning
  at least says the user's side is missing, during the call rather than after it.

**Corrected on 2026-12-03** by "The microphone during a call that uses voice processing". The
buffers were not zero: "every sample zero" was read off `me.m4a`, which is what the converter wrote.
The microphone was delivering three quiet channels, the converter turned them into silence, and
this watch — measuring the raw buffer — saw sound and never reopened anything, on any of three calls.

### The after-call Whisper pass "gave no reason" (2026-12-01)

The same meeting's accurate pass failed with "it gave no reason". Reproduced by running
`transcribe-meeting` as Edict does: both models and speaker detection finished, then the tool's
Python crashed writing `transcript.json` (a loop variable shadowed the parsed arguments). An
uncaught Python exception never prints `[transcribe-meeting] error:`, the only line
`MeetingTool.failureMessage` read. The tool is fixed and now prints that line for any crash; Edict
now falls back to the crash's last line and the exit code, skipping the tool's own progress lines,
which can name the file.

## Fillers — which engine emits them (2026-12-01)

Counted on this user's own stores, printing counts only. A filler is one of `uh um umm uhm er erm
hmm hm mm` as a whole word.

| Text | Engine | Words | Fillers |
|---|---|---|---|
| 103 live dictations (75 en-US, 28 id-ID) | `DictationTranscriber` | 2,690 | 0 |
| 2 file imports | `DictationTranscriber` | 3,218 | 0 |
| 1 file import | `SpeechTranscriber` | 2,986 | 107 |
| 4 meetings, 1,497 lines, all en-US | `SpeechTranscriber` | 18,364 | 582 removed by `FillerFilter` |

So the dictation engine already leaves hesitation out and the transcription engine does not, which
is why `FillerFilter` runs on meeting lines and imported files and never on a dictation. Over the
four meetings it changed 374 lines and emptied 25 that were nothing else; of what it left behind,
none had a doubled space, a space before a mark or a sentence that lost its capital
(`EDICT_FILLER_CORPUS=<meetings folder> swift test --filter FillerCorpus`). "Uh" was 483 of the
total. "Like" (324), "you know" (34), "I mean" (33) and "oh" (33) were also counted and are left
in: they are words that are sometimes fillers, and a rule cannot tell which.

### Not verified

- Indonesian. Every meeting on this Mac was transcribed as en-US, so the Indonesian list
  (`em emm hmm mm`) is reasoned, not counted. `SpokenPunctuationProbeTests` shows the id-ID
  dictation model keeping "eh" and "anu" from a synthetic voice, which is why both stay.
- Nobody has read a filtered meeting against its recording.

## Spoken punctuation — what the engine does by itself (2026-12-01)

`EDICT_SPEECH_TESTS=1 swift test --filter SpokenPunctuationProbe`, M5 Pro, macOS 27. Synthetic
voices (`say`, Samantha for en-US and Damayanti for id-ID) through `DictationTranscriber`. No human
voice.

**The engine converts these with no help**, in both languages: comma / koma, period / titik,
question mark / tanda tanya, exclamation mark / tanda seru, new line / baris baru, new paragraph /
paragraf baru (mid-utterance), open and close parenthesis / buka and tutup kurung, dash / tanda
hubung, ellipsis / titik titik titik, slash / garis miring. English also: colon, semicolon, open and
close quote, hashtag, underscore, asterisk, plus and equals sign, percent, and "all caps".

**It leaves these as words**: id-ID "buka kutip", "tutup kutip", "tanda kutip", "tanda bintang",
"ganti baris", "ganti paragraf"; en-US "bullet point", "tab key", "smiley face", "press return".

**It mangles these**: id-ID "titik koma" came back `titik,` and once `.,`; "titik dua" between
numbers came back as digits ("lima titik dua sepuluh" gave `5210`, "jam lima titik dua tiga puluh"
gave `5: 30`); "tanda pagar" lost a word. en-US "at sign" and "dot dot dot" were misheard outright.

**A mark's name cannot be said as a word.** "Type the word comma here" gave `Type the word, here`.
With "literal" in front the engine still writes the mark, attached to that word: `literal,`
`literal!` `literal.\n`, and id-ID `literal,` `literal.` `literal\n` `harfiah,`. Twice it left the
name as words ("literal period", and "literal comma" misheard as "literal comment").

What Edict builds on that (`SpokenMarks`): the Indonesian quote commands, on by default, and a
"literal" escape that turns `literal,` back into "comma", off by default because a clause that
really ends in the word "literal" is rewritten too. No table of Edict's own for the marks the
engine already writes: it would write each one twice.

### Not verified

- A human voice, for any row above. A synthetic voice says a command word clearly and evenly.
- Whether the engine attaches the mark to "literal" as consistently for a person as it did here.
- Neither switch has been used in a real dictation.

## Echo — the microphone hearing the call (2026-12-02)

A live Teams call, the Mac's built-in speakers as output and its built-in microphone as input, no
headphones. Every line of the others appeared twice in the live transcript: once from the call's
own sound ("Them") and once from the microphone ("You").

Measured on a copy of that meeting's `meeting.json` while it was still recording, with
`EDICT_ECHO_MEETING=<file> swift test --filter MeetingEchoCorpus`, which prints counts only:

- 47 call lines, 43 microphone lines.
- 41 microphone lines had 0.67–1.00 of their words, in order, in the call lines spoken at the same
  time. One was a lone full stop. One was covered 0.00.
- 485 words in the 41 echoed lines, 4 in the one that was not.
- The microphone line started a median 0.1 s before the call line it repeated (Python over the same
  file, 17 matched pairs at an earlier moment of the call; the largest gap, 5.6 s, was one
  microphone line running two call lines together).

`MeetingEcho` drops a microphone line when 0.6 of its words are in the call lines overlapping it
(1.0 s of slack after it, 0.5 s before), in both arrival orders, and hides the still-forming
microphone text on the same test.

### Not verified

- The "kept" side rests on one line: the user hardly spoke on that call, so how often the guard
  drops something the user really said is not measured. A reply repeating the other person's words
  after they stop is kept by construction (unit test), not by measurement.
- Talking over the others: the microphone line is then a mix and is kept or dropped whole.
- The guard in the running app. It was written during that call and could not be installed while
  the call was being recorded.
- Other languages, headphones (expected: nothing matches, nothing dropped), and the hand-started
  "all system audio" recording.
- The recording itself is unchanged: `me.m4a` still contains the others, so the after-call Whisper
  pass hears them on both tracks. Apple's echo canceller remains off and unmeasured.

## Meeting notes by topic (2026-12-02)

The first real call, a 117-minute Teams meeting, showed what the notes of 2026-11-30 were worth.
Counted on a private copy of its `meeting.json` (`EDICT_NOTES_MEETING=<file> swift test --filter
MeetingOutlineCorpus`, which prints counts only): 56 cards, 36 with notes, holding 53 points,
22 decisions and 34 to-dos. The "final summary" was the last rolling recap, 99 words. The board
listed every card's decisions and to-dos end to end, so most of the column was the rules of the
programme being explained, each written as something to do, and nothing said what the meeting had
been about.

### What other note takers put in their notes

Read on their own pages, 2026-12-02. All of them lead with a short overview, give the body **by
topic** under headings with a few points each, and keep next steps apart, short and with a name:

- Zoom AI Companion: a quick recap, a summary by topic, next steps.
  <https://library.zoom.com/zoom-workplace/artificial-intelligence/artificial-intelligence-bluepaper/ai-companion/ai-companion-features/zoom-meetings>
- Microsoft Teams recap: AI notes grouped by topic, then follow-up tasks.
  <https://support.microsoft.com/en-US/Microsoft-365-Copilot/how-video-recap-in-microsoft-365-copilot-works>
- Fathom: takeaways, topics, next steps. <https://www.fathom.ai/vs/otter>,
  <https://zapier.com/blog/fathom-vs-fireflies.md>
- Fireflies: an overview, chapters with times, action items tied to the person who took them on.
  <https://fireflies.ai/blog/ai-action-items>
- Granola: sections from a template, a sentence of context first, action items last, each traceable
  to where it was said. <https://www.granola.ai/blog/meeting-note-templates-by-type>,
  <https://docs.granola.ai/help-center/taking-notes/customise-notes-with-templates>,
  <https://www.granola.ai/blog/meeting-action-items-ai-extraction>

### What was built, and what each step measured

Three steps. A **card** reads a stretch of transcript. A **topic** reads the cards of one subject
and gives a title and at most five points. The **overview** reads the topics and gives two or three
sentences. While the meeting runs, each new card joins the open topic or opens a new one, the topic
is rewritten from all its cards and the overview from the topics. At Stop the topics are cut again
over the whole meeting; after the Whisper pass the transcript is re-read in 400-word stretches and
the notes are written once more. All on-device, greedy, a fresh session per call; M5 Pro, macOS 27.3,
`EDICT_MODEL_TESTS=1`.

**Where a topic ends is decided in code** (`MeetingOutline`), by how many telling words two
neighbouring stretches share. On the real call the likeness of neighbours was min 0.00, quartiles
0.20 / 0.29 / 0.35, max 0.48, at a median 649 words a card. A fixed threshold of 0.12, chosen on the
synthetic fixture, never fired there. The rule is now relative: a card opens a topic when it is less
than 0.7 of the meeting's own median like the card before it (never before 2 cards, always by 6).
That gave 8 topics of 6, 5, 6, 6, 2, 6, 3 and 2 cards on the live record; the closing cut, which
chooses every boundary at once for one topic per 12 minutes and at most 8, gave 3, 8, 6, 4, 4, 7, 2
and 2. Nobody has compared either with where a person would put the headings.

**Repeats** (`MeetingOutline.same`, 0.75 of the shorter item's telling words) merged the live
record's 22 decisions to 20 and its 34 to-dos to 29. Repetition was not the problem; what counted as
a to-do was.

**A task is listed only where the sentence takes it on; a decision only where one agrees to it**
(`MeetingNotesCheck.taken`, `isAgreed`). The model is asked for both lists, and every item is then
checked against the sentences it came from: "I'll", "can you", a named person "will", "action item",
or a weaker "we'll / please / send us" that also carries a time ("by Friday", "this week", "besok").
What fails is moved to the points. Measured on a synthetic 48-minute briefing built to be the hard
case (`MeetingBriefingFixture`: nearly everything said is a rule, three things are real tasks):
without the check 12 "decisions" and 8 "tasks", 6 of them rules; with it 0 decisions and 3 tasks on
one run, 2 on the next, where the model had not noted the third at all.

Three things were tried on the model first and removed:

- **Asking it which candidates are real tasks, by number.** On the briefing it kept 1 of the 3 real
  ones and 2 rules. A ~3B model does not make this judgement; a cue in the sentence does.
- **A free-text overview.** It came back as a document with its own headings ("Meeting Notes – …",
  "Action Items"). The overview is now `@Generable` sentences, at most three.
- **The "already noted, do not repeat" list in the card prompt.** With it the model copied the list
  back, the check dropped the copies, and the card ended empty. On the real call's after-call
  transcript (195 turns, 15,668 words, one turn of 1,266; 47 stretches): with the list, 32 of 47
  stretches gave notes, 79 points, 241 repeats dropped. Without it, 47 of 47, 223 points, 6 repeats
  dropped. Repeats are now caught afterwards, in code.

The same transcript end to end, three states of the task rule (one run each):

| | points | decided | after the meeting | cards | topics + overview |
|---|---|---|---|---|---|
| "already noted" list, no cue rule | 79 | 0 | 6 | 192 s | 23 s |
| no list, one broad cue | 223 | 9 | 39 | 181 s | 28 s |
| no list, strong cues and weak cue + time | 231 | 3 | 18 (13 own, 5 named) | 224 s | 25 s |
| the same, owner kept only from the sentence that took the task on | 232 | 3 | 17 (2 with an owner) | 249 s | 25 s |

The last row is the code as committed; a Whisper pass for another meeting was running on the Mac
for part of it, so its times are the least clean of the four. In that run every one of the 47
stretches gave notes, the checks moved 75 would-be tasks and 68 would-be decisions to the points,
dropped 13 owners and 6 repeats, and wrote 8 topics of 4–5 points with titles of 4–5 words and an
overview of 72 words. 0 of 68 written items carried a figure the transcript does not hold (0 of 70
in the row above, 0 of 48 in the first).

Timings on the briefing (8 cards): a card 2.6–3.3 s, a topic 1.5–2.2 s, an overview about 1.5 s;
the whole build-up 43–49 s, the slowest single step (card, topic and overview together) 7.6–9.3 s
against a two-minute cadence; the closing pass 1.5–1.9 s.

Traps: a static `Regex` is not `Sendable`, so the cues are `NSRegularExpression`. A long after-call
turn has to be cut at sentence ends before it is cut into stretches — one 1,266-word turn is three
stretches by itself. Indonesian word forms ("kirim" and "dikirim", "kontrak" and "kontraknya") need
the fuzzy match in `MeetingOutline.sameWord`, or a task never finds the sentence it came from; a
form that changes the root's first letter ("mengirim") still does not match. The sentence *before* a
task must not lend it an "I will": only the sentence itself and a short reply after it count.

### Not verified

- **Nobody has read the notes written for the two-hour call.** Everything about it above is a
  count. Whether the topics are the important ones, and whether the titles say so, is the user's to
  judge. A nine-minute call was read the next day: see "A short call, read" below.
- Topic boundaries against a person's judgement, on any meeting.
- A real task said impersonally ("Then send us a revised quote", no time) is demoted to a point. So
  the "after the meeting" list errs towards missing a task rather than inventing one.
- Tasks the user took on are not marked as the user's own. (Since 2026-12-03 they are, where the
  tracks can be believed: "Minutes: the layout, and whose an action item is".)
- The model still writes around names at times ("a specific person"), and the closed overview once
  presented a rule as a task; the overview is checked for figures, not for that.
- The live build-up, the closing pass at Stop, the rewrite after the Whisper pass and the "Rewrite
  notes" key in the running app. The board was rendered from fixtures, not seen on a call.
- Languages other than English and Indonesian: the cues and the filler-word list cover those two.
- A meeting with no after-call transcript and an echo-doubled live one (the real call's live record
  held 2,715 lines and 34,115 words against 15,668 after the call): notes written from it at Stop
  read every sentence twice.

### A short call, read (2026-12-03)

The first notes anyone read. A 9-minute WhatsApp call with a client, of which only the client's
side was recorded (next section): 31 after-call turns, 458 words, one voice. The user asked for it
to be checked, so the notes were read, on a private copy, never stored in the repository.

As committed the day before, the notes were thin: 2 stretches of 400 words, so 2 cards; one topic
(one per twelve minutes) of 4 points; no decision and no task. The cards had held 10 points. The two
real follow-ups — the client asking to be told a price, and saying they would settle something
internally and call back — were both demoted: "please just let me know how much …" carried no day,
and "I will check that" was three sentences from what it referred to.

Changed, each measured on that call:

- **Key points instead of a paragraph.** The overview is now up to five one-sentence bullets, most
  important first, chosen from every point of every topic (`MeetingNotes.overview`, one to a line;
  `highlights` reads them, and reads an older prose overview as its sentences). Asked for by the
  user; it is also how the note takers above open theirs. A point with an unsupported figure or a
  repeat is dropped on its own instead of failing the whole overview.
- **Short meetings get more topics**: one per four minutes up to three, where the twelve-minute rule
  gave one. **Short transcripts get finer stretches**: 150 words at the least, aiming for six
  stretches, where 400 gave two.
- **Asking to be told, and offering to come back, are follow-ups without a day**: "let me know",
  "kabari", "I can contact you", "get back to you", "come back to you". "Let me know if you have
  questions" is not.
- **A closing stretch under a third of the size joins the one before.** Alone, the goodbye became a
  card and a topic, and the model, with nothing to go on, wrote "Will confirm the language
  requirement" — from the word "Language" in its own prompt.
- **"Check that" is not a task.** Three words or fewer ending in a bare pronoun is dropped.

After: 3 stretches, 3 cards holding 16 points; 3 topics of 5, 2 and 4 points with titles of 2 to 5
words; 5 key points (52 words); 0 decided; 2 after the meeting; 0 of 17 written items with a figure
the transcript does not hold; 9 s for the cards and 5 s for the notes. Read: the three topics are the
call's three subjects, and the two follow-ups are the two real ones, worded loosely. Still wrong:
"pay as you go" became "for initial payment", and a mishearing of the transcript ("house of
dedicated service") went straight into a key point. With one side of the conversation missing, a
figure the client repeated back reads as something they "confirmed".

The two-hour call again with all of this, one run, counts only: 47 of 47 stretches noted, 230
points, 8 topics, 3 decided, 19 after the meeting (17 before the new cues; 2 with an owner), 5 key
points in 62 words, 0 of 70 written items with an unsupported figure; 160 s for the cards and 22 s
for the notes. On the synthetic briefing the key points were five true statements of the programme
and its two noted tasks; the build-up of 8 cards took 38.7 s, its slowest step 5.3 s.

### Minutes: the layout, and whose an action item is (2026-12-03)

The user asked what minutes normally hold, and for the notes to hold that: a bullet summary,
decisions and action items, each defined once so they are written the same way every time. The
definitions are in `skills/meeting-minutes/SKILL.md`, with what was read for them in `SOURCES.md`
beside it: six sources on formal minute taking, the notes sections of seven products, and two
accounts of where generated notes go wrong. The notes are now laid out in that order — Summary,
Decisions, Action items, Discussed — on the board, in the read-out and in the Markdown file, and
an action item carries its owner and its date.

**Whose it is.** An action item already had a named owner when a name was said, which was rare: 2
of 19 on the two-hour call. Now the speaker of "I'll …" is recorded as having taken it on and the
speaker of "can you …?" as having asked, from the track the sentence was on. Who was *asked* is
not written, because on a call of three the words do not say.

The first run showed why the track cannot simply be believed. On the two-hour call 14 of the 19
action items came back as taken on by the user. Read, they were the presenter's promises. That
call was recorded on the speakers before the echo filter existed: its microphone track holds
16,749 words against the call's 17,366, and the after-call pass had given all five voices to the
user. So two tests now stand in front of any "You" or "Them":

- `MeetingRecord.sidesKnown`: the call was heard, and at most 0.2 of the microphone's lines are
  echo of it by `MeetingEcho`'s own rule.
- `MeetingRecord.accurateSidesKnown`: the same, and the user's share of the words after the call
  is within 0.25 of what it was live.

Both thresholds are guesses set against that one recording. With them the two-hour call reports
its sides as not known, live and after the call, and 17 of its 19 action items say "Owner not
named". The nine-minute call, where only the other side was recorded, reports them as known: one
action item is shown as theirs and one as asked for by them.

**When it is due.** `MeetingDue` reads the time out of the sentence that took the task on and
turns a weekday, "tomorrow" or "besok" into a date against the meeting's own. The model is not
asked. Neither real call had a task with a time said, so this rests on unit tests: 10 sentences
for finding it, 16 phrases for the date.

**A summary bullet that is a command.** On the nine-minute call all five bullets opened with a
verb of command, so the summary read as a to-do list. Six ways of getting the model to state
them instead, each run once on that call's cards:

| What was changed | What came back |
|---|---|
| Retry: "… beginning with who or what it is about" | Five bullets beginning "Who asked to …", "Who offered to …" |
| Retry: "… in the passive voice, the way minutes are written" | "The … to be requested.", five times over |
| Retry: "State each point as a full sentence that says what was said or settled" | 4 of 5 still commands |
| Retry: "… written in the past tense except for tasks" | 4 of 5 still commands |
| Retry: "Rewrite each point as a complete sentence with a subject and a verb" | "The team must …": a subject and a duty nobody stated |
| Decisions guide: "… each as a full sentence saying what was agreed" | "It is agreed to …" for things nobody agreed, which then reached the summary as "Agreement to …" |

None was kept. What is kept is in code, after the model has answered
(`MeetingNotesCheck.labelled`): a bullet that is a command and matches an action item opens with
"To do:", any other command with "Discussed:". A card marks a demoted decision or task the same
way. The topic writer was measured dropping that mark and restoring the command, so a topic's
points have it stripped: they sit under the heading "Discussed" as it is.

`isInstruction` is a list of command verbs for English and one for Indonesian, with `NLTagger` to tell
"Review the contract" from "Review meetings move to Friday". Probed on 23 sentences written for
it: 22 right, and "Move out migration needs time" taken for a command. A wrong yes costs a
statement the word "Discussed:" in front; nothing is dropped on its say-so.

Counts after all of it, one run each:

| | Nine-minute call | Two-hour call |
|---|---|---|
| Sides known, live / after the call | yes / yes | no / no |
| Action items | 2 | 19 |
| … with a named owner | 0 | 2 |
| … taken on by a speaker / asked for | 1 / 1 | 0 / 0 |
| … "Owner not named" | 0 | 17 |
| … with a date | 0 | 0 |
| Decisions | 0 | 3 |
| Summary bullets | 5 | 5 |
| … marked "To do:" or "Discussed:" | 3 | 1 |
| … still commands, unmarked | 0 | 0 |
| Written items with a figure the transcript lacks | 0 of 18 | 0 of 70 |
| Cards, then notes | 8 s, 5 s | 180 s, 24 s |

The model suite (`EDICT_MODEL_TESTS=1`, 10 tests) passed with these changes; the synthetic
briefing's first key point is one of its two tasks and now reads "To do: …".

Not verified:

- **"You" on a real action item.** Neither recording could show it: one has only the other side,
  the other is refused by the echo test. A recording with both sides clean has not been made
  since. Unit tests cover the rule.
- **A colleague beside the user**, speaking into the same microphone, would be "You".
- **The two thresholds** against any recording but the one they were set on.
- **A due date on a real task**, and a sentence that names a day for another reason ("what we
  discussed on Monday") lending it to the task.
- **The topic writer changing a meaning.** On the nine-minute call a card's "… requested" came
  out of its topic as "… confirmed". Figures are checked between the steps; verbs are not.
- **A decision's reason** is in the standard and not written by Edict. Open questions are, since
  later the same day: the next section.
- The board was rendered from fixtures; the read-out and the Markdown file were checked in tests.
  None was seen in the running app.

### Open questions, and a task's owner when the tracks cannot be believed (2026-12-03)

The standard has an Open questions section and the notes did not. Two ways of filling it were
measured on the same two private recordings as above (a nine-minute call with only the other side
recorded, and a two-hour briefing), one run each, after-call transcript, the on-device model.

**Asking the model.** A fifth list on the card, declared last so the other four are generated
before it: "Questions someone asked that nobody answered, each written as a question", at most
three. Its answers were then checked in code: kept when the sentence behind the item held words
of not knowing, or ended in a question mark and the next sentence did not open with a settling
word ("yes", "no", "correct", "sudah"…); the question-mark evidence was ignored on the one-sided
call, where the answers were never recorded.

| | Nine-minute call | Two-hour call |
|---|---|---|
| Questions the model listed | 8 | 71 |
| … kept by the check | 0 | 33 |
| Points on the cards, without → with the list | 16 → 17 | 230 → 240 |
| Decisions, without → with | 0 → 0 | 3 → 6 |
| Tasks, without → with | 2 → 2 | 19 → 20 |
| Cards written in, without → with | not compared | 179 s → 283 s |

The 33 were read. Most were not open questions: sound and camera checks, questions the presenter
put to the room and answered, questions answered two or three sentences later. The model fills
the list on nearly every stretch whether or not anything was left open, and a check on the next
sentence cannot tell "answered later" from "never answered". The list also moved the lists beside
it: three more decisions on the long call, not all of them things anybody agreed. On the fixtures
(`EDICT_MODEL_TESTS=1`, 10 tests, all passing) the English card lost a decision to a point and the
Indonesian card kept four items where it had kept six. Removed.

**Looking for it in code.** `MeetingNotesCheck.openQuestions` reads the transcript itself. A first
pattern took any words of not knowing ("not sure", "don't know", "still open", "need to
decide"…): 0 on the short call, 9 on the long one, and none of the 9 was an open question — four
were advice to "you" ("if you are not sure…"), three reported what somebody else does not know,
one was a filler "I don't know" in front of a name, one a trailing "I'm not sure" about nothing
that had been asked. The rule kept is narrower: first person only, not inside an "if", and either
saying what is not known ("… whether", "… how much") or replying to a question, which is then
what is listed; or a thing said to be "still to be decided" / "belum diputuskan". Not when the
same sentence or a short reply takes on finding out, which makes it an action item.

| | Nine-minute call | Two-hour call |
|---|---|---|
| Open questions, first pattern | 0 | 9 (0 real) |
| Open questions, rule kept | 0 | 0 |
| Points / decisions / tasks on the cards | 16 / 0 / 2 | 230 / 3 / 19 |
| Cards, then notes | 7 s, 5 s | 179 s, 21 s |
| Written items with a figure the transcript lacks | 0 of 18 | 0 of 71 |

The model's lists are where they were before the fifth list, since the model is asked nothing
new. The offline suite (1,340 tests) and the model suite (10 tests) pass.

**A task's owner by voice.** On the two-hour call the sides are not believed (above), and 17 of
19 action items read "Owner not named". The after-call pass had still told five voices apart.
`MeetingAction.Party.side` is now optional: when the sides are not known and the line has a voice,
the task is the voice's — "Speaker B", or the name once the user gives the voice one. On that
call: 2 with a spoken name, 14 taken on by a voice, 1 asked for by a voice, 2 with nobody.

Not verified:

- **A real open question found.** The rule kept nothing on either recording, so its only true
  positives are the unit tests' sentences. Whether either call held an open question it missed
  was not established: nobody has listed them by hand.
- **Recall is low by design.** A question nobody answered, with no "I don't know" after it, is
  never listed, and on a one-sided call an "I'm not sure" on the unrecorded side is never heard.
- **A question answered later by somebody else** ("I'm not sure." — "It's forty.") is listed as
  open when the answer is more than a sentence away. Not seen; not ruled out.
- **Whether a voice is the right person.** The 14 voice-owned tasks were not checked against the
  recording by ear. The speaker model found four voices on the nine-minute call, of which only
  the other side was recorded; how many people that was has not been checked. Edict passes it no
  speaker count.
- The section was rendered from fixtures on the board and checked in tests in the Markdown file.
  It was not seen in the running app.

## The language of a meeting (2026-12-03)

A fifteen-minute call held in Indonesian was recorded on 2026-12-02 with the meeting language at
its default, English. Everything Edict made of it was wrong, and nothing said so: the live
transcript was English-looking nonsense, the summary described things nobody said, and the
after-call pass would have been forced to English as well. Every meeting on this Mac had been
recorded as `en-US`, so every Indonesian one came out this way.

### The same recording, read four ways

Private recording, 15 min 39 s, about 8 minutes of speech by the speaker model's count, two
voices. One run each, M5 Pro, macOS 27.

| Reading | What came out |
|---|---|
| Apple `DictationTranscriber`, en-US, whole file | 175 words, not the conversation |
| Apple `DictationTranscriber`, id-ID, whole file | 885 words, the conversation |
| Whisper large-v3 + large-v2, forced `id` (`transcribe-meeting`) | Indonesian as spoken; readers agree on 208 of 220 lines |
| Whisper large-v3 + large-v2, forced `en` | a fluent English **translation**; readers agree on 59 of 97 lines; "no Indonesian stretches found" |

The recording was fine. The language was the whole fault.

### What cannot tell the two apart

- **`LanguageScorer.verdict` on the two Apple readings**: en-US 1.00 (85 of 176 tokens matched),
  id-ID 0.99 (581 of 883). Margin 0.01, not confident. The score is each language's *share* of
  the evidence in its own text, and nonsense written by the English model is made of English
  words. (`DualPassImporter`'s header reports margins of 0.80–1.00 on a clean fixture; this is a
  real call.)
- **One transcript by itself.** The live English reading of the Indonesian call matched 212 of 422
  tokens (0.50); the live readings of two English calls matched 0.62 and 0.67. By two-minute
  window the Indonesian call ran 0.32–0.64 and the English ones 0.56–0.77. They overlap, so there
  is no check that looks at one reading and says "this is not English".
- **Whisper's text.** Forced to the wrong language it translates, and the translation reads well.

### What can: the count of function words, with interjections left out

`MeetingLanguageWatch` compares how many tokens each reading holds that are function words or
affixes of its own language. A first version counted everything `LanguageScorer` matches:

| First ten minutes of | en-US reading, markers / words | id-ID reading | Ratio |
|---|---|---|---|
| the Indonesian call | 107 / 224 | 442 / 643 | 4.1, but 1.96 at 3.5 min |
| an English call (9 min) | 344 / 543 | 11 / 154 | 31 |
| an English briefing | 873 / 1,467 | 0 / 266 | — |

The English reading of Indonesian speech is a quarter interjections: "yeah" alone was 54 of its
212 matched tokens in the live transcript ("iya" comes out as "yeah"), with "okay", "oh" and "so"
behind it. Words that answer in any language are now left out of both readings' evidence:

| Minute | Indonesian call: en-US v id-ID | English call: en-US v id-ID |
|---|---|---|
| 1.0 | 3 v 11 | 21 v 0 |
| 2.0 | 4 v 28 | 63 v 0 |
| 2.5 | 9 v 44 | 64 v 0 |
| 3.5 | 31 v 90 | 102 v 0 |
| 5.0 | 42 v 157 | 174 v 0 |
| 10.0 | 92 v 389 | 294 v 1 |

After 2.0 minutes the Indonesian call's ratio never fell under 2.9. The thresholds kept: decide
once the stronger reading holds 25 markers, for the reading with 2.5 times the other's. Started
the other way round, in Indonesian, the Indonesian call is kept (46 v 8 at 2.5 minutes); the
English call was run that way only before interjections were left out, and changed at 2 minutes
(2 v 69).
Both real calls open slowly, so "2 minutes" is mostly silence: on synthetic speech 32–42 s is
enough.

### How it ran, for one morning

Replaced the same day by reading both ways for the whole meeting ("A meeting in two languages",
below). What this version measured still stands; what it did no longer happens.

While a meeting opens, each track feeds a second analyzer in the user's other language beside its
own (`MeetingTrack.openAlternate`). The second's finals arrive as `.alternateLine` and are shown
to nobody. When the watch decides, the loser is retired: its analyzer is cancelled, and if it was
the first reading its lines and anything built from them are dropped and the second reading
becomes the transcript from the first second. No pointers are written until then. Undecided after
10 minutes, the meeting keeps the language it started in; a meeting that ends sooner is decided
on 12 markers.

`EDICT_SPEECH_TESTS=1`, `say` voices Samantha and Damayanti, one track at 4× realtime, three
paragraphs before the choice and two after:

| Started in | Spoken | Own reading, markers of words | Other reading | Verdict | Word error after |
|---|---|---|---|---|---|
| en-US | Indonesian | 0 of 49 | 50 of 75 | change | 0.02 |
| en-US | English | 43 of 76 | 1 of 64 | keep | 0.03 |
| id-ID | English | 1 of 61 | 43 of 76 | change | 0.03 |
| id-ID | Indonesian | 50 of 75 | 0 of 49 | keep | 0.02 |

In all four the reading that lost wrote nothing after the choice, and the en-US `SpeechTranscriber`
and the id-ID `DictationTranscriber` reported the same audio format, which one chunker feeding
both depends on. The six tests of `MeetingSpeechTests` and `MeetingLanguageSpeechTests` passed
together.

### After the call

`transcribe-meeting` now counts, per piece, the lines long enough to judge that its two readers
dispute, and says when the language is in doubt (disputed in at least 35% of a piece's judged
lines, over pieces covering half the recording):

| Recording, forced to | Judged lines disputed | Recording in doubted pieces |
|---|---|---|
| Indonesian call, `en` | 52% | 58% |
| Indonesian call, `id` | 9% | 0% |
| English call, `en` | 15% | 0% |
| English briefing (first 10 min), `en` | 2% | 0% |

(The two English rows are the call-side track alone; the Indonesian rows are the mixed file.)

When the tool reports doubt, Edict's after-call pass reads the recording again in the other
language and keeps the reading with the lower disputed share, and the meeting's language becomes
that one. READ IN … on a finished meeting does the same by hand.

### Not verified

- **No live call has run this.** Everything above is files fed through `MeetingTrack` and the
  tool run by hand. Two tracks with two analyzers each, plus a dictation, at realtime on a real
  call: not run, and the processor and memory cost of the second pair was not measured.
- **One Indonesian recording and two English ones** set every threshold here.
- **A call in both languages**, and one that changes language after the choice: see "A meeting in
  two languages", which is what was built for them.
- **The after-call second run** was exercised by running the tool both ways by hand and reading
  its verdict; the controller path that does it was not run end to end. It doubles a long pass.
- **File import** runs the same tool and does not act on its doubt.
- The board's language label and READ IN key were rendered from fixtures, not seen in the
  running app. (The "Language changed" notice is gone: nothing is rewritten wholesale any more.)

## A meeting in two languages (2026-12-03)

The version above chose one language per meeting. A call that moves between Indonesian and
English, which is most of this user's calls with a mixed room, was still read in one: the other
language's stretches came out as nonsense live and as translation after the call.

### The recording it was measured on

No real call that changes language was at hand with the truth known, so one was put together:
eight pieces cut from two private recordings, an English call and the Indonesian one, joined end
to end. 14 min 30 s, one track, changing language seven times, with stretches of 30 s to 3 min:

| 0:00 | 2:00 | 3:30 | 4:00 | 7:00 | 10:00 | 10:30 | 12:30 |
|---|---|---|---|---|---|---|---|
| English | Indonesian | English | Indonesian | English | Indonesian | English | Indonesian |

It is real speech, but every change is a hard cut between two different calls. A real meeting
changes in the middle of a turn, with the same voices on both sides of the change. Not measured.

### What each reading holds, stretch by stretch

Both analyzers over that file (`MeetingTrack`, fed at 6× realtime), function words of own language
over words, interjections left out:

| Stretch | Spoken | en-US reading | id-ID reading |
|---|---|---|---|
| 0:00–2:00 | English | 65 / 96 | 1 / 38 |
| 2:00–3:30 | Indonesian | 3 / 4 | 12 / 24 |
| 3:30–4:00 | English | 1 / 3 | 0 / 2 |
| 4:00–7:00 | Indonesian | 37 / 70 | 118 / 170 |
| 7:00–10:00 | English | 111 / 163 | 0 / 41 |
| 10:00–10:30 | Indonesian | 15 / 36 | 27 / 33 |
| 10:30–12:30 | English | 34 / 48 | 0 / 26 |
| 12:30–14:30 | Indonesian | 22 / 41 | 78 / 113 |

The two models are not alike. The Indonesian model writes almost no Indonesian function word over
English speech (1 in 7.5 minutes). The English model does write English ones over Indonesian
speech, about a third as many as the Indonesian model finds. Over a whole stretch the right
reading always leads; in a single 15 seconds it does not (10 v 4 for the wrong one at 10:15,
13 v 15 at 13:45, 3 v 0 at 5:00). So the language cannot be chosen bin by bin.

### The choice: a path that pays to change

`MeetingLanguageWeave` cuts the meeting into 15 s bins and takes the path through them that
collects the most evidence, paying 6 function words for every change of language. A bin is final
once 45 s of later speech has been heard. The settings were tried on the counts above before any
of it was written in Swift (bins of 10, 15, 20 s; cost 4–14; delay 0–60 s):

- Bins of 10 s with a cost of 6 flipped one 10 s stretch of the all-Indonesian call to English
  (22 wrong words). 15 s bins, or a cost of 8, did not.
- A cost of 10 or more lost the 30 s Indonesian stretch at 10:00 altogether.
- No delay at all (10 s bins) cost two extra changes and 24 words; with 15 s bins, 30, 45 and
  60 s gave the same word counts as choosing with the whole recording in hand.
- 15 s / 6 / 45 s sits in the middle of the settings that all gave the same result.

### What it does to real recordings

`EDICT_SPEECH_TESTS=1 EDICT_LANGUAGE_AUDIO=… EDICT_LANGUAGE_TRUTH=… swift test --filter
realRecording`, the shipped code, one run each. Words are counted in the reading that is right for
the moment they were said: kept, kept from the wrong reading, or not kept.

| Recording | Started in | Changes found | Right | Wrong | Lost | One reading alone: right / wrong / lost |
|---|---|---|---|---|---|---|
| The mixed one (7 changes) | en-US | 5 | 727 | 34 | 22 | 373 / 319 / 376 |
| The mixed one | id-ID | 5 | 727 | 34 | 21 | 375 / 119 / 373 |
| Indonesian call, first 10 min | en-US | 1 | 634 | 3 | 2 | 0 / 396 / 636 |
| English call, 9 min | en-US | 0 | 532 | 0 | 0 | 532 / 0 / 0 |
| English briefing, first 10 min | en-US | 0 | 1,470 | 0 | 0 | 1,470 / 0 / 0 |
| English briefing | id-ID | 0 | 1,471 | 0 | 0 | 0 / 262 / 1,471 |

The two changes it did not find are the 30 s of English at 3:30, where the English reading
wrote three words in all. The stretches it kept on the mixed recording: English to 2:02, Indonesian 2:33–6:59, English
7:06–9:31, Indonesian 9:30–10:13, English 10:20–11:38, Indonesian 12:06–14:30. A change is
placed within about a bin of where it happened, and the words at the seam are where the wrong and
lost ones are. A meeting started in the wrong language is put right in its first bin, which is
why the last row counts no change.

On synthetic speech (`say`, Samantha and Damayanti, 3 min 47 s, four stretches, 4× realtime), all
four pairings of started-in and opens-in found the three changes, in each of two runs. Word error
of the woven transcript 0.14–0.20, of the one reading 0.29–0.40. Of the words kept in a stretch,
76–100% were in its language: the first three stretches whole in seven of the eight runs, the
short last one 76–84%.

### What the second reading costs

Both analyzers on one track, fed at 6× realtime, sampled six times over 90 s:
`localspeechrecognition` (the process the models run in) used 23.5 s of processor time, which is
4% of one core at realtime for the pair. The test process added about 1%. Work on the
Neural Engine or the GPU does not show in that figure, and memory was not measured. Since the
second reading is this cheap it runs for the whole meeting on both tracks, and nothing is retired.

### Two tracks

A track's evidence in a bin is its own plus half the other side's. One side that only says "oke"
has no function words of its own, and people answer in the language they are spoken to in. With
its own evidence a track still goes its own way, so two sides each keeping to their own language
are each kept in it. This is in the unit tests (`MeetingLanguageWeaveTests`) and has never met a
real two-sided recording: every measurement above is one track.

### After the call

Whisper cannot find the stretches: forced to one language it translates the rest, and its
confidence is as high translating ("The same recording, read four ways"). The live transcript can,
so Edict hands the after-call pass the stretches it kept in the other language
(`MeetingLanguageWeave.stretches`: lines closer than 20 s joined, 2 s of padding, eight words at
least) and `transcribe-meeting` reads those again forced to that language (`--other`,
`--other-language`), on large-v3 alone, and puts them in place of the base pass's lines there.

The mixed recording, with the stretches the live run above kept, both ways round. Words and
function words are counted by the language really spoken at that moment (function words from two
short lists, one per language):

| Run | Spoken Indonesian: Indonesian / English function words | Spoken English: English / Indonesian |
|---|---|---|
| Forced `en`, no stretches (what Edict did before) | 0 / 215 | 131 / 0 |
| Forced `en` + three Indonesian stretches | 181 / 14 | 124 / 3 |
| Forced `id`, no stretches | 185 / 5 | 69 / 58 |
| Forced `id` + three English stretches | 173 / 14 | 124 / 8 |

Forced to English with no stretches, seven minutes of Indonesian came back as 546 words of
English. With the stretches, 471 of the 490 words spoken in Indonesian are in turns read as
Indonesian and 337 of the 362 spoken in English in turns read as English; the rest sit at the
seams. Time for 14.5 minutes of audio: base pass 5.5 min, three clips 71 s (`en` base), 52 s
(`id` base).

With stretches named, the tool leaves pieces that lie mostly inside them out of its doubt about
the base language. Pieces are cut at pauses and not at language changes, so the doubted share
still came to 44% on the `en` run (16% on the `id` one), close to the 50% at which Edict would
read the whole recording again in the other language. So Edict does not act on that doubt for a
meeting whose stretches it named.

Nobody has listened to any of it against the text: the counts say which language a turn is
written in, not whether it is what was said.

### Not verified

- **No live call has run this.** Files through `MeetingTrack`, and the controller by its unit
  tests. A real call adds a second track, the echo filter, and results arriving at realtime.
- **A real meeting that changes language.** The test recording is cut from two calls. People who
  change language mid-sentence, or drop English terms into Indonesian, are a different thing: a
  change shorter than about 30 s is not expected to be found, and was not tried.
- **One language pair, one voice pair, two calls.** The cost of 6 rests on how these two models
  misread each other's language. Another pair of languages may need another number.
- **The seam.** Around a change, lines of both readings can overlap or leave a gap of a few
  seconds. Not measured beyond the wrong and lost counts above.
- **Notes for a mixed meeting.** Each pointer is asked for in the language of its stretch and the
  overview in the meeting's main one. What the on-device model makes of a stretch that is half and
  half was not run (`EDICT_MODEL_TESTS` was not run for this change).
- **The after-call pass from inside Edict.** The tool was run by hand with the stretches the
  live run found; the controller that builds its arguments has a unit test and has not run a
  pass. The clips have one reader, so the two-reader check does not cover them.
- **Meetings recorded before this** have no language on their lines, so their after-call pass is
  told of no stretches. READ IN … still reads the whole recording the other way.
- The board header naming both languages was rendered from a fixture, not seen in the running app.

## The microphone during a call that uses voice processing (2026-12-03)

Three WhatsApp calls were recorded with the user's whole side missing: the one of 2026-12-01
("Microphone silenced by a WhatsApp call") and two on 2026-12-02. Measured on the two of 12-02:

- 14:28, started from the offer as a WhatsApp meeting: `me.m4a` 8 min 54 s, mean and max volume
  both −91.0 dB, every one-second window's peak −∞. 75 live lines, none the user's.
- 14:12, started by hand ("other", so mute following did not apply): `me.m4a` 15 min 38 s, silent
  for 935 s; sound (peak −48.3 dB) only in the last 3 s, from the second the call ended.
- The audio system's own log for Edict: the microphone engine started once at each meeting's
  start and was not stopped or restarted until the call ended and the device reconfigured. The
  silence watch never reopened it, in either call.

### Reproduced without a call

A second process holding the built-in microphone with `inputNode.setVoiceProcessingEnabled(true)`
— what a call app does — while a first opens it plainly. M5 Pro, macOS 27.3, MacBook Pro
Microphone, a quiet room; levels only, nothing stored:

| | microphone free | microphone held |
|---|---|---|
| device's input channels | 1 | **3** |
| `AVAudioEngine` input format | 1 ch, 96 kHz | 3 ch, 96 kHz, layout `DiscreteInOrder \| 3` |
| peak per channel | −35 to −43 dB | −58 to −69 dB |
| room noise, median of 100 ms windows | −59.5 dB | −81.2 dB (the three averaged) |
| `AVAudioConverter` to 16 kHz mono Int16 | peak 4,764 of 32,767 | **exact zero**, 47,889 frames, no error |

The zero is the same with `downmix` on or off. With `channelMap = [0]` the same converter gave a
peak of 193; averaging the three channels in Float32 first gave 191, and 3,059 with a gain of 16.
Opening the microphone *with* voice processing in the second process too gave 9 identical channels
at 48 kHz, peak −46 dB.

So: the held microphone is its three raw capsules, about 21.7 dB down; the converter both capture
paths used turns three discrete channels into silence without complaint; and `MicSilenceWatch`
measured channel 0 of the raw buffer (3.5e-4 to 1.6e-3 against a floor of 1e-5), so it heard "sound"
and did nothing.

### The fix

`ChannelFold` averages anything wider than stereo to one Float32 channel before a converter sees
it. For a microphone the fold lifts by `ArrayMicGain`: 20 dB, cut at once for a buffer that would
pass 0.9 and recovering 5 % a buffer. It sits in three places: the meeting microphone's tap (so the
watch, the holding buffer, the file and the transcriber all get the folded channel), `MeetingChunker`
(a surround output device would have silenced the call's track the same way), and dictation's
`CaptureNode` — a dictation started during such a call converted to silence too.

`EDICT_MIC_TESTS=1 swift test --filter MeetingMicrophoneLive`, which opens the app's own
`MeetingMicrophone` for three seconds and prints levels:

- free: 1 ch 96 kHz, 31 buffers, peak −21.8 dB; after conversion peak 2,255 of 32,767.
- held by the second process: 1 ch 96 kHz, 30 buffers, peak −49.0 dB; after conversion peak 86 of
  32,767, no failures. Before the fold this was exact zero.

Two changes beside it. An unreadable mute button now **records** and says so on the board
(`MeetingMicStatus.unsure`); it used to record nothing, and whether that state was also at work on
12-02 cannot be known, because the lines that would say were logged at `info`, which is not kept.
Those lines — the microphone's state, a reopening, the fold — are now `notice`. And a finished
meeting with the others written down and no line of the user's says "Your side is missing"
(`MeetingRecord.mySideMissing`).

### Not verified

- **A real WhatsApp call.** The hold was my own process. That WhatsApp holds the microphone the
  same way rests on the system log of 2026-12-01, which showed it opening the built-in microphone
  with Apple's voice processing.
- **How well the raw capsules transcribe.** The three channels are averaged, not beamformed, and
  lifted 20 dB. Playing a sentence through the speakers did not measure it: the holder's voice
  processing ducks other sound (the sentence's loud windows fell from −24.7 dB free to −76.6 dB
  held), so the test said nothing about a person speaking.
- The 20 dB: measured as room noise on one Mac. Averaging three capsules lowers uncorrelated noise
  by about 5 dB and a voice by none, so the voice's own gap is likely smaller.
- Dictation during a call. Same fold, never tried with a key held.
- Whether mute following can read WhatsApp's mute button at all.
- The three recordings already made cannot be repaired: their `me.m4a` holds zeros.

### From the same two recordings

- **The after-call pass of the first was lost.** Starting the second recording cancelled it
  ("Stopped before it finished.") and nothing retried. Passes are now queued, one at a time and
  none during a recording; one that a recording interrupts goes back to the front. A finished
  meeting whose pass failed or never ran shows why and has an ACCURATE TRANSCRIPT key. Unproven
  in the app: the queue has no test that runs the tool.
- **One voice was found as four.** With the user's track silent, `mixed.m4a` held one person and
  speaker detection labelled the 31 turns A to D, with turns cut mid-sentence. The user marked A
  as "Me"; every line of A was the client's. Nothing here fixes the detection; the board now says
  that no voice in such a meeting is the user's.
- **Whisper wrote a marker into the words**: "NEW SPEAKER: Sorry, …". `MeetingVoices.withoutMarkers`
  takes it out.
- **`RateWatch` relabelled the tail of both recordings.** When the call ended the frames stopped
  part-way through a window: one meeting was set to 88,200 Hz for its last nine seconds (the real
  96,000 is within the watch's 10 % of that, so it never switched back), the other to 48,000 and
  back within two. A new rate now has to be measured in two windows running.
- **The live engine misheard the terms that mattered**, which the Whisper pass got: a university's
  name, "schema structure", "refactoring", and "F4 first" written as "F41st" — the engine's
  ordinal formatting, seven times in nine minutes. Not addressed.
- Model tests of mine were running on the Mac during the second call (14:27–14:33). Edict's own
  card took up to 3.2 s and its summary 5.2 s then; nothing failed.
