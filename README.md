# SmallDiff (v0.3)

Inline English refinement for **macOS (14+)** and **iOS (18+)** — select text in your original app, preview clean `Minimal` or `Native` edits (with inline word-level diff on `D`), and confirm to replace in-place while preserving your tone and meaning.

## SayKey for iPhone

Open the **SayKey** tab to dictate on device in English or Mandarin, review the transcript and share a 30-second text draft with the existing SmallDiff keyboard. Tap **Voice draft → Insert at Cursor** to insert once. Select English text and use **Refine** separately. The keyboard needs Allow Full Access for one-time insertion. Manual Copy remains available.

[Setup, limits and device tests](docs/SayKey-iOS.md) · [SayKey design and offline evaluation](SayKey/README.md)

## Architecture (Monorepo)

- **`Sources/SmallDiffCore`**: Pure Swift shared core (prompt builder for `Minimal` and `Native` styles, structured JSON response parser, lossless word-level diff engine, sentence extractor, empirical macOS Proactive prefilter + significance filter + silent-unless-helpful controller, Ollama & OpenAI-compatible HTTP client with model discovery, external endpoint trust/consent classifier, single-flight/cancellable session state machine, atomic config manager).
- **`Tests/SmallDiffCoreTests`**: Unit tests (including Proactive prefilter, significance, privacy & controller tests) + live loopback TCP HTTP server end-to-end tests + 48-case eval oracle validation.
- **`Apple/SmallDiffMac`** + **`Apple/SmallDiffMacTests`**: Native AppKit menu bar app (`NSStatusItem` with custom vector template icon + Control Center window with Status, live Try It Workbench, and Model Settings), automatic **Apple Intelligence On-Device** default on macOS 26+ (or **Local Ollama** `gemma4:e4b` on macOS 14–15), Launch at Login (`SMAppService`), global `⌥⇧R` shortcut (selection, current sentence, or 0ms Proactive chip promotion), opt-in **On-Device Proactive Suggestions (Beta)** with read-only Accessibility probing and zero-keylogging pause timing (`1.0s` sentence-end / `2.2s` idle / `1.2s` post-deletion cooldown / `14s` auto-fadeout), password-field guards, unified 3-zone Preview/Diff popover with session-pinned anchoring, 5-point selection fingerprint verification with native `⌘Z` undo, and Keychain storage.
- **`Apple/SmallDiffiOS`** + **`Apple/SmallDiffKeyboard`** + **`Apple/SmallDiffiOSTests`**: iPhone companion app (**SayKey** on-device voice dictation, keyboard setup guide, model settings, TN3179 foreground Local Network probe, App Group + Keychain sharing) and Custom Keyboard Extension (full offline English QWERTY compliant with App Review Guideline 4.4.1, one-tap SayKey voice draft insertion, in-keyboard `Minimal`/`Native` Refine/Diff/Looks good preview, `UITextDocumentProxy` staleness guard & atomic selection replacement).

## Install Latest macOS Beta (One Command)

Every green build on `main` automatically publishes an ad-hoc signed `SmallDiff-macOS-beta.zip` to the rolling [`mac-beta`](https://github.com/zhuang42/SmallDiff/releases/tag/mac-beta) prerelease.

Install or update directly on your Mac:

```bash
curl -fsSL https://raw.githubusercontent.com/zhuang42/SmallDiff/main/scripts/install-mac-beta.sh | bash
```

## Local Development (macOS / Xcode)

```bash
# 1. Run shared Swift core tests (including live loopback HTTP E2E tests)
swift test

# 2. Generate Xcode project
brew install xcodegen
cd Apple && xcodegen generate
open SmallDiff.xcodeproj
```

- **macOS target (`SmallDiffMac`)**: Runs non-sandboxed for macOS Accessibility (`TextEdit` plain text & `Chrome` `<textarea>`).
- **iOS targets (`SmallDiffiOS` + `SmallDiffKeyboard`)**: Select your Apple Development Team in Xcode's Signing & Capabilities tab for both targets before deploying to an iPhone.
- **LAN Ollama from iPhone**: Start Ollama on your Mac bound to LAN (`OLLAMA_HOST=0.0.0.0:11434 ollama serve`), then run `Test & Save` inside the iPhone SmallDiff app to trigger iOS's Local Network permission prompt.

See [`docs/ACCEPTANCE_CHECKLIST.md`](docs/ACCEPTANCE_CHECKLIST.md) for the complete real-device verification checklist.
