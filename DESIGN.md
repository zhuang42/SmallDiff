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
    padding: "12px 14px"
    width: "388px"
  button-primary:
    backgroundColor: "{colors.system-tint-dark}"
    textColor: "#FFFFFF"
    rounded: "{rounded.control}"
    padding: "5px 11px"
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
- A unified, fixed-width (`388pt`) floating popover that effortlessly bridges **Minimal** (surgical 1–2 word diffs) and **Native** (full-sentence Chinglish → local English rewrites), and supports both **Passive** (selection-triggered) and **Proactive** (pause-triggered auto-suggestion) workflows without ever silently overwriting the user's words.

**Key Characteristics:**
- **100% iOS & macOS System Color Parity:** `.tint` (`#0A84FF` Dark / `#007AFF` Light) drives every primary button and active control; `.green`, `.red`, and `.orange` carry strict semantic meaning only.
- **Two Orthogonal, Effortless Modes:** `Trigger` (`Passive` / `Proactive`) controls *when* SmallDiff speaks; `Style` (`Minimal` / `Native`) controls *how deeply* it edits — and `Minimal | Native` is toggleable live right inside any Preview Popover (`N` key).
- **Non-Intrusive Proactive UX:** In Proactive mode, SmallDiff stays invisible while typing or when a sentence already reads well, floats a compact pre-computed suggestion card only after a natural pause when an improvement exists, and vanishes instantaneously the moment the user types another character.
- **Keyboard-First Muscle Memory:** `⌥⇧R` Refine · `N` toggle Minimal/Native · `D` toggle Diff · `↩` Replace · `Esc` Dismiss · `⌘Z` Undo.

## Colors

Pure Apple semantic system colors across both Light and Dark appearances — zero hard-coded non-system accents on controls.

### Primary (Interactive)
- **System Accent (`.tint` / `Color.accentColor`)** (`#0A84FF` Dark / `#007AFF` Light): Primary actions (`Replace`, `Refine`, `Enable Accessibility`, active tab, toggles). Automatically respects user's macOS Accent Color preference.

### Semantic (Diff & Status)
- **System Green (`.green`)** (`#30D158` Dark / `#248A3D` Light): Word-diff insertions (tinted pill `12–16%` fill + medium weight), `Looks good`, `Ready`, and `On-Device` privacy verification.
- **System Red (`.red`)** (`#FF453A` Dark / `#D70015` Light): Word-diff deletions (always paired with strikethrough + subtle `10–15%` fill) and failure states.
- **System Orange (`.orange`)** (`#FF9F0A` Dark / `#C93400` Light): Accessibility permission needed, Full Access Off, stale selection lockout, and Proactive external-API warning.

### Neutral
- **Native System Materials & Semantic Surfaces** (`windowBackgroundColor`, `controlBackgroundColor`, `.regularMaterial` on macOS; `systemGroupedBackground`, `secondarySystemGroupedBackground`, Liquid Glass `.clear` on iOS).

### Named Rules
- **The System-Native Rule.** Interactive controls always use Apple's semantic `.tint` (`Color.accentColor`); green, red, and orange are reserved strictly for diff markup and system status, never competing as primary button colors.
- **The Non-Color Cue Rule.** Deletions always pair red with strikethrough; insertions pair green with rounded highlight pills; warnings pair orange with SF Symbols and explicit text.
- **The Silent-Unless-Helpful Rule (Proactive).** Proactive mode never renders a "Looks good" toast or spinner while you type — it stays completely invisible unless it has a verified, concrete improvement ready.

## Typography

**UI & Prose Font:** Native San Francisco (`SF Pro Text` / `SF Pro Display`), respecting Dynamic Type styles on iOS. **Technical / Keycap Font:** `SF Mono` strictly for keyboard shortcuts (`⌥⇧R`, `N`, `D`, `↩`, `Esc`), code identifiers (`retry_count`), URLs, and latency readouts (`118 ms`).

### Hierarchy
- **Window / Section Heading** (Semibold, 15–17pt macOS / `.headline` iOS)
- **Preview Prose** (Regular, 13.5pt macOS / 15pt iOS keyboard, 1.55 line-height): Clean reading rhythm for both 1-word fixes and full-sentence Native rewrites.
- **Control Label** (Medium, 12–13pt macOS / `.subheadline` iOS)
- **Meta / Keycap** (Medium, 11pt, tabular numerals, `SF Mono` for keycaps)

