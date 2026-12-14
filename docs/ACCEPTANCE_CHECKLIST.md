# SmallDiff v0.5.1 Release Acceptance Checklist

Use this checklist alongside the checked-in specs ([`docs/specs/PRD.md`](specs/PRD.md), [`docs/specs/ARCHITECTURE.md`](specs/ARCHITECTURE.md), [`docs/specs/INVARIANTS.md`](specs/INVARIANTS.md), and [`DESIGN.md`](../DESIGN.md)) to verify SmallDiff on real hardware (Mac + iPhone).

## 1. Automated CI Gates (GitHub Actions)
- [x] `scripts/check-pii.sh` (**INV-14**): Zero PII, local home paths, or real secrets in tracked files.
- [x] `swift test` (`SmallDiffCoreTests`, including `RegressionInvariantTests` & `GeminiLiveTranscribeTests`):
  - **INV-01**: Inline word diff visible by default (`showDiff == true`) on Refine, Minimal, Native, Proactive, and Single-Pass Voice Edit; preserved across `Minimal ↔ Native` switches; resets to `true` on new session.
  - **INV-03–06**: Stale selection lockout, password field hard block, single-flight & late-response drop, first-time external host consent, atomic config save.
  - **INV-07–09**: Same-vendor Google key sharing with zero cross-vendor leakage, pure-model output contract (no heuristic post-rewrites), lossless word-diff round-trip.
  - **INV-10–11**: Real RFC 6455 loopback WebSocket (`NWProtocolWebSocket`) verification for Gemini Live `setup`, early PCM buffering, `SMART` vs `VERBATIM`, `source_text` Voice Editing, full deletion, 64 KiB guard, ZDR (`store: false, background: false`), and privacy-safe `ContextTermExtractor`.
- [x] `swift run SmallDiffEval --dry-run --dataset Evals/smalldiff_eval_v1.json`: 50/50 oracle pass.
- [x] `xcodebuild test -scheme SmallDiffMac` (`SmallDiffMacTests`):
  - Real `NSTextView` + `NSUndoManager` (`⌘Z`) for both Refine and Single-Pass Voice Edit.
  - `DiffAttributedText` strikethrough/insert run rendering on `"i loves you"` → `"I love you"`.
  - Chromium/Electron AX enablement & anchor stability + 21 native snapshots with width/height geometry invariants (**INV-02**).
  - Signed bundle `--smoke-test` (`statusItemReady=true`, `hasAppIcon=true`).
- [x] `xcodebuild test -scheme SmallDiffiOS` (`SmallDiffiOSTests`):
  - Unprivileged (`hasFullAccess == false`), Authorized (`showDiff == true` default + Clean/Diff toggle + atomic replacement), and LAN Unreachable 3-state E2E.
  - 13 iOS Simulator snapshots.

## 2. Real Mac Verification (TextEdit, Chrome `<textarea>`, Chromium/Electron Editors)
1. **Permissions & Menu Bar**:
   - Grant **Accessibility** and **Microphone** permissions in System Settings; menu bar icon displays ready state.
2. **One-Key Google Setup / On-Device Models**:
   - Enter `GEMINI_API_KEY` once in **Control Center → Voice** (or **Model**) and tap **Test & Save**; verify invalid config fails **without** replacing the active working service.
3. **Inline Word Diff Default (`INV-01`) & `⌘Z` Undo**:
   - Select `"i loves you"` → click **Refine** (or press `⌥⇧R`) → confirm popover opens **immediately with red strikethrough + green inline diff** (`i`→`I`, `loves`→`love`) without clicking `Diff`.
   - Press `N` (`Minimal ↔ Native`) → confirm inline diff stays visible; press `D` → confirm toggle to Clean and back to Diff.
   - Press `↩` (`Replace`) → verify ONLY selection changes → press `⌘Z` → verify exact original restored.
   - Select `"I might need another day."` → verify **`Looks good`** with **`Try Native [N]`** bridge and no `Replace` button.
   - Start Refine, press `Esc` mid-flight → verify late response never re-opens or writes; mutate selection during preview → verify `Replace` disabled.
   - Focus a password field → verify pill never appears and zero requests fire.
4. **SayKey Live Dictation & Single-Pass Voice Editing (`⌥⇧V`)**:
   - Press `⌥⇧V` at an empty caret → speak mixed ZH+EN → watch live captions stream in the 392pt glass HUD → press `↩` to insert with `⌘Z` undo.
   - Highlight a sentence → click the Mic button on `[ Refine | 🎙 ]` (or press `⌥⇧V`) → speak an edit instruction → verify Single-Pass Voice Edit promotes straight into inline Word Diff (`showDiff == true`) → confirm `Replace ↩` and `⌘Z` undo.

## 3. Real iPhone Verification (Notes & Messages Draft)
1. Generate Xcode project (`cd Apple && xcodegen generate`), assign your unique Bundle ID / App Group and Apple Development Team to `SmallDiffiOS` and `SmallDiffKeyboard`, and install to iPhone.
2. **State 1 — Unprivileged (`Allow Full Access` OFF)**:
   - Verify offline English QWERTY (`ABC`), Shift, `123`, Backspace, Return, and Globe switching all work; tapping Refine makes zero network requests and prompts to enable Full Access.
3. **State 2 — Authorized (`Allow Full Access` ON)**:
   - Configure Google Gemini (verify first-time external host consent banner!) or Mac LAN Ollama (`OLLAMA_HOST=0.0.0.0:11434 ollama serve`; tap **Test & Save** in companion app to trigger foreground Local Network alert).
   - Verify live streaming dictation + **Voice Edit** in companion app, 90-second draft handoff in Voice Pad keyboard, and in-keyboard Refine opening directly with inline Word Diff (`showDiff == true`) and atomic `Replace` with zero auto-send.
4. **State 3 — Service Unreachable**:
   - Disconnect network / stop LAN Ollama → verify original text stays intact, readable error appears, and **Retry** recovers cleanly.
