---
name: SmallDiff
description: Native Apple macOS & iOS inline English refinement — system-native colors, Passive/Proactive triggers, and Minimal/Native copy-edit clarity.
colors:
  system-tint-dark: "#0A84FF"
  system-tint-light: "#007AFF"
  system-tint-wash-dark: "rgba(10, 132, 255, 0.16)"
  system-tint-wash-light: "rgba(0, 122, 255, 0.12)"
  diff-insert-dark: "#30D158"
  diff-insert-light: "#248A3D"
  diff-insert-bg-dark: "rgba(48, 209, 88, 0.16)"
  diff-insert-bg-light: "rgba(36, 138, 61, 0.12)"
  diff-delete-dark: "#FF453A"
  diff-delete-light: "#D70015"
  diff-delete-bg-dark: "rgba(255, 69, 58, 0.15)"
  diff-delete-bg-light: "rgba(215, 0, 21, 0.10)"
  caution-orange-dark: "#FF9F0A"
  caution-orange-light: "#C93400"
  surface-window-dark: "#1C1C1E"
  surface-group-dark: "#2C2C2E"
  surface-window-light: "#F2F2F7"
  surface-group-light: "#FFFFFF"
typography:
  title:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Display, sans-serif"
    fontSize: "17px"
    fontWeight: 600
    lineHeight: 1.25
    letterSpacing: "-0.015em"
  body:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, sans-serif"
    fontSize: "13px"
    fontWeight: 400
    lineHeight: 1.5
  preview-prose:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, sans-serif"
    fontSize: "13.5px"
    fontWeight: 400
    lineHeight: 1.55
  label:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, sans-serif"
    fontSize: "11px"
    fontWeight: 500
    lineHeight: 1.3
  keycap-mono:
    fontFamily: "SF Mono, ui-monospace, Menlo, monospace"
    fontSize: "11px"
    fontWeight: 500
    lineHeight: 1.2
rounded:
  keycap: "5px"
  diff-pill: "4px"
  control: "8px"
  panel: "14px"
  pill: "999px"
spacing:
  xs: "4px"
  sm: "8px"
  md: "12px"
  lg: "16px"
  xl: "20px"
components:
  refine-pill:
    backgroundColor: "{colors.surface-group-dark}"
    rounded: "{rounded.pill}"
    padding: "5px 11px"
    height: "30px"
  preview-popover:
    backgroundColor: "{colors.surface-group-dark}"
    rounded: "{rounded.panel}"
    padding: "14px"
    width: "392px"
  button-primary:
    backgroundColor: "{colors.system-tint-dark}"
    textColor: "#FFFFFF"
    rounded: "7px"
    padding: "5px 10px"
  diff-insert:
    backgroundColor: "{colors.diff-insert-bg-dark}"
    textColor: "{colors.diff-insert-dark}"
    rounded: "{rounded.diff-pill}"
    padding: "1px 4px"
  diff-delete:
    backgroundColor: "{colors.diff-delete-bg-dark}"
    textColor: "{colors.diff-delete-dark}"
    rounded: "{rounded.diff-pill}"
    padding: "1px 4px"
---

# Design System: SmallDiff

## Overview

**Creative North Star: "Native Apple Writing Instrument"**

SmallDiff is an **Operate-mode** utility built to feel indistinguishable from a built-in macOS and iOS system tool. Every interactive control uses Apple's native system accent (`Color.accentColor` / `.tint` — System Blue by default, adapting automatically to the user's macOS Accent Color setting), semantic system surfaces, and native vibrancy materials (`.regularMaterial` / iOS 26 Liquid Glass).

Instead of decorative brand chrome, SmallDiff's craft lives in **restraint, clarity, and instant editorial comparison**:
- Zero duplicate hero banners or card-inside-card clutter in settings windows.
- One clear primary CTA per screen, with troubleshooting tucked cleanly into progressive disclosure.
- A unified, fixed-width (`392pt`) floating popover with a **rock-solid 3-zone anatomy** (`24pt` header · `minHeight: 78pt` inset content well · `28pt` footer) and **session-pinned anchor geometry** so transitioning across `.loading` → `.looksGood` / `.refined` / `.error` produces zero layout jump and zero cursor drift.
- Bridges **Minimal** (surgical 1–2 word diffs) and **Native** (full-sentence Chinglish → local English rewrites), with `⌥⇧R` current-sentence grab when no text is highlighted (and Proactive auto-pause gated behind Eval accuracy thresholds).

**Key Characteristics:**
- **100% iOS & macOS System Color Parity:** `.tint` (`#0A84FF` Dark / `#007AFF` Light) drives every primary button, active control, and app icon diff bar; `.green`, `.red`, and `.orange` carry strict semantic meaning only.
- **Unified 3-Zone Popover & Keyboard Anatomy:** `.loading`, `.looksGood`, `.refined`, `.error`, and `.awaitingExternalConsent` all share the exact same header, inset surface well, and bottom footer slot (`Cancel`, `Done`, `Replace` never jump between rows).
- **Session-Pinned Popover Anchoring:** Captures selection bounds (or pill/cursor fallback) ONCE per session and pins the anchor edge across height changes so switching `Minimal ↔ Native` or toggling `Diff` never teleports the popover.
- **Keyboard-First Muscle Memory:** `⌥⇧R` Refine (selection or current sentence) · `N` toggle Minimal/Native · `D` toggle Diff · `↩` Replace / Done · `Esc` Cancel · `⌘Z` Undo.

