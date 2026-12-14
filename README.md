# SmallDiff (v0.1)

Inline English refinement for **macOS (14+)** and **iOS (18+)** — select text in your original app, preview the minimal edit or word-level diff, and confirm to replace in-place while preserving your tone and meaning.

## SayKey for iPhone

Open the **SayKey** tab to dictate on device in English or Mandarin, review the transcript and share a 30-second text draft with the existing SmallDiff keyboard. Tap **Voice draft → Insert at Cursor** to insert once. Select English text and use **Refine** separately. The keyboard needs Allow Full Access for one-time insertion. Manual Copy remains available.

[Setup, limits and device tests](docs/SayKey-iOS.md) · [SayKey design and offline evaluation](SayKey/README.md)

## Architecture (Monorepo)

- **`Sources/SmallDiffCore`**: Pure Swift shared core (prompt builder, structured JSON response parser, lossless word-level diff engine, Ollama & OpenAI-compatible HTTP client with model discovery, external endpoint trust/consent classifier, single-flight/cancellable session state machine, atomic config manager).
- **`Tests/SmallDiffCoreTests`**: Unit tests + live loopback TCP HTTP server end-to-end tests.
- **`Apple/SmallDiffMac`** + **`Apple/SmallDiffMacTests`**: Native AppKit menu bar app (`NSStatusItem` with custom vector template icon + Control Center window with Overview, live Try It Playground, and Model Settings), automatic **Apple Intelligence On-Device** default on macOS 26+ (or **Local Ollama** `gemma4:e4b` on macOS 14–15), Launch at Login (`SMAppService`), global `⌥⇧R` shortcut, Accessibility observer (TextEdit, Chrome, Electron apps), password-field guards, non-activating floating `Refine` pill & Preview/Diff panel with scoped `Enter`/`Esc` interception, 5-point selection fingerprint verification with native `⌘Z` undo, Keychain storage.
- **`Apple/SmallDiffiOS`** + **`Apple/SmallDiffKeyboard`** + **`Apple/SmallDiffiOSTests`**: iPhone companion app (custom icon, keyboard setup guide, model settings, TN3179 foreground Local Network probe, App Group + Keychain sharing) and Custom Keyboard Extension (full offline English QWERTY compliant with App Review Guideline 4.4.1, in-keyboard Refine/Diff/Looks good preview, `UITextDocumentProxy` staleness guard & atomic selection replacement).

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
