# SmallDiff (v0.5.5)

Inline English refinement **and** real-time mixed Chinese + English voice dictation & single-pass voice editing for **macOS (14+)** and **iOS (18+)** — powered by a single **Google AI Studio (`GEMINI_API_KEY`)** key (plus 100% offline **Apple SpeechAnalyzer / SFSpeechRecognizer** voice dictation, Apple Intelligence On-Device Refine, and local Ollama).

## What’s New in v0.5.5

- **Distilled, Restrained Settings (macOS & iOS)**: Rebuilt around progressive disclosure — macOS Control Center shrinks from 4 dense tabs to **3 calm tabs (`General` · `Voice` · `Refine`)** with direct shortcut editing, hidden healthy permission banner, clean 1-key setup, a dedicated Custom Vocabulary sheet, and collapsed `Advanced` plumbing; iOS drops duplicate engine pickers, clipped preset chips, and redundant status sections into 3 crisp native inset-grouped sections.
- **Input-Box Anchored SayKey Voice HUD (`INV-02`)**: On macOS, the live SayKey Voice HUD and post-insertion toast now anchor directly above the focused input box / caret (falling back to the bottom-center of the focused window — never chasing the mouse cursor), with a pinned per-turn origin that grows upward smoothly as live captions stream in.
- **Unified `VoiceDictationSession` Interface (`INV-16`)**: Clean 4-step protocol (`start → feedPCM16 → finish / cancel`) unifying a focused 2-engine Voice Dictation lineup — **Google Gemini Transcribe Live 1** (exact engine used by Antigravity Voice Dictation, with zero brittle hidden fallback) and **Apple On-Device** (`SpeechAnalyzer` on macOS/iOS 26+, `SFSpeechRecognizer` on older OS versions) shared across **macOS and iOS**.
- **macOS Single-Key Push-to-Talk (`INV-15`)**: Hold **`Right ⌥`** (default) or **`Fn`** to dictate and release to insert at the caret with native `⌘Z` undo (`⌥⇧V` stays available as a hands-free toggle), engineered so `Left ⌥`, accidental quick taps, and modifier+key chords (`Right ⌥ + key`, `⌥⇧R`) never misfire.
- **Privacy-Safe Context Grounding (`INV-15`)**: Automatically harvests filenames, code identifiers, and technical acronyms from the active macOS window title and ±200 chars around the caret (strictly skipping password fields and stripping URLs, emails, and secrets) into Gemini's zero-cost `custom_vocabulary`.
- **Inline Word Diff by Default (`INV-01`)**: Every Refine, `Minimal ↔ Native` switch, Proactive promotion, and Single-Pass Voice Edit opens immediately with inline red-strikethrough / green-highlight word diff inside the unified single-well preview (press `D` anytime to toggle `Clean`), backed by executable non-regression invariants.
- **Single-Pass Voice Editing (`source_text`)**: Highlight any text on macOS (or review your draft on iOS) and speak an edit like *"把时间改成明天下午三点半，顺便语气客气一点"* — Gemini produces the complete revision in one pass and opens SmallDiff's inline Word Diff preview for confirmed in-place replacement with native `⌘Z` undo.
- **One Single Google AI Studio Key (`INV-07`)**: Paste your `GEMINI_API_KEY` once in either **Voice Settings** or **Model Settings** to power real-time voice (`gemini-transcribe-live-1`) and English Refine (`gemini-3.8-flash`) with zero cross-vendor key leakage.

## Checked-In Specs & Design Docs

- [Product Requirements (PRD)](docs/specs/PRD.md) · [Technical Architecture & ADRs](docs/specs/ARCHITECTURE.md) · [Non-Regression Invariants (`INV-01`–`INV-16`)](docs/specs/INVARIANTS.md)
- [Design System](DESIGN.md) · [SayKey Voice Setup](docs/SayKey-iOS.md) · [Acceptance Checklist](docs/ACCEPTANCE_CHECKLIST.md) · [SayKey Offline Eval](SayKey/README.md)

## Architecture (Monorepo)

