# Dictation apps compared, and what Edict can take from them (2026-11-27)

A survey of two open-source dictation apps read from source (Handy, FluidVoice), twelve other
open-source projects, and eight commercial ones, set against Edict's working tree. It ends with a
ranked list of what to borrow and a list of things Edict could do better than any of them.

**Nothing here was measured.** No app was built, installed or run for this document, and no
accuracy or latency figure below is ours. Every number is the project's own code constant or the
vendor's own claim. A feature listed as "to borrow" is a hypothesis until Edict's own edit-rate
measurement says it helped (see "Decide by measurement" at the end).

## What this is compared from

| Source | What was read | How |
|---|---|---|
| **Handy** ([cjpais/Handy](https://github.com/cjpais/Handy)) | commit `f236901` (2026-11-26), release v0.10.2. MIT, branding excluded | Source, `src-tauri/src` and `src`. Not built or run |
| **FluidVoice** ([altic-dev/FluidVoice](https://github.com/altic-dev/FluidVoice)) | commit `ffa6639` (2026-11-25). GPL-3.0 | Source, `Sources/Fluid`. Not built or run. v1.6.13 is installed on the author's Mac, but nothing below comes from using it |
| **Other open source** | VoiceInk, Hex, OpenWhispr, Amical, TypeWhisper, Talon community, Whispering, OpenSuperWhisper, FreeFlow, MacParakeet, VoxtMini, yap; Buzz and Vibe for files | READMEs, repo docs and some source through the GitHub API on 2026-11-27 |
| **Commercial** | Wispr Flow, superwhisper, Aqua Voice, MacWhisper, Willow Voice, Typeless, Monologue, Apple Dictation (macOS 27) | Vendor docs, changelogs and pricing pages, plus reviews. Nothing installed |
| **Edict** | working tree on 2026-11-27, uncommitted work included | Source |

**How it was gathered.** Four research agents wrote the inventories, one per row above except
Edict. Their file-and-line citations for Handy and FluidVoice were spot-checked against the clones
for: the paste read-receipt in both apps, both tap-or-hold thresholds, Handy's language-gated
filler lists and readiness-gated chime, FluidVoice's edit observer, context capture limits, media
adapter and telemetry host. All of those matched. The rest was not re-read. Citations for the
other projects are URLs in "Sources" and were not re-opened.

**Source tags** used below: **S** seen in that project's source, **R** its README or docs claim,
**V** vendor says, **I** independent review. Most commercial claims are **V**.

**Licence rule.** Handy, Hex, OpenWhispr, Amical, OpenSuperWhisper, FreeFlow, yap and Talon
community are MIT; VoxtMini is Apache-2.0. FluidVoice, VoiceInk, TypeWhisper and MacParakeet are
GPL-3.0 and Whispering is AGPL-3.0: from those, Edict takes ideas only and no code. Edict is MIT.
The earlier rule in `PLAN-wispr-parity.md` still holds for commercial apps: public material only,
nothing decompiled.

## Where Edict stands

| | Edict | Handy | FluidVoice | Notable elsewhere |
|---|---|---|---|---|
| **Live engine** | Apple `DictationTranscriber`, on-device, nothing shipped | `transcribe-cpp`, local only; 76-model catalog (Whisper, Parakeet, Canary, Moonshine, Voxtral, Qwen3…) **S** | Parakeet, own "Fluid Speech", Nemotron, Whisper GGUF, Apple, Qwen3 **S** | Wispr, Aqua, Typeless, Willow are cloud **V**. Open-source norm is Parakeet v3 plus Whisper turbo |
| **Language per utterance** | Chosen by hand: ⌥ or ⇧⌥ | Model's own detection, or a VoxLingua107 detector choosing among the user's languages from 5 s of speech **S** | Fixed or automatic; maintainer says code-switching is unsupported (#1292) | Hex maps keyboard input source to language **R**; TypeWhisper limits auto-detect to a shortlist **R** |
| **Mixed speech inside one dictation** | No | No **S** | No | Wispr's docs and marketing disagree **V**; superwhisper advises a fixed language **V** |
| **Activation** | Hold (120 ms minimum), or a toggle setting. Cancel is ⌘. in Edict's own menu, so it does not work from another app | One key: hold ≥ 300 ms is push-to-talk, a shorter tap locks recording on **S** | Same idea at 0.4 s; a key per mode; hold Space to mute mid-recording **S** | Wispr: double-tap within 0.5 s locks **V**. Hex: double-tap within 300 ms **R** |
| **Live feedback** | HUD with VU needle, live text and the language tag | Overlay with committed-plus-tentative text; chime waits for real mic samples **S** | Notch overlay, spectrum bars, cleanup-style picker **S** | Monologue puts a dot beside the text field itself **V** |
| **Insertion** | Verified ladder: Accessibility insert → paste → keystrokes → clipboard only; learned policy per app | Paste by default with fixed 60 ms delays; no Accessibility insert; beta read-receipt paste **S** | Paste with a read-receipt lease, then an Accessibility read-back at 0.15/0.35/1.5 s **S** | OpenWhispr restores on read too **R** |
| **Clean-up** | Apple on-device model, off by default; tone per app; language-drift guard in code | Optional LLM on its own shortcut (cloud, Apple Intelligence, or local endpoint) plus deterministic filler removal **S** | Ten providers; prompt profiles per app **S** | Wispr: four strengths and "Undo AI edit" **V** |
| **Context given to clean-up** | None | None **S** | Opt-in: 2,000 characters before the caret, up to 300 window lines, OCR fallback **S** | superwhisper, Aqua, Monologue, Willow read screen or field **V** |
| **Vocabulary** | Biasing terms (≤ 50) into the engine, replacement rules, low-confidence suggestions, snippets | Custom words into the model, else fuzzy correction (Levenshtein + Soundex); no rules, no snippets **S** | Regex rules; Parakeet rescoring with 256 terms; rules suggested from the user's edits **S** | Willow, Typeless, Wispr, Amical, VoiceInk learn from edits |
| **Voice commands** | A spoken instruction on selected text | None **S** | Editable table for punctuation and new line, with a "literal" escape; "send it" **S** | Talon: `scratch that`, `select that`, whole-utterance only **S** |
| **Microphone and other audio** | System default mic; nothing done to other audio | Mic picker, clamshell mic, Silero VAD, mutes output while recording **S** | Mic priority list, pauses media and resumes only what it paused **S** | superwhisper: keep / pause / mute / lower / muffle **V** |
| **Audio kept** | Never | A WAV per dictation with retention and retry **S** | Opt-in, 4 GB budget **S** | superwhisper writes audio before transcribing, so a crash loses nothing **V** |
| **Files and meetings** | File import: Apple, or Whisper with two readers and speakers; TXT/SRT/VTT | File transcription; no meetings **S** | Files, plus meeting capture (ScreenCaptureKit, echo cancellation, speakers, summaries) **S** | MacWhisper, Wispr, Aqua, Monologue have bot-free notetakers **V** |
| **History** | Searchable; raw-versus-corrected diff; measured zero-edit rate | SQLite; no search, no stats **S** | Full-text search, streaks, time saved **S** | superwhisper shows the exact prompt and context sent **V** |
| **Automation** | None | CLI, Unix signals, a stdin/stdout hook **S** | Loopback HTTP API (off by default), read-only CLI with an agent skill **S** | superwhisper, Aqua, Monologue: MCP, CLI, API **V** |
| **Telemetry** | None | None found **S** | PostHog: a daily activity signal always, usage totals unless opted out **S** | Cloud apps send audio by design |
| **Licence, platform** | MIT, macOS 26+ | MIT, macOS/Windows/Linux | GPL-3.0, macOS | |

**Where Edict already leads, and should not trade away**

- **Verification.** Only Edict and FluidVoice check that text landed; Edict also learns a policy
  per app and refuses a replace it cannot prove.
- **Language as an explicit, per-utterance choice.** Every Whisper-based app guesses. Edict knows,
  which is why its rules can be exact per locale (see ideas 6 and B below).
- **A measured edit rate, on the machine.** Wispr tracks one on its servers; no open-source app
  surveyed measures one at all.
- **No network, no telemetry, no account, no bundled model.**
- **Two-reader file transcription** with a check for invented lines. None of the surveyed apps
  compares two models.

**Where Edict is behind the field**

- No way to redo an utterance: audio is gone the moment it is transcribed.
- No hands-free recording on the dictation key itself, and no way to cancel from another app.
- No microphone choice, and nothing done about music or a call playing.
- Clean-up sees only the words, never where they are going.
- Nothing a script or an agent can call.
- Live accuracy against Whisper or Parakeet is **unmeasured** for English and for Indonesian.

## What to borrow, ranked

Ranked for one bilingual Indonesian/English user who dictates into chat, terminals and editors.
"Fits" names the Edict file that would change. Sizes are guesses, not estimates.

### First: small, and each removes a daily annoyance

1. **Restore the clipboard when the target reads it, not on a timer.**
   - *Who:* Handy (beta), FluidVoice, OpenWhispr, arrived at independently, which is the signal.
   - *How:* the transcript goes on the pasteboard as a promise (`NSPasteboardItemDataProvider`).
     The provider being called is proof the target app read it. Restore the old clipboard shortly
     after that call, only if `changeCount` is unchanged, and never on a timeout. FluidVoice leaves
     the transcript on the clipboard if nothing reads it within 1 s.
   - *Fits:* `Engine/TextInjector.swift`. Edict already marks the paste transient and already
     guards on `changeCount`; it polls an Accessibility fingerprint, which cannot see into the apps
     it has had to demote to paste-only. Handy's most-commented issue (#502, the old clipboard
     pasted instead of the transcript) is the bug a timer causes.
2. **Lock recording on with a double-tap of the dictation key.**
   - *Who:* Wispr (two taps within 0.5 s), Hex (second press within 300 ms). Handy and FluidVoice
     use a single short tap instead.
   - *Fits:* `Engine/HotkeyMonitor.swift`. A double-tap rather than a short tap, because Right
     Option is also AltGr and Edict already discards holds under 120 ms as accidents. Shift at the
     second tap picks the language, so the language rule does not change.
3. **Per-app profile: default language and auto-send, beside the tone it already has.**
   - *Who:* VoiceInk, TypeWhisper and Hex let a matched app or website set language, model, prompt
     and the key pressed after insertion. TypeWhisper shows which rule matched and why.
   - *Fits:* `Data/AppTone.swift` and its Settings pane. A chat app can default to Indonesian and
     an editor to English, with ⇧ flipping to the other; the HUD already shows the language and
     can add the reason. This is the largest gain for a bilingual user in the whole survey.
4. **Read the text before the caret to fix capitals and spacing.**
   - *Who:* FluidVoice (deterministic Swift), Talon's `dictation_peek`, Hex (1,000 UTF-16 units,
     0.25 s timeout, never secure fields).
   - *Fits:* `Engine/TextInjector.swift`, which today only flattens newlines for terminals. A
     dictation continued mid-sentence should start lowercase and bring its own leading space.
5. **Global shortcuts for "paste last transcript" and for cancel.**
   - *Who:* paste-last in FluidVoice, Aqua and Monologue, requested on Handy (#1379). Escape
     cancels in Handy, FluidVoice, Wispr and Monologue; Handy registers it only while recording,
     so Escape is untouched the rest of the time.
   - *Fits:* Edict has both as menu commands (⇧⌘C copies the last transcript, ⌘. cancels), and a
     menu command only works while Edict is the front app, which during dictation it never is.
     Paste-last turns a `clipboardOnly` outcome from a failure into one keystroke. Cancel needs
     the same care the refine popup's keys got: swallow Escape only while a recording is open.
6. **A deterministic filler pass that knows the language.**
   - *Who:* Handy removes "uh" and "hmm" always, and "um", "ah", "eh" only with evidence the text
     is English, because "um" is a word in Portuguese and German. A removed sentence opener passes
     its capital to the next word.
   - *Fits:* a step beside `Data/Corrector.swift`. Edict knows the locale of every utterance, so
     the gate is exact and an Indonesian list can exist. Measure first how often Apple's model
     emits fillers at all; if it rarely does, do not build this.
7. **Tell the user when the microphone is delivering nothing, and only show "live" once it is.**
   - *Who:* Handy plays its start chime after the first real input callback, guarded by a
     generation counter so a slow Bluetooth microphone cannot chime after release; it raises a
     notice when the input is all zeros. Wispr warns immediately that the mic hears nothing.
   - *Fits:* `Engine/AudioCapture.swift` and the HUD lamp.

### Second: medium, and each opens something new

8. **Suggest dictionary rules from the user's own corrections.**
   - *Who:* FluidVoice (an `AXObserver` for 30 s, diffing only the inserted range, suggesting
     after one to three repeats), Willow, Typeless, Wispr, VoiceInk (a review queue), Amical (a
     pure state machine that rejects a change when more than half the characters differ).
   - *Fits:* `Engine/EditWatcher.swift` already re-reads the field for the edit rate. See B below
     for the version that keeps Edict's rule that edited text is never stored.
9. **Microphone priority list, with a clamshell choice.**
   - *Who:* FluidVoice, Wispr, Handy (a separate clamshell mic), Amical, TypeWhisper.
   - *Fits:* `Engine/AudioCapture.swift`. Today Edict takes whatever the system default is.
10. **Quiet other audio while recording.**
    - *Who:* Handy mutes system output and restores the prior state. FluidVoice pauses media and
      resumes only what it paused, through the `MediaRemoteAdapter` package, which wraps a private
      framework. superwhisper offers five behaviours.
    - *Fits:* mute or lower only, through Core Audio's public device volume. Pausing needs the
      private framework or a dependency, and Edict has neither.
11. **Say "send it" to press Return; or set auto-send per app.**
    - *Who:* FluidVoice and Aqua strip the phrase and press Enter. FluidVoice waits for modifiers
      to be released and re-checks the exact focused element and secure fields first.
    - *Fits:* the whole-utterance rule snippets already use, as a trailing phrase, with an
      Indonesian equivalent. Off by default: a wrong Return sends a message.
12. **Spoken punctuation and line breaks from an editable table, with an escape word.**
    - *Who:* FluidVoice ("literal" types the next word instead of acting on it); Talon.
    - *Fits:* `Data/Corrector.swift`. Check first what `DictationTranscriber` already does with
      "new line" and "comma" in each language.
13. **Something a script or an agent can call.**
    - *Who:* Handy (CLI flags to the running app, `SIGUSR2`, a hook that rewrites text before
      paste), FluidVoice (loopback API, read-only CLI with an installed agent skill), superwhisper
      and Monologue (MCP).
    - *Fits:* App Intents first, since they need no server and no dependency: get the last
      transcript, search history, transcribe a file. A read-only CLI over `history.json` second.

### Third: larger

14. **Record a meeting and hand it to the Whisper route.** FluidVoice captures system audio with
    ScreenCaptureKit, mixes the microphone, and cancels echo with a vendored WebRTC module; its
    detector only prompts and never starts recording by itself. Edict would need the Screen
    Recording permission and, without a dependency, Apple's own voice processing for echo.
15. **Keep audio so a recording can be re-read.** See C below for a version that stores nothing.

### From the file-import work, already proposed

Indonesian pass over the stretches the tool finds; naming speakers; a play button on lines the two
readers disputed; an on-device summary; a watch folder; a Markdown export. These stand, and none
of the surveyed apps changes their order.

## Where Edict could do better than any of them

These are design proposals from reading how the others work. None is built and none is measured.

**A. A three-signal insertion verdict.** FluidVoice has two signals (the target read the
pasteboard; the field reads back changed) and Handy one. Edict would have three: the read receipt,
its Accessibility fingerprint, and the learned policy for that app. The receipt is the missing
signal for exactly the apps Edict cannot read today, so "cannot verify" would shrink to "read but
unreadable" and "never read", which need different messages.

**B. Learn from corrections only where the engine was already unsure.** Every app that learns from
edits diffs text and guesses which change was a correction. Edict has something none of them has:
Apple's per-word confidence, measured in RECON as strongly discriminative (0.05 for a misheard
word against 0.998 for a correct one). Suggest a rule only when the word the user replaced scored
low. That should cut false suggestions sharply, and it needs measuring. The heard-and-typed pair
stays in memory until the user accepts it, so the rule in `CLAUDE.md` holds: no edited text is
written down.

**C. Redo in the other language, with nothing stored.** The worst failure in Edict's design is an
Indonesian sentence sent to the English model: it comes back as confident nonsense. Keep the last
few utterances' samples in memory only, 32 KB per second, never on disk. One shortcut re-reads the
last one in the other language and replaces what was inserted. The replace can reuse the
verified-replace machinery behind the refine popup, but that works on a selection, so selecting
the inserted range first is new work. Handy and Wispr get retry by keeping WAV files; this gets
it without the privacy cost.

**D. Pick the language per pause, not per utterance.** No surveyed app handles two languages in
one dictation. Edict has the parts: `SpeechSegmenter` cuts at pauses, the dual pass transcribes
each section in both languages, and `LanguageScorer` picks. That exists for file import, where it
took a clean bilingual fixture from 41.5% to 7.3% word error at 4.3–5.1 times the cost. Buffered
audio is consumed at about 45 times realtime, so on a ten-second dictation that cost may be a
fraction of a second. It was never tried on live dictation, and the same notes record it doing
nothing for far-field audio. ⇧ stays as the override.

**E. Bias the engine with what is on screen, without a screenshot or a model.** Aqua takes a
screenshot and extracts words likely to be misheard; FluidVoice sends window text to an LLM.
Edict's engine accepts contextual strings at the acoustic level, which is rarer and better. Read
the focused window's text through Accessibility, keep capitalised names and identifiers, and add a
handful to the biasing list for that one utterance, after the user's own terms. The analyzer is
already built up to 400 ms after key-down, so there is time. RECON measured that long lists hurt,
so this is capped small, opt-in, never stored, and skipped in secure fields.

**F. Check the clean-up in code, not in the prompt.** A reviewer of superwhisper found a figure
transposed by its clean-up; FluidVoice's tracker has the model answering the transcript instead of
cleaning it (#388). Edict already rejects a refinement that changes language. Add three checks in
the same place: every number in the input appears in the output; every dictionary term that was in
the input is still there; and the output is not much longer than the input. A failed check inserts
the raw text and says so.

**G. Show what was sent.** superwhisper's history shows the exact prompt and context for each
take. Edict's refinement record already knows the action and the tone; storing the instruction
text used makes every clean-up auditable, and costs nothing at run time.

**H. An indicator that cannot lie.** Tie the HUD's "listening" state to samples arriving rather
than to the key going down. With Bluetooth earphones the gap is real, and it is the first words
that are lost.

## Decide by measurement

Edict is the only app here that can settle these with its own data. Before building, three
questions are worth answering from what is already on this Mac:

- **Is Apple's model the right one for live Indonesian?** Unmeasured. FluidVoice on this Mac now
  runs Whisper large-v3, so the same twenty sentences in English, Indonesian and a mix can be
  dictated into both and compared. If Whisper is clearly better at Indonesian, that changes the
  order of everything above.
- **How often does a dictation go to the wrong language?** History holds the locale and the
  low-confidence word count for every utterance. A high share of low-confidence utterances is the
  case C and D exist for.
- **Which apps have the worst edit rate, and which outcomes are `clipboardOnly` or unverified?**
  That says whether ideas 1, 3 and 4 or idea 8 come first.

Then each feature ships behind a switch, and the zero-edit rate per app, before and after, decides
whether it becomes the default.

## Not borrowing, and why

- **Cloud speech or cloud clean-up.** Edict's claim is that nothing leaves the Mac.
- **Shipping Whisper or Parakeet in the app.** Gigabytes against megabytes, and Parakeet has no
  Indonesian. The external tool covers files.
- **Telemetry, streaks, share cards.** The edit rate is the one statistic that changes a decision.
- **Screenshots or OCR of the screen.** Accessibility text is enough for E and needs no new
  permission.
- **A shell tool driven by voice** (FluidVoice's command mode). Out of scope for a dictation tool.
- **Pausing media through a private framework.**
- **A vocabulary echo guard** (Handy drops output that is just the dictionary list). That failure
  belongs to prompted Whisper; Edict's file route gives Whisper no prompt for the same reason.

## Sources

Handy and FluidVoice claims cite files in the two commits named at the top. The paths most used:

- Handy: `src-tauri/src/paste_tx/macos.rs`, `transcription_coordinator.rs`, `audio_toolkit/text.rs`,
  `actions.rs`, `secure_input.rs`, `cli.rs`, `signal_handle.rs`, `transcription_hook.rs`,
  `settings.rs`, `managers/audio.rs`, `managers/history.rs`; issues #502, #642, #998, #1379.
- FluidVoice: `Services/PasteDeliveryCoordinator.swift`, `PasteVerifier.swift`,
  `GlobalHotkeyManager.swift`, `AutomaticDictionaryCorrectionTracker.swift`,
  `DictationContextCapture.swift`, `DictationAutoSend.swift`, `MediaPlaybackTransport.swift`,
  `MicrophonePreferenceCoordinator.swift`, `Meeting/MeetingCaptureEngine.swift`,
  `LocalAPI/LocalAPIRouter.swift`, `Analytics/AnalyticsConfig.swift`; issues #388, #1292, #1354.

Other open source, read 2026-11-27:
<https://github.com/Beingpax/VoiceInk> ·
<https://github.com/anomalyco/hex> (`docs/features/`) ·
<https://github.com/OpenWhispr/openwhispr> ·
<https://github.com/amicalhq/amical> ·
<https://github.com/TypeWhisper/typewhisper-mac> ·
<https://github.com/talonhub/community> ·
<https://github.com/EpicenterHQ/epicenter> ·
<https://github.com/Starmel/OpenSuperWhisper> ·
<https://github.com/zachlatta/freeflow> ·
<https://github.com/moona3k/macparakeet> ·
<https://github.com/hehehai/VoxtMini> ·
<https://github.com/FrigadeHQ/yap> ·
<https://github.com/chidiwilliams/buzz> ·
<https://github.com/thewh1teagle/vibe>

Commercial, vendor pages:
<https://wisprflow.ai/whats-new> ·
<https://docs.wisprflow.ai/articles/6391241694-use-flow-hands-free> ·
<https://superwhisper.com/docs/llms-full.txt> ·
<https://aquavoice.com/llms.txt> · <https://aquavoice.com/changelog> ·
<https://docs.macwhisper.com/article/14-how-to-use-the-dictation-feature> ·
<https://www.macwhisper.com/> ·
<https://willowvoice.com/features/dictation> · <https://internal-changelog.willowvoice.com/> ·
<https://www.typeless.com/help/quickstart/history-and-dictionary> ·
<https://www.monologue.to/docs/dictation/shortcuts> · <https://www.monologue.to/changelog> ·
<https://support.apple.com/guide/mac-help/mh40584/mac>

Reviews:
<https://techcrunch.com/2026/05/02/the-best-ai-powered-dictation-apps-of-2025> ·
<https://zapier.com/blog/wispr-flow/> ·
<https://9to5mac.com/2026/09/23/macwhisper-update-brings-real-time-meeting-transcripts-improved-speaker-recognition-more/> ·
<https://maketecheasier.com/willow-dictation-keyboard-app/> ·
<https://tldv.io/blog/superwhisper-review/> (a meeting-notes vendor, so not neutral)

Earlier notes this builds on: [`PLAN-wispr-parity.md`](PLAN-wispr-parity.md) for the four Wispr
features already built, and [`RECON.md`](RECON.md) for every Edict measurement quoted above.