## Layout

- **Floating Refine Pill (Passive):** `30pt` tall translucent capsule (`SmallDiffMark` + `Refine`), `6pt` near selection.
- **Floating Proactive Suggestion Card:** Compact `388pt` card with pre-loaded suggestion, subtle `Auto · Native` (or `Auto · Minimal`) tag, instant `Replace ↩` / `Diff D` / `Ignore Esc` actions — dismisses immediately on any typing keystroke.
- **Floating Preview Popover:** Fixed `388pt` width (`14pt` horizontal / `12pt` vertical padding), top header with live `Minimal | Native` segmented switch + `×` close, prose well (`minHeight: 46pt`, `maxHeight: 210pt`), single-row action footer (`Clean | Diff [D]` left; `Cancel` + System Blue `Replace ↩` right).
- **macOS Control Center:** Clean `540×500pt` window, unified header (`Status` · `Try It` · `Model`), native inset-grouped rows with zero redundant hero card and progressive disclosure for stale beta TCC reset.
- **iOS Companion & Keyboard:** Native `List(.insetGrouped)`, Large Title navigation, `44×44pt` touch targets, keyboard top bar (`38pt`) with quick `Minimal / Native` pill + `Refine` (or Proactive `1 fix` chip on pause).

## Elevation & Depth

- **Window Interiors:** Flat tonal layering (`windowBackground` → inset `controlBackground` with hairline separators). Zero drop shadows inside regular windows.
- **Floating Surfaces:** Native `.regularMaterial` vibrancy + soft ambient shadow (`0 12px 32px rgba(0,0,0,0.28)` for popovers, `0 4px 14px rgba(0,0,0,0.18)` for pills) + `0.75pt` hairline edge rim.

## Shapes

- **Pills & Status Chips:** Full capsule (`999px`).
- **Floating Popover & Proactive Card:** Continuous `14px` macOS corner radius.
- **Inset Prose Well & Grouped Sections:** Continuous `10px` radius (`16px` on iOS grouped containers).
- **Buttons, Keycaps, Diff Pills:** `7px` buttons, `5px` keycaps, `4px` inline diff pills.

## Components

### Signature Component: Dual-Mode Editorial Preview (`Minimal` ↔ `Native`)
- **Minimal mode:** Highlights surgical 1–2 word spelling/grammar fixes with red strikethrough + green pill; shows calm `Looks good` with a quiet one-click **`Try Native Rewrite (N)`** link right underneath so if grammar is fine but the phrasing still feels like Chinglish, one press rewrites the sentence naturally!
- **Native mode:** Rewrites Chinglish / literal translations into idiomatic local English. In `Clean` view (default), shows the fluent full sentence cleanly; in `Diff` view (`D`), shows clear `Original` → `Native` comparison (using compact before/after lines when >55% of words changed so full-sentence rewrites stay readable instead of chaotic confetti diffs!!).

### Proactive Suggestion Card (macOS) & Suggestion Chip (iOS)
- Triggered only after typing pauses (~1.4s) on a finished sentence in an editable, non-password field.
- Pre-computes silently off-screen; appears ONLY if there is an actual suggestion (never pops a spinner or "Looks good" while typing!).
- Dismisses immediately on `Esc` or the very next typed character; never steals window focus.

## Do's and Don'ts

### Do:
- **Do** use native Apple `.tint` (`Color.accentColor`) for all interactive buttons, segmented controls, and toggles on both macOS and iOS.
- **Do** switch automatically from inline word-diff to a clean stacked `Original / Suggested` view when a Native rewrite changes more than ~55% of a sentence, avoiding unreadable red/green word-soup!
- **Do** offer a one-click **`Try Native (N)`** action right inside the `Looks good` state when Minimal finds no grammar errors — bridging the exact Chinglish pain point.
- **Do** require explicit opt-in before enabling `Proactive` mode (especially on external cloud APIs) and always dismiss proactive cards immediately when the user keeps typing.

### Don't:
- **Don't** silently auto-replace text without user confirmation, even in Proactive mode.
- **Don't** interrupt typing with loading spinners or "Looks good" notifications in Proactive mode.
- **Don't** use custom non-system accent colors on native Apple buttons or duplicate the app header as a second hero card.
