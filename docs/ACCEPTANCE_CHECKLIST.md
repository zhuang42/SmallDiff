# SmallDiff v0.1 Release Acceptance Checklist

Use this checklist to verify SmallDiff v0.1 on real hardware (Mac + iPhone) alongside the automated GitHub Actions test suite.

## 1. Automated CI Checks (GitHub Actions)
- [x] `swift test` (`SmallDiffCoreTests`):
  - Word-level diff on PRD examples (`probally -> probably`, `explain me -> explain to me`, preserving `retry_count`, numbers, URLs, newlines)
  - Structured JSON response parsing, `Looks good`, empty response rejection, boundary whitespace preservation
  - Endpoint classification (`loopback` / `localNetwork` / `external`) and first-time external consent gate
  - Request payload privacy audit (only `selectedText` sent; zero surrounding text)
  - Single-flight lock, mid-flight cancel dropping late TCP responses, selection-change staleness disabling replacement
  - Atomic config switching (failed connection test preserves previous active service & Keychain API key)
- [x] `xcodebuild test -scheme SmallDiffMac` (`SmallDiffMacTests`):
  - Real `NSTextView` + `NSUndoManager` (`⌘Z`) in-place replacement & undo
  - Selection-change rejection (zero blind mutation)
- [x] `xcodebuild test -scheme SmallDiffiOS` (`SmallDiffiOSTests`):
  - Unprivileged mode (`hasFullAccess == false`): English typing & Delete work; Refine blocked with zero network requests
  - Authorized replacement: only selection mutated, surrounding text untouched, no auto-send
  - LAN Ollama unreachable: original text retained, clear reason, Retry works
  - Document switch / selection change disables replacement; password field blocked

## 2. Real Mac Verification (TextEdit Plain Text & Chrome `<textarea>`)
1. **Install Beta**:
   ```bash
   curl -fsSL https://raw.githubusercontent.com/zhuang42/SmallDiff/main/scripts/install-mac-beta.sh | bash
   ```
2. **Onboarding & Accessibility**:
   - Launch shows first-run Accessibility prompt; grant permission in `System Settings → Privacy & Security → Accessibility`.
   - Menu bar icon switches from warning triangle to sparkles (`Ready`).
3. **Local Ollama Default**:
   - Ensure local Ollama is running (`ollama serve` & `ollama pull llama3.2`).
   - Open `Settings…` → confirm `Test & Save` succeeds; enter a bad URL and verify `Test & Save` fails **without** replacing the active service.
4. **TextEdit (Plain Text, ⇧⌘T) & Chrome Standard `<textarea>`**:
   - Select `"I’ll probally miss standup today."` inside a longer paragraph → click floating `Refine` → verify preview shows `"I’ll probably miss standup today."` while original text is unchanged → click `Diff` → press `Enter` → verify ONLY selection changed → press `⌘Z` → verify original restored.
   - Select `"Can you explain me why retry_count is 3?"` → verify model refines without answering and keeps `retry_count` and `3`.
   - Select `"I might need another day."` → verify preview displays **`Looks good`** with no `Replace` button.
   - Start Refine, press `Esc` mid-flight → verify late response does not re-open panel or write.
   - Start Refine, click elsewhere or edit text before confirming → verify `Replace` is disabled with stale warning (no blind paste).
   - Focus a macOS / Chrome password input → select bullets → verify `Refine` pill does NOT appear and zero network requests are sent.

## 3. Real iPhone Verification (Notes & Messages Draft)
1. Generate Xcode project on Mac (`cd Apple && xcodegen generate`), open `Apple/SmallDiff.xcodeproj`, select your Apple Development Team on `SmallDiffiOS` and `SmallDiffKeyboard`, and install to your iPhone.
2. **State 1 — Unprivileged (`Allow Full Access` OFF)**:
   - Add SmallDiff keyboard in `Settings → General → Keyboard → Keyboards` with `Allow Full Access` OFF.
   - Open Apple Notes: verify English typing, Shift, `123`, Backspace, and Globe keyboard switching all work.
   - Select text and tap `Refine`: verify zero network requests and clear prompt to enable `Allow Full Access`.
3. **State 2 — Authorized (`Allow Full Access` ON)**:
   - Turn ON `Allow Full Access`.
   - Configure either OpenAI-compatible API (verify first-time external destination consent banner before sending!) or Mac LAN Ollama (`OLLAMA_HOST=0.0.0.0:11434 ollama serve` on Mac; tap `Test & Save` in SmallDiff iOS app to trigger the foreground Local Network permission alert).
   - In **Notes** and **Messages draft**: select text → long-press Globe → switch to SmallDiff → tap `Refine` → preview & toggle `Diff` → tap `Replace` → verify ONLY selection changes and Messages does NOT auto-send.
   - Switch keyboard mid-request → verify late result does not pop up or write.
   - Change selection or switch input field before tapping `Replace` → verify `Replace` is disabled.
4. **State 3 — LAN Service Unreachable**:
   - Stop Ollama on Mac (or switch iPhone off Wi-Fi) → tap `Refine` → verify original text stays intact, readable error appears, and `Retry` succeeds once Ollama is back.