## Colors

Pure Apple semantic system colors across both Light and Dark appearances — zero hard-coded non-system accents on controls.

### Primary (Interactive)
- **System Accent (`.tint` / `Color.accentColor`)** (`#0A84FF` Dark / `#007AFF` Light): Primary actions (`Replace`, `Refine`, `Enable Accessibility`, active tab, toggles) and the SmallDiff app icon highlight bar. Automatically respects user's macOS Accent Color preference.

### Semantic (Diff & Status)
- **System Green (`.green`)** (`#30D158` Dark / `#248A3D` Light): Word-diff insertions (tinted pill `12–16%` fill + medium weight), `Looks good`, `Ready`, and `On-Device` privacy verification.
- **System Red (`.red`)** (`#FF453A` Dark / `#D70015` Light): Word-diff deletions (always paired with strikethrough + subtle `10–14%` fill) and failure states.
- **System Orange (`.orange`)** (`#FF9F0A` Dark / `#C93400` Light): Accessibility permission needed, Full Access Off, and stale selection lockout.

### Neutral
- **Native System Materials & Semantic Surfaces** (`windowBackgroundColor`, `controlBackgroundColor`, `.regularMaterial` on macOS; `systemGroupedBackground`, `secondarySystemGroupedBackground`, Liquid Glass `.clear` on iOS).

### Named Rules
- **The System-Native Rule.** Interactive controls always use Apple's semantic `.tint` (`Color.accentColor`); green, red, and orange are reserved strictly for diff markup and system status, never competing as primary button colors.
- **The Non-Color Cue Rule.** Deletions always pair red with strikethrough; insertions pair green with rounded highlight fills; warnings pair orange with SF Symbols and explicit text.
- **The Zero-Jump Popover Rule.** Every popover state AND the floating SayKey `VoiceHUDView` share the exact same `392pt` width, `24pt` header, `minHeight: 78pt` inset well, `28pt` footer, and session-pinned anchor coordinates.
- **The Single-Style Inline-Diff-First Rule (`INV-01`).** Both `Minimal` and `Native` share the exact same single inset text well without a redundant stacked "Original" card. When edits exist, **inline word diff (`showDiff == true`, red strikethrough deletions + green highlighted insertions) is shown immediately by default** so the user sees every edit in one glance; clicking `Clean` (`D`) toggles to plain revised text, and switching `Minimal ↔ Native` (`N`) preserves the active session's Diff/Clean toggle.

## Typography

**UI & Prose Font:** Native San Francisco (`SF Pro Text` / `SF Pro Display`), respecting Dynamic Type styles on iOS. **Technical / Keycap Font:** `SF Mono` strictly for keyboard shortcuts (`⌥⇧R`, `⌥⇧V`, `N`, `D`, `↩`, `Esc`), code identifiers (`retry_count`), URLs, and latency readouts (`310 ms`).

### Hierarchy
- **Window / Section Heading** (Semibold, 15–17pt macOS / `.headline` iOS)
- **Preview Prose** (Regular, 13.5pt macOS / 15pt iOS keyboard, 1.55 line-height): Clean reading rhythm for both 1-word fixes and full-sentence Native rewrites.
- **Control Label** (Medium, 12–13pt macOS / `.subheadline` iOS)
- **Meta / Keycap** (Medium, 10–11pt, tabular numerals, `SF Mono` for keycaps)

## Layout

- **Floating Refine Pill (Passive):** `30pt` tall translucent single-action capsule (`SmallDiffMark` + `Refine`), `6pt` near selection — zero secondary icon clutter; SayKey Voice is strictly shortcut-driven (`⌥⇧V`).
- **Floating Preview Popover & Voice HUD:** Fixed `392pt` width (`14pt` padding), `24pt` top header (`Minimal | Native` + `×`, or Voice engine badge + mode), unified inset content well (`minHeight: 78pt`, scroll cap `216pt`), `28pt` single-row action footer (`Clean/Diff [D]` or `Try Native [N]` left; `Cancel` + System Blue `Replace ↩` / `Done ↩` / `Apply Edit ↩` right).
- **macOS Control Center:** Distilled `540×468pt` window, unified 3-tab header (`General` · `Voice` · `Refine`), conditional Accessibility alert (hidden when healthy), single crisp `Right ⌥` Voice badge matching `⌥ ⇧ R`, `Try It` modal sheet, collapsed `Advanced` disclosure containing `Adaptive Vocabulary` (with inspectable learned-terms sheet) plus URL/Model/Consents, and consistent pinned `.bar` footers on `Voice` and `Refine`.
- **iOS Companion & Keyboard:** Native `List(.insetGrouped)` with **SayKey** real-time live streaming captions, distilled 3-section `Settings` and `SayKey Voice` screens (single engine picker, zero clipped preset strips, `Adaptive Vocabulary` + inspectable `Learned Terms` tucked inside collapsed `Advanced`), `44×44pt` touch targets, Voice-First Keyboard Pad (`Tap to Speak · 按键说话`), offline English QWERTY fallback (`ABC`), persistent `Minimal | Native` switch, uniform `144pt` inset preview well (`showDiff == true` by default), and fixed `32pt` footer bar (no iOS Proactive).

