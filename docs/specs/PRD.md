# SmallDiff · Product Requirements Document (PRD)

> **Version**: v0.5.6 · **Platforms**: macOS 26+ & iOS 26+  
> **Scope**: Inline English refinement (`Minimal` / `Native`) + **SayKey** real-time mixed Chinese/English voice dictation & single-pass voice editing.

---

## 1. Product Goal

Users highlight English text inside their active editor, review a clear word-level diff in place, and confirm replacement without leaving the app or losing personal tone. When speaking instead of typing, users trigger **SayKey** to stream mixed Chinese + English speech directly into text or issue single-pass voice edits on highlighted text — always confirmed via SmallDiff's word diff before mutating existing prose.

---

## 2. Platform Entrypoints

| Platform | Entrypoint | Primary Acceptance Environments |
|---|---|---|
| **macOS** (`SmallDiffMac`) | Menu bar app (`NSStatusItem`, `LSUIElement`). Highlight text → clean floating `[ Refine ]` pill near selection, or global hotkeys `⌥⇧R` (Refine / current sentence) & **SayKey Voice Dictation** (`Hold Right ⌥` / `Hold Fn` Push-to-Talk, plus `⌥⇧V` hands-free toggle). | TextEdit (plain text), Chrome `<textarea>`, Chromium/Electron editors |
| **iOS** (`SmallDiffiOS` + `SmallDiffKeyboard`) | Companion app for live voice dictation, single-pass **Voice Edit**, Action Button / Shortcuts (`Dictate with SayKey`), and model/lexicon setup. Custom Keyboard Extension provides Voice-First Pad + in-keyboard Refine + offline English QWERTY fallback. | Apple Notes, Messages draft |

- macOS first run guides Accessibility and Microphone permissions.
- iOS companion app guides adding the keyboard, enabling **Allow Full Access**, and testing model connectivity.
- iOS **never** draws floating buttons over other apps and operates strictly inside text inputs that support third-party keyboards and expose selections.

---

## 3. Core Refine Flow

1. **Selection & Scope Guard**
   - Enabled only inside editable, non-password text inputs.
   - Never processes the entire document when nothing is selected (explicit `⌥⇧R` without selection may capture only the active sentence around the caret on macOS).
2. **Request Execution**
   - Sends only the selected text after explicit user invocation (`Refine` / `⌥⇧R`).
   - Strictly single-flight (duplicate submissions rejected while loading); cancellable at any time (`Esc` / `Cancel`).