- **`Sources/SmallDiffCore`**: Pure Swift shared core — unified `VoiceDictationSession` / `VoiceDictationProvider`, zero-dependency `GeminiLiveTranscribeSession` WebSocket client (`BidiGenerateContent`), deterministic `PushToTalkStateMachine`, privacy-safe `ContextTermExtractor`, `VoiceConfigManager` with bidirectional provider-matched key sharing, `LLMClient` (Google Gemini `/v1beta/openai`, Ollama, OpenAI), lossless `WordDiffEngine`, `RefineSessionController`, and empirical macOS Proactive controller.
- **`Tests/SmallDiffCoreTests`**: Unit, live RFC 6455 loopback WebSocket (`NWProtocolWebSocket`), live TCP HTTP E2E, `INV-01`–`INV-16` regression invariants, and 50-case Eval oracle verification.
- **`Apple/SharedVoice`**: Cross-platform `AppleOnDeviceDictationSession` (`SpeechAnalyzer` on macOS/iOS 26+ and `SFSpeechRecognizer` on macOS 14–25 / iOS 18–25) shared cleanly by `SmallDiffMac` and `SmallDiffiOS`.
- **`Apple/SmallDiffMac`** + **`Apple/SmallDiffMacTests`**: Native AppKit menu bar app (`NSStatusItem` + 4-tab Control Center: Status, Voice, Try It, Model), `Hold Right ⌥` / `Hold Fn` Push-to-Talk + `⌥⇧R` Refine & `⌥⇧V` SayKey Voice global hotkeys, clean `[ Refine ]` pill, `VoiceHUDView` floating glass HUD, Chromium/Electron Accessibility auto-enablement, Apple Intelligence On-Device (`@Generable` single-field `revisedText`) + Ollama + Google Gemini, opt-in On-Device Proactive Suggestions (Beta), 5-point selection verification with native `⌘Z` undo, and 21 automated native CUJ snapshots.
- **`Apple/SmallDiffiOS`** + **`Apple/SmallDiffKeyboard`** + **`Apple/SmallDiffiOSTests`**: iPhone companion app (real-time Gemini Live streaming + Apple On-Device `SpeechAnalyzer`, single-pass **Voice Edit**, Personal Lexicon, Action Button / Shortcuts `Dictate with SayKey`, Model & Voice settings) and Custom Keyboard Extension (Voice-First Pad, offline QWERTY fallback, in-keyboard `Minimal`/`Native` Word Diff preview, atomic replacement guards) with 13 automated iOS 26 Simulator CUJ snapshots.

## Install Latest macOS Beta (One Command)

Every green build on `main` automatically publishes an ad-hoc signed `SmallDiff-macOS-beta.zip` to the rolling [`mac-beta`](https://github.com/zhuang42/SmallDiff/releases/tag/mac-beta) prerelease.

```bash
curl -fsSL https://raw.githubusercontent.com/zhuang42/SmallDiff/main/scripts/install-mac-beta.sh | bash
```

## Local Development (macOS / Xcode)

```bash
# 1. Run shared Swift core tests (including live loopback WebSocket & HTTP E2E tests)
swift test

# 2. Verify the 50-case evaluation oracle
swift run SmallDiffEval --dry-run --dataset Evals/smalldiff_eval_v1.json

# 3. Generate Xcode project
brew install xcodegen
cd Apple && xcodegen generate
open SmallDiff.xcodeproj
```

- **macOS target (`SmallDiffMac`)**: Runs non-sandboxed for macOS Accessibility (`TextEdit`, `Chrome`, `Antigravity` / Electron apps) and Microphone access (`NSMicrophoneUsageDescription`).
- **iOS targets (`SmallDiffiOS` + `SmallDiffKeyboard`)**: Select your Apple Development Team in Xcode's Signing & Capabilities tab for both targets before deploying to an iPhone.
- **Google AI Studio Key**: Get a free-tier or paid API key from Google AI Studio and paste it once in **Voice** or **Model** Settings (`gemini-transcribe-live-1` + `gemini-3.8-flash`).
