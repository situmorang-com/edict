# Plan — four features from Wispr Flow's public descriptions

**Source rule:** everything here comes from Wispr Flow's published docs, reviews and press (see
the end). Nothing was decompiled or inspected. Edict stays fully on-device; none of this sends
audio or text anywhere.

**Order:** measure first, then build. Wispr's own headline metric is the *zero edit rate* — the
share of dictated text sent without changes. Without it, the other three can't be shown to help.

---

## 1. Zero-edit rate (build first)

**What Wispr describes:** a tracked "zero edit rate": the share of dictations users accept without
corrections.

**Edict design:**
- After each injection, keep `Transcript.text` (already stored) and the `InjectionTarget`.
- About 20 s later, or when focus leaves the field, re-read the focused field through the AX path
  `SelectionBridge` already uses. If the injected text is still there verbatim, it counts as
  **zero-edit**. If it's there with changes, count it as **edited** and store only the edit distance,
  never the edited text.
- Cheap extra signals: ⌘Z within 10 s of an injection, a Refine used on it, or a dictionary entry
  added within 5 min, all count as edited.
- Where AX can't read the field (some Electron apps), record **unmeasured**, never zero-edit. Show
  coverage next to the rate.
- Settings → History: zero-edit rate overall, per app and per language, for the last 7 and 30 days.

**Done when:** the rate shows per app with its coverage; unit tests cover verbatim, edited,
unreadable and undo cases; no edited text is ever persisted.

## 2. Per-app tone

**What Wispr describes:** "Context Awareness": tone adjusts to the app, formal in email and casual
in chat, plus user "Style" controls.

**Edict design:**
- A tone per bundle ID, stored the way `InjectPolicyStore` already stores a strategy per bundle ID:
  **Formal**, **Neutral** (the default, today's behaviour), **Casual**, **Verbatim** (no
  clean-up, for terminals and code editors).
- Seeded defaults: Mail/Outlook → Formal, Slack/WhatsApp/Messages → Casual, Terminal/Ghostty/Xcode →
  Verbatim. The user can change any of them.
- Pass the tone into the existing `cleanUp` prompt in `TextRefiner`. **No new model and no new
  action.**
- **Indonesian matters here:** Formal means "saya" and "Bapak/Ibu", Casual allows "aku" and
  "gue". It's register, not translation. The existing rule that nothing is ever translated still
  holds.

**Done when:** the same dictation comes out differently in Mail and Slack; Verbatim injects
`committed` text untouched; fixtures cover English and Indonesian in each tone; zero-edit rate per
app is compared before and after.

## 3. Snippets

**What Wispr describes:** say a short phrase, and it expands into a saved block (sign-offs,
templates, standard replies).

**Edict design:**
- A new entry kind in `DictionaryStore`: **trigger phrase → expansion**, multi-line allowed.
- Applied in the `Corrector` pass, but **only when the whole utterance matches the trigger**, after
  normalising case and punctuation. A trigger inside a sentence stays literal, so saying "my
  signature" in passing never pastes a block.
- Expansions skip clean-up and tone: they're inserted exactly as saved.
- A Snippets section in the Dictionary pane, with search.

**Done when:** a whole-utterance trigger expands in English and Indonesian; the same phrase inside a
sentence doesn't; history records the expansion like a correction hit.

## 4. Spoken commands

**What Wispr describes:** "Command Mode": highlight text, hold a shortcut, speak an instruction
("make it shorter", "translate it"). Experimental, paid plans.

**Edict design:**
- A separate chord, with text selected: `SelectionBridge.readSelection()`, then dictate the
  instruction, then refine, then `SelectionBridge.replace(_:with:)`. All of those exist; the only
  new piece is a free-text instruction as the refinement action.
- **Guardrail:** the selection is data, never instructions. The prompt fences it and the
  instruction separately. This is the same lesson `TextRefiner` already records ("summarise this in
  French" spoken into a clean-up must stay text).
- No selection means no command. Unlike Wispr, nothing goes to the web.
- Translation is allowed only here, and only when the user says so out loud.
- The Refine popup shows the result before replacing, as it does today.

**Done when:** "make it shorter" and "terjemahkan ke bahasa Inggris" work on a selection; injected
instructions inside the selected text are ignored (fixture); replacement goes through the existing
verified injection path.

---

## Not copying, and why

- **Cloud processing.** Edict's point is that nothing leaves the Mac.
- **Web lookup in Command Mode** (Wispr hands the question to Perplexity). That's out of scope.
- **Their own speech model** (Canto). Not feasible, and Apple's models are measured in `RECON.md`.

## Sources

Wispr Flow docs: <https://docs.wisprflow.ai/articles/5096240724-navigating-the-wispr-flow-app-desktop-ios-and-android> ·
reviews: <https://tldv.io/blog/wisprflow/>, <https://eesel.ai/blog/wispr-flow-overview>,
<https://sidsaladi.substack.com/p/wispr-flow-101-the-complete-guide> ·
zero-edit rate and Canto: <https://www.vktr.com/ai-platforms/wispr-hits-2b-valuation-launches-canto-voice-model/>

---

## Status — built 2026-10-26

All four steps are implemented and tested: 841 tests pass (768 before), the release build is
clean, and the live on-device model suites (`EDICT_MODEL_TESTS=1`) pass, including every one that
existed before.

| Step | Where | Notes |
|---|---|---|
| 1. Zero-edit rate | `Data/EditCheck.swift`, `Engine/EditWatcher.swift`, Settings → Edit rate | Reads the field at 1, 3, 6, 10, 15, 20 s; verdict rests on the last reading where the dictation was still recognisable, so a chat message sent straight away counts as zero-edit. Stores outcome, changed-word count and duration only. Password fields are never read. |
| 2. Per-app tone | `Data/AppTone.swift`, `TextRefiner.instructionsText(for:tone:)`, Settings → Refine | Swaps the one register paragraph; neutral is byte-identical to before. Verbatim skips clean-up even with it on. Only applies while "Clean up before inserting" is on. |
| 3. Snippets | `Data/Snippets.swift`, `.snippet` entries in `dictionary.json`, Dictionary → Add → Snippet | Whole utterance only; never a correction rule, never biased; inserted exactly as saved. |
| 4. Spoken commands | Refine popup key 4 (SAY), `TextRefiner.command`, `DictationController.listenForInstruction` | Hold the dictation key and say the instruction. Key 4 is captured only when offered. Translation only when the instruction asks for another language. |

**Finding from the live model, now guarded in code.** The first formal wording translated a casual
Indonesian dictation into English. The wording was fixed ("formal does not mean English",
Indonesian first), and a deterministic guard was added: `TextRefiner.languageDrifted` rejects any
refinement or command that comes back confidently in a different language, using `LanguageScorer`
and its measured margin. The rejected output is pinned in `AppToneTests`.

**Not yet done:** trying it in the running app. Nothing here has been exercised with a real
microphone, a real chat app or a real selection; only the unit and on-device model tests.
