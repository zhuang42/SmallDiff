# SmallDiff (v0.5.2)

Inline English refinement **and** real-time mixed Chinese + English voice input & single-pass voice editing for **macOS (14+)** and **iOS (18+)** — powered end-to-end by a single **Google AI Studio (`GEMINI_API_KEY`)** key (plus optional Apple Intelligence On-Device, local Ollama, and OpenAI providers).

## What’s New in v0.5.x (Google Gemini Live Edition)

- **Inline Word Diff by Default (`INV-01`)**: Every Refine, `Minimal ↔ Native` switch, Proactive promotion, and Single-Pass Voice Edit opens immediately with inline red-strikethrough / green-highlight word diff inside the unified single-well preview (press `D` anytime to toggle `Clean`), backed by executable non-regression invariants.
- **Real-Time Streaming Voice (`gemini-transcribe-live-1`)**: Zero-dependency native Swift `URLSessionWebSocketTask` streaming (`BidiGenerateContent`) sending 100 ms 16 kHz mono PCM16 chunks with live interim captions, Manual VAD push-to-talk, automatic 88-language ZH+EN code-switching, up to 1,000 zero-cost `custom_vocabulary` terms, and automatic Zero Data Retention (`store: false`) unary fallback (`gemini-transcribe-1`).
- **Single-Pass Voice Editing (`source_text`)**: Highlight any text on macOS (or review your draft on iOS), tap **Voice Edit** (or press `⌥⇧V`), and speak an edit like *"把时间改成明天下午三点半，顺便语气客气一点"* — Gemini produces the complete revision in one pass and opens SmallDiff's inline Word Diff preview for confirmed in-place replacement with native `⌘Z` undo.
- **One Single Google AI Studio Key**: Paste your `GEMINI_API_KEY` once in either **Voice Settings** or **Model Settings** to power real-time voice (`gemini-transcribe-live-1`), ZDR batch fallback (`gemini-transcribe-1`), and English Refine (`gemini-3.8-flash`) with zero cross-vendor key leakage.
- **macOS SayKey Live Voice HUD**: Floating non-activating glass HUD triggered cleanly via global shortcut **`⌥⇧V`** (keeping the selection pill minimal and Refine-only), live waveform & dual-channel captions, Control Center **Voice & Personal Lexicon** tab, and verified caret insertion with `⌘Z` undo.
- **iOS Voice-First SayKey & Keyboard**: Real-time live streaming captions, one-tap **Voice Edit** on transcripts, Voice-First Keyboard Pad (`Tap to Speak · 按键说话`), 90-second single-use draft handoff, and offline QWERTY fallback (App Review Guideline 4.4.1).

## Checked-In Specs & Design Docs

- [Product Requirements (PRD)](docs/specs/PRD.md) · [Technical Architecture & ADRs](docs/specs/ARCHITECTURE.md) · [Non-Regression Invariants (`INV-01`–`INV-14`)](docs/specs/INVARIANTS.md)
- [Design System](DESIGN.md) · [SayKey Voice Setup](docs/SayKey-iOS.md) · [Acceptance Checklist](docs/ACCEPTANCE_CHECKLIST.md) · [SayKey Offline Eval](SayKey/README.md)

## Architecture (Monorepo)

- **`Sources/SmallDiffCore`**: Pure Swift shared core — zero-dependency `GeminiLiveTranscribeSession` WebSocket client (`BidiGenerateContent`), `CloudVoiceClient` (Gemini Transcribe 1 ZDR `store: false` + `source_text` + OpenAI `gpt-transcribe`), privacy-safe `ContextTermExtractor`, `VoiceConfigManager` with bidirectional provider-matched key sharing, `LLMClient` (Google Gemini `/v1beta/openai`, Ollama, OpenAI), lossless `WordDiffEngine`, `RefineSessionController`, and empirical macOS Proactive controller.
- **`Tests/SmallDiffCoreTests`**: Unit, live RFC 6455 loopback WebSocket (`NWProtocolWebSocket`), live TCP HTTP E2E, `INV-*` regression invariants, and 50-case Eval oracle verification.
- **`Apple/SmallDiffMac`** + **`Apple/SmallDiffMacTests`**: Native AppKit menu bar app (`NSStatusItem` + 4-tab Control Center: Status, Voice, Try It, Model), `⌥⇧R` Refine & `⌥⇧V` SayKey Voice global hotkeys, clean `[ Refine ]` pill, `VoiceHUDView` floating glass HUD, Chromium/Electron Accessibility auto-enablement, Apple Intelligence On-Device (`@Generable` single-field `revisedText`) + Ollama + Google Gemini, opt-in On-Device Proactive Suggestions (Beta), 5-point selection verification with native `⌘Z` undo, and 21 automated native CUJ snapshots.
- **`Apple/SmallDiffiOS`** + **`Apple/SmallDiffKeyboard`** + **`Apple/SmallDiffiOSTests`**: iPhone companion app (real-time Gemini Live streaming captions, single-pass **Voice Edit**, Personal Lexicon, Action Button / Shortcuts `Dictate with SayKey`, Model & Voice settings) and Custom Keyboard Extension (Voice-First Pad, offline QWERTY fallback, in-keyboard `Minimal`/`Native` Word Diff preview, atomic replacement guards) with 13 automated iOS 26 Simulator CUJ snapshots.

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
