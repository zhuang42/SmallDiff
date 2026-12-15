# SmallDiff (v0.5.6)

Inline English refinement **and** real-time mixed Chinese + English voice dictation & single-pass voice editing for **macOS (14+)** and **iOS (18+)** — powered by a single **Google AI Studio (`GEMINI_API_KEY`)** key (plus 100% offline **Apple DictationTranscriber / SFSpeechRecognizer** voice dictation, Apple Intelligence On-Device Refine, and local Ollama).

## What’s New in v0.5.6

- **Zero-Config Local Adaptive Vocabulary (`INV-17`)**: SayKey now manages its own local rolling vocabulary automatically — zero manual vocabulary list to maintain. On macOS, a bounded (`≤ 35 ms`) Accessibility scan harvests terms from the active window, open document siblings, focused input, and non-concealed clipboard in RAM via Apple's on-device **`NLTagger(.nameType)`** + structural code-token extractor, discarding raw prose immediately (zero screenshots, zero Screen Recording permission, strict password/banking exclusion).
- **Passive Post-Dictation Self-Learning (`NLTokenizer`)**: When you fix a misheard name or technical term after dictation (e.g. `"Say Key" → "SayKey"`, `"蓝周" → "蓝舟"`), SayKey quietly learns the corrected short term locally and prioritizes it in future sessions.
- **Context-Aware Ranking for Both Google & Apple**: Ranks up to 20,000+ local entries by live-screen match, user corrections, active app (`bundleID`) & workspace affinity, and smooth frecency — feeding the exact optimal top subset to **Google Gemini Live 1** (`1,000` free slots) and **Apple On-Device** (`DictationTranscriber` `AnalysisContext.contextualStrings` + `SFSpeechRecognizer`, `100` slots).
- **Distilled Settings & Single Voice Shortcut**: Removed manual `Custom Vocabulary` clutter from main `Voice` screens (tucking `Adaptive Vocabulary` + an inspectable/deletable **Learned Terms** view cleanly inside collapsed `Advanced`), and simplified macOS `General` to a single clean **`Right ⌥`** Push-to-Talk badge matching **`⌥ ⇧ R`**.
- **Input-Box Anchored SayKey Voice HUD (`INV-02`)**: Live SayKey Voice HUD and post-insertion toast anchor directly above the focused input box / caret (never chasing the mouse cursor), with a pinned per-turn origin.
- **Inline Word Diff by Default (`INV-01`)**: Every Refine, `Minimal ↔ Native` switch, Proactive promotion, and Single-Pass Voice Edit opens with inline red-strikethrough / green-highlight word diff inside the unified single-well preview.

## Checked-In Specs & Design Docs

- [Product Requirements (PRD)](docs/specs/PRD.md) · [Technical Architecture & ADRs](docs/specs/ARCHITECTURE.md) · [Non-Regression Invariants (`INV-01`–`INV-17`)](docs/specs/INVARIANTS.md)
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