3. **Preview & Inline Word Diff (Default ON — `INV-01`)**
   - Both `Minimal` and `Native` share ONE unified single-well preview surface (no redundant stacked "Original" card, because the user's original selection stays visible in the host editor).
   - **When changes exist, inline word diff (`showDiff == true`) MUST be shown immediately by default** (red strikethrough deletions + green highlighted insertions).
   - Clicking **`Clean`** or pressing **`D`** toggles cleanly between inline diff and plain revised text; switching `Minimal ↔ Native` (`N`) preserves the user's current Diff/Clean toggle within the active session.
   - When the input already reads naturally, display **`Looks good`** with no replacement button (and offer one-click **`Try Native [N]`** when in `Minimal`).
4. **Confirmation & Undo**
   - **`Replace` (`↩`)** mutates ONLY the originally verified selection.
   - **`Cancel` (`Esc`)** leaves the host document untouched.
   - macOS supports `⌘Z` native undo after replacement. Neither platform ever auto-sends messages.

### Refinement Standards

- **`Minimal`**: Fix spelling, grammar, and clearly unnatural phrasing with minimal edits while preserving tone, certainty/hedging (`might`, `probably`), newlines, numbers, URLs, and code identifiers (`retry_count`). Never answer questions contained in the input.
- **`Native`**: Allow idiomatic restructuring (e.g. direct Chinese-to-English phrasing) while still preserving intent, factual meaning, hedging, and technical tokens.

| Input | Expected Output (`Minimal`) |
|---|---|
| `i loves you` | `I love you` (inline diff: `i`→`I`, `loves`→`love`) |
| `I’ll probally miss standup today.` | `I’ll probably miss standup today.` |
| `Can you explain me why retry_count is 3?` | `Can you explain to me why retry_count is 3?` |
| `I might need another day.` | `Looks good` |

---

## 4. SayKey Voice Flow (macOS + iOS)

1. **Focused Two-Engine Dictation Lineup (Unified `VoiceDictationSession` Protocol)**
   - **Google Gemini Transcribe Live 1 (`gemini-transcribe-live-1`)** *(default — exact engine used by Antigravity Voice Dictation)*: Streams 16 kHz mono PCM16 audio in 100 ms chunks over WebSocket (`BidiGenerateContent`) with pre-open PCM buffering, live interim + finalized captions, `SMART` / `VERBATIM` mode toggle, Manual VAD push-to-talk, and zero brittle hidden fallback (surfaces real connection/auth errors transparently).
   - **Apple On-Device (`SpeechAnalyzer` + `DictationTranscriber` on macOS 26+ / iOS 26+)**: 100% offline, zero API key, shared across BOTH macOS and iOS through the exact same `VoiceDictationSession` interface with unpadded high-precision `AnalysisContext.contextualStrings` biasing (up to 10 active ACT-R + PMI terms, validated on real speech to avoid Apple's `K=30..100` FST dilution cliff and latency overhead).
2. **macOS Single-Key Push-to-Talk & Privacy-Safe Context Grounding**
   - Hold **`Right ⌥`** (default) or **`Fn`** to speak and release to insert at the caret with native `⌘Z` undo (`⌥⇧V` stays available for hands-free toggle); Left `⌥`, quick accidental taps, and modifier+key chords (`Right ⌥ + key`, `⌥⇧R`) never misfire.
   - Locally extracts ONLY filenames, code identifiers, and technical acronyms from the active window title and ±200 characters around the caret (strictly skipping password fields, stripping URLs, emails, and API tokens) to enrich Gemini's zero-cost `custom_vocabulary` (up to 1,000 terms alongside `allowCloud == true` Personal Lexicon entries).
3. **Single-Pass Voice Editing (`source_text`)**
   - When text is highlighted on macOS or drafted on iOS (**Voice Edit**) with Gemini Live 1, passes the selected text (≤ 64 KiB) via `source_text` in `SMART` mode.
   - Spoken instructions (e.g., *"把时间改成明天下午三点半，顺便语气客气一点"*) return the complete updated text in a single pass and promote straight into SmallDiff's inline Word Diff preview (`showDiff == true`) for confirmed replacement with `⌘Z` undo.
4. **iOS Keyboard Voice-First + App Review 4.4.1 Compliance**
   - Default view offers Voice-First Pad + 90-second single-use UUID draft handoff (`Insert at Cursor`) + in-keyboard Refine.
   - Always includes an offline English QWERTY fallback (`ABC`), Backspace, Return, and Globe next-keyboard switcher when **Allow Full Access** is OFF.

---

## 5. Models, Credentials & Privacy

- **One-Key Google AI Studio Setup**: Entering a single `GEMINI_API_KEY` in either **Voice Settings** or **Model Settings** powers Gemini Live streaming (`gemini-transcribe-live-1`) and English Refine (`gemini-3.8-flash` via `https://generativelanguage.googleapis.com/v1beta/openai`), with strict same-vendor matching so keys never leak across vendors.
- **Additional Providers**:
  - macOS: Apple Intelligence On-Device (macOS 26+), Apple SpeechAnalyzer / Speech (offline voice), local Ollama (`127.0.0.1:11434`), OpenAI-compatible endpoints.
  - iOS: Google Gemini Live 1, Apple SpeechAnalyzer / Speech (offline voice), OpenAI-compatible Refine endpoints, LAN Ollama on Mac.
- **Security & Privacy Guarantees**:
  - API keys stored exclusively in system Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
  - First-time outbound transmission to any non-local host requires explicit user consent showing the destination host.
  - Failed connection tests never overwrite the currently active working configuration.
  - Audio stays RAM-only and is wiped immediately on stop/cancel; SmallDiff never persists user text or refinements.
  - Password / secure text fields never trigger Refine or Voice capture.

---

## 6. Deferred / Non-Goals

- Personalized writing-style fine-tuning and multi-persona tone presets (formal/casual/executive).
- Automatic weekly summaries or full-document rewriting.
- Rich-text (RTF/HTML) formatting preservation across replacements.
- iOS Proactive background suggestions (iOS focus is SayKey voice + explicit Refine).