## Elevation & Depth

- **Window Interiors:** Flat tonal layering (`windowBackground` → inset `controlBackground` with hairline separators). Zero drop shadows inside regular windows.
- **Floating Surfaces:** Native `.regularMaterial` vibrancy + soft ambient shadow (`0 6px 16px rgba(0,0,0,0.22)` for popovers/Voice HUD, `0 2px 7px rgba(0,0,0,0.16)` for pills/chips) + `0.8pt` hairline edge rim.

## Shapes

- **Pills & Status Chips:** Full capsule (`999px`).
- **Floating Popover & Voice HUD:** Continuous `14px` macOS corner radius.
- **Grouped Cards:** Continuous `11px` radius (`16px` on iOS inset grouped containers).
- **Inset Prose Well:** Continuous `10px` radius with `0.75pt` hairline border.
- **Buttons, Keycaps, Diff Pills:** `7px` buttons (`26pt` minHeight in popover), `4px` keycaps, `4px` inline diff pills.

## Components

### Signature Component: Unified Editorial Preview (`Minimal` ↔ `Native`)
- **Inline Word Diff by Default (`INV-01`):** Both `Minimal` and `Native` open directly with inline red-strikethrough deletions and green-highlight insertions inside the single `78pt+` inset well — delivering immediate SmallDiff clarity without a redundant double-stacked "Original" card. Pressing `D` (`Clean`) toggles to clean plain text and back, and switching `Minimal ↔ Native` (`N`) preserves the user's toggle within the session.
- **Minimal ↔ Native bridge:** When `Minimal` finds no grammar issues, `Looks good` renders inside the same `78pt` inset well with a one-click **`Try Native [N]`** button in the footer.

### SayKey Live Voice HUD (macOS Global Shortcut `⌥⇧V`)
- Non-activating `392pt` glass panel matching `PreviewPopoverView` width 1:1 so **Single-Pass Voice Edit → Word Diff** transitions smoothly with zero horizontal jump.
- Live dual-channel captions (solid finalized prose + muted italic interim hypothesis), audio level waveform, and explicit `Apply Edit ↩` / `Done ↩` / `Cancel Esc` footer.

### Proactive Suggestion Chip (macOS Opt-In Beta)
- Grounded in real keystroke & HCI studies: `1.0s` pause after sentence-ending punctuation (`.`, `?`, `!`), `2.2s` pause for unpunctuated chat sentences, `1.2s` post-deletion cooldown, `14s` silent auto-fadeout.
- Read-only Accessibility probe (never mutates caret or selection while typing), zero keylogging, strictly on-device (`Apple Intelligence` or loopback Ollama only), automatically excludes terminals, IDEs, password managers, code syntax, URLs, and Low Power Mode.
- Pre-computes silently off-screen and floats a translucent `32pt` capsule (`SmallDiffMark` + 1-line truncated preview + `×`) ONLY when a meaningful improvement passes the significance filter — never shows spinners or "Looks good".
- Vanishes in `<50ms` when the user keeps typing; clicking the chip or pressing `⌥⇧R` selects the sentence atomically and promotes the pre-computed result into the unified Preview Popover (`showDiff == true`) in `0ms`.

## Do's and Don'ts

### Do:
- **Do** use native Apple `.tint` (`Color.accentColor`) for all interactive buttons, segmented controls, and toggles on both macOS and iOS.
- **Do** show inline word diff (`showDiff == true`) by default inside the single unified inset well for both `Minimal` and `Native` (and Voice Edit / Proactive promotions), with `Clean (D)` always one keystroke away.
- **Do** offer a one-click **`Try Native (N)`** action right inside the `Looks good` state when Minimal finds no grammar errors — bridging the exact Chinglish pain point.
- **Do** keep macOS `Proactive` strictly opt-in and on-device only, and dismiss proactive chips immediately on any keystroke.

### Don't:
- **Don't** silently reset `showDiff` back to `false` on new previews or `Minimal ↔ Native` switches.
- **Don't** silently auto-replace text without user confirmation, even in Proactive or Voice Edit mode.
- **Don't** interrupt typing with loading spinners, "Looks good" notifications, or selection mutations in Proactive mode.
- **Don't** use custom non-system accent colors on native Apple buttons or duplicate the app header as a second hero card.
