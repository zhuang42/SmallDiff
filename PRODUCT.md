# Product

<!-- impeccable:product-schema 1 -->

## Platform

adaptive

## Users

- **Bilingual knowledge workers & engineers (primary):** Native Chinese / non-native English writers drafting Slack messages, PR comments, emails, Chrome textareas, TextEdit notes, and iPhone Messages/Notes who want both fast typo/grammar fixes and idiomatic, natural local English rewrites when phrasing sounds like literal translation ("Chinglish").
- **Privacy-conscious Apple Silicon users:** Mac M2+ and iPhone users who prefer on-device models (Apple Intelligence FoundationModels or local Ollama) and strict non-password, zero-retention boundaries.

## Product Purpose

SmallDiff refines English writing right inside the user's original app, previewing edits cleanly and replacing in-place only after confirmation (`Enter` / tap `Replace`, with `⌘Z` native undo). It balances quiet minimalism with real bilingual usefulness through two clean axes:

1. **Trigger Mode — `Passive` (macOS + iOS) vs `Proactive` (macOS opt-in Beta):**
   - **Passive (default on macOS & iOS):** Stays completely invisible until the user explicitly selects text and clicks `Refine` (or presses `⌥⇧R` on macOS).
   - **Proactive (macOS opt-in, strictly on-device):** Grounded in empirical keystroke & HCI diary studies (Fuchs & Krivokapić 2016; Barkaoui 2019; Zhang et al. 2026). Uses zero-keylogging pause timing (`1.0s` after sentence-final `.`/`?`/`!`, `2.2s` after unpunctuated chat drafts, `1.2s` post-deletion cooldown) + read-only Accessibility inspection + local prefilter (excludes terminals, IDEs, password managers, code, URLs, and Low Power Mode). Runs silently on-device (`Apple Intelligence` or loopback Ollama only) and floats a peripheral `ProactiveChipView` ONLY when a genuine improvement passes the post-LLM significance filter (never shows spinners or "Looks good", never mutates selection while typing, vanishes instantly on the next keystroke or auto-fades in `14s`). Clicking the chip or pressing `⌥⇧R` promotes the pre-computed edit into the unified Preview Popover in `0ms`.
2. **Refinement Style — `Minimal` vs `Native`:**
   - **Minimal:** Surgical fix for spelling, grammar, and broken collocations only — preserves personal tone, certainty (`might`, `probably`), line breaks, numbers, URLs, and code identifiers (`retry_count`). Returns `Looks good` when already natural.
   - **Native (Local English):** Rewrites stiff or literal "Chinglish" phrasing (e.g., *"when you are convenient"*, *"help me check"*, *"open the light"*) into natural, idiomatic local English — even when a full-sentence restructure is needed — while still preserving core meaning, certainty, URLs, numbers, and code identifiers (`retry_count`) and never answering questions inside the text. Both styles share one clean preview surface (`Clean` by default, `D` toggles inline word diff, `N` switches style).

## Positioning

Unlike intrusive grammar suites that clutter editors with squiggles or flatten every sentence into corporate boilerplate, SmallDiff respects Apple's native UI language, runs on-device, never silently overwrites text, and understands the real bilingual gap between "grammatically valid" and "sounds genuinely local."

## Operating Context

- **macOS (14+, primary acceptance: TextEdit plain text, Chrome `<textarea>`, plus Safari, Notes, Slack/Electron):** Menu bar utility (`LSUIElement`) with non-activating floating `Refine` pill, opt-in on-device Proactive suggestion chip, and unified Preview/Diff popover (`D` toggle Diff, `N` switch Minimal/Native, `↩` Replace, `Esc` Cancel, `⌘Z` native undo, `⌥⇧R` manual refine / promote Proactive chip).
- **iOS (18+, primary acceptance: iPhone Notes, Messages draft):** Companion app with **SayKey** on-device voice dictation (English / Mandarin → 30-second draft handoff) + setup/model config, paired with the Custom Keyboard Extension (`SmallDiffKeyboard`) for one-tap voice draft insertion and Passive `Minimal` / `Native` + `Diff` selection refine (no iOS Proactive).

## Capabilities and Constraints

- **Privacy & safety invariants:** Editable, non-password fields only; never silently overwrite without confirmation; single-flight cancellable requests discarding late responses; disable `Replace` when selection/sentence/field changes (never blind paste); Keychain API key storage; explicit consent before any external cloud call; Proactive strictly locked to on-device/loopback endpoints (never sends silent traffic to cloud APIs) with one-way hash dedupe only; failed connection tests never switch active service; zero persistence of user text.
- **Model constraints:** Mac supports Apple Intelligence On-Device (macOS 26+), local Ollama (default `gemma4:e4b`), and OpenAI-compatible APIs. iPhone supports OpenAI-compatible APIs and LAN-reachable Mac Ollama (no on-device phone model in v0.1).
- **iOS App Review Guideline 4.4.1:** Custom keyboard remains a complete offline English QWERTY keyboard when `Allow Full Access` is OFF.
- **Beta distribution constraint:** macOS beta builds are ad-hoc signed on GitHub Actions `macos-26`; upgrades auto-clear stale TCC entries unless a stable local signing identity is present.

## Brand Commitments

- **Name:** SmallDiff
- **Iconography:** Deep midnight-slate squircle app icon (`AppIcon.appiconset`) with three typographic lines, a highlighted diff segment, and a 4-point spark, mirrored by a monochrome vector template menu bar mark (`SmallDiffMenuBarIcon.swift`).
- **System Color Alignment:** UI controls strictly follow native Apple iOS & macOS system colors (system `.tint` / `Color.accentColor` blue for interactive controls, semantic system green/red/orange for diff and status) so the app feels indistinguishable from a built-in Apple instrument.

## Evidence on Hand

- Live macOS beta (`v0.1.2`, commit `5840b96`) verified end-to-end on Apple Silicon Mac M2 (macOS 26) and GitHub Actions `macos-26` CI.
- Canonical evaluation sentences:
  - Minimal spelling: `"I’ll probally miss standup today."` → `"I’ll probably miss standup today."`
  - Minimal grammar + code: `"Can you explain me why retry_count is 3?"` → `"Can you explain to me why retry_count is 3?"`
  - Already natural: `"I might need another day."` → `Looks good`
  - Native (Chinglish → Local): `"Sorry to trouble you, can you help me check this PR when you are convenient?"` → `"Sorry to bother you — could you take a look at this PR when you get a chance?"`
  - Native (Chinglish → Local): `"This feature has a very big influence on our schedule, we should discuss it as soon as possible."` → `"This feature could have a big impact on our timeline — let's talk it through ASAP."`

## Product Principles

1. **Zero silent overwrites:** Whether Passive or Proactive, the user always sees the edit and explicitly confirms replacement.
2. **Minimal by default, Native on demand (or as default):** Never over-rewrite simple typos, yet effortlessly turn Chinglish into idiomatic local English with one keystroke (`N`).
3. **100% Native Apple OS citizen:** Use native iOS/macOS system colors, materials, typography, and controls everywhere.
4. **On-device first, fail closed:** Keep Proactive fast and private on-device; never blind-paste or store user text.

## Accessibility & Inclusion

- First-class Dark Mode and Light Mode using semantic Apple system colors exclusively.
- Dynamic Type and minimum 44×44 pt touch targets on iOS.
- Pair every semantic color (green insertion, red deletion, orange warning) with non-color cues (strikethrough, highlight fill, icons, labels).
- Respect Reduce Motion with subtle crossfades.
