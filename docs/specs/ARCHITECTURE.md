# SmallDiff · Technical Architecture & Design Decisions

> Authoritative engineering design record for `SmallDiffCore`, `SmallDiffMac`, `SmallDiffiOS`, and `SmallDiffKeyboard`.

---

## 1. Module Topology (Monorepo)

```text
SmallDiff/
├── Sources/SmallDiffCore/         # Pure Swift 6 shared core (zero third-party dependencies)
│   ├── Diff/                      # WordDiffEngine (lossless LCS tokenizer)
│   ├── Models/                    # ServiceConfig, RefineStyle, SelectionAnchor, Storage protocols
│   ├── Networking/                # LLMClient (Gemini OpenAI-compat, Ollama, OpenAI), EndpointTrust
│   ├── Prompt/                    # RefinePromptBuilder, RefineResponseParser
│   ├── Proactive/                 # Empirical HCI pause filter & controller (macOS opt-in)
│   ├── StateMachine/              # RefineSessionController, ServiceConfigManager
│   └── Voice/                     # VoiceDictationSession, GeminiLiveTranscribeClient, PushToTalkStateMachine, VoiceConfigManager
├── Sources/SmallDiffEval/         # Automated 50-case eval runner (`Evals/smalldiff_eval_v1.json`)
├── Tests/SmallDiffCoreTests/      # Unit, loopback TCP/WebSocket E2E, and INV-* regression tests
├── Apple/
│   ├── Shared/                    # EditorialDiffView, DiffAttributedText, DesignTokens, Keychain group
│   ├── SharedVoice/               # AppleOnDeviceDictationSession (SpeechAnalyzer / SFSpeechRecognizer for macOS + iOS)
│   ├── SmallDiffMac/              # Non-sandboxed AppKit menu bar app, AX monitor, Push-to-Talk, Voice HUD
│   ├── SmallDiffMacTests/         # NSTextView Undo E2E, AX stability, 21 native snapshots
│   ├── SmallDiffiOS/              # Companion app, AVAudioEngine PCM16 live streamer, App Intents
│   ├── SmallDiffKeyboard/         # UIInputViewController keyboard extension + Voice-First Pad
│   └── SmallDiffiOSTests/         # 3-state iOS E2E & 13 iOS Simulator snapshots
└── docs/specs/                    # Checked-in PRD, Architecture, and Executable Invariants
```

---

## 2. Architecture Decision Records (ADRs)

### ADR-01: Pure-Model Architecture ("Bitter Lesson")
- **Decision**: Never layer brittle heuristic grammar rules, regex post-rewriters, or `NSSpellChecker` fallbacks on top of LLM output.
- **Rationale**: Post-hoc heuristic patches fight model intent, introduce false positives on code/slang, and mask prompt or schema defects. Instead, model quality is improved strictly through clean prompt design (`RefinePromptBuilder`), minimal structured output (`@Generable` single-field `revisedText` on Apple Intelligence), and measurable benchmark suites (`Evals/smalldiff_eval_v1.json`).
- **Contract**: If a model returns text identical to the input, SmallDiff reports `.looksGood` faithfully.

### ADR-02: Zero-Dependency Native Swift Networking & Gemini Live WebSocket
- **Decision**: Implement Google Gemini Live (`gemini-transcribe-live-1` over `BidiGenerateContent`) directly on Apple's `URLSessionWebSocketTask` (`URLSessionConfiguration.ephemeral`), and REST calls (`gemini-3.8-flash`) directly on `URLSession`.
- **Rationale**:
  - Official server-side Google Cloud Swift SDKs explicitly warn against embedding in consumer client apps and do not expose `gemini-transcribe-live-1` parameters (`SMART`, `source_text`, `custom_vocabulary`).
  - Zero third-party SPM dependencies keeps the iOS Keyboard Extension binary lean and safely under iOS Jetsam limits (~35–45 MB).
- **Protocol Guarantees**:
  - Base URL resolution preserves `/v1beta/openai` without appending a duplicate `/v1`, strips `models/` prefixes on model discovery, and filters non-text models (`imagen`, `veo`, `lyria`, `aqa`).
  - Early PCM16 audio frames captured during WebSocket handshake are buffered and flushed immediately after `setupComplete` + `activityStart`.
  - Dual-channel transcription handles `SMART` (full-turn replacement, including empty-object full deletion) vs `VERBATIM` (segment append with double-space guard) deterministically.
  - **Zero brittle hidden fallback**: `GeminiLiveDictationSession` never silently falls back to a separate batch HTTP endpoint; real WebSocket/auth errors surface cleanly so the user can retry or explicitly switch engines.
  - Tested against a real in-process RFC 6455 loopback server built on `NWProtocolWebSocket`.

### ADR-03: macOS Accessibility, Non-Activating Panels & Verified `⌘Z` Replacement
- **Decision**: Decouple selection verification from text mutation; keep overlays non-activating; use scoped keyboard interception only while preview/HUD is active.
- **Key Mechanisms**:
  1. **Event-Driven AX Observation**: Attach `AXObserver` to the active application on a dedicated serial queue with `0.5s` messaging timeout.
  2. **Chromium / Electron Activation**: Proactively set `AXEnhancedUserInterface = true` (and `AXManualAccessibility = true`) for Chromium/Electron desktop apps so web `<textarea>` and `contenteditable` editors expose `AXSelectedText` and range bounds.
  3. **Hard Password & Scope Gate**: Reject immediately if `IsSecureEventInputEnabled()` is true, subrole is `AXSecureTextField`, attribute is non-settable, or selected text is blank.
  4. **Non-Activating Glass Panels**: `RefinePillView`, `PreviewPopoverView`, and `VoiceHUDView` use `.nonactivatingPanel` + `FirstMouseHostingView` (`acceptsFirstMouse = true`) so clicks register immediately without stealing focus or clearing the host selection highlight.
  5. **Scoped `CGEventTap`**: Active only while the panel is open on the same frontmost PID and selection is fresh. Consumes unmodified `↩`, `Esc`, `D` (Clean/Diff), and `N` (Minimal/Native); stops immediately if selection becomes stale or user switches apps.
  6. **Atomic 5-Point Pre-Flight + `⌘Z` Undo**: Before writing, re-verify frontmost PID, focused AX element, selection range, exact selected text, and local context hash. Only on 100% match execute clipboard-backed replacement (`org.nspasteboard.TransientType`, `⌘V`, restore clipboard) so native `NSUndoManager` / Chromium Undo Stack supports `⌘Z`. Any mismatch aborts with zero blind paste.

### ADR-04: iOS Sandbox, Local Network (TN3179), ATS & App Review 4.4.1
- **Decision**: Split networking/microphone configuration and live recording into the foreground companion app (`SmallDiffiOS`) while keeping the keyboard extension (`SmallDiffKeyboard`) fast, lightweight, and fully usable offline.
- **Key Constraints**:
  1. **Local Network Permission (TN3179)**: `NSLocalNetworkUsageDescription` lives in the main app's `Info.plist`; tapping **Test & Save** in the main app triggers the foreground system permission dialog so the keyboard extension can subsequently reach LAN Ollama.
  2. **Scoped ATS**: Both targets declare `NSAllowsLocalNetworking = YES` without enabling `NSAllowsArbitraryLoads`.
  3. **Shared Storage**: App Group (`group.com.smalldiff.shared`) shares non-secret configuration and single-use 90-second UUID voice drafts; Keychain Access Group (`$(AppIdentifierPrefix)com.smalldiff.shared`) shares API keys.
  4. **App Review 4.4.1**: When `hasFullAccess == false`, all network calls short-circuit locally while English QWERTY typing, Shift, symbols, Backspace, Return, and Globe switching remain 100% operational.
  5. **Atomic Selection Guard**: Verify `documentIdentifier`, `selectedText`, and local context hashes on `selectionDidChange` / `textDidChange` and before `insertText(_:)`; `viewWillDisappear` cancels in-flight requests and invalidates generation IDs so late responses never write.

### ADR-05: Empirical HCI-Grounded macOS Proactive Suggestions (Opt-In Beta)
- **Decision**: Keep Proactive Suggestions strictly opt-in, macOS-only, and on-device-only (Apple Intelligence or loopback Ollama).
- **Timing & Safety**:
  - `1.0s` pause after sentence-ending punctuation (`.`, `?`, `!`); `2.2s` pause for unpunctuated sentences; `1.2s` post-deletion cooldown; `14s` silent auto-fadeout.
  - Zero keylogging — driven solely by read-only AX notifications; never mutates caret/selection while typing; excludes terminals, IDEs, password managers, code/URL strings, and Low Power Mode.
  - Dismisses in `<50ms` on any new input; clicking the chip promotes the pre-computed result into the standard Preview Popover (`showDiff == true`) in `0ms`.

### ADR-06: Unified `VoiceDictationSession` Interface, Apple `SpeechAnalyzer` & Push-to-Talk
- **Decision**: Decouple all macOS and iOS audio capture/HUD code from concrete speech engines behind one minimal `VoiceDictationSession` protocol (`start(onEvent:)` -> `feedPCM16(_:)` -> `finish(audioDurationSeconds:)` / `cancel()`).
- **Active Engines**:
  1. `GeminiLiveDictationSession` (`gemini-transcribe-live-1` WebSocket — exact Antigravity Voice Dictation engine, zero hidden batch fallback).
  2. `AppleOnDeviceDictationSession` (`Apple/SharedVoice/`, shared by `SmallDiffMac` + `SmallDiffiOS` and excluded from `SmallDiffKeyboard`): uses Apple's `SpeechAnalyzer` + `SpeechTranscriber` on macOS/iOS 26+ and `SFSpeechRecognizer(requiresOnDeviceRecognition = true)` on macOS 14–25 / iOS 18–25.
  3. `BatchCloudDictationSession` remains in `SmallDiffCore` so legacy saved configs continue to work without breaking existing implementations, and future cloud providers (e.g., OpenAI Realtime) can drop in as another `VoiceDictationSession` adapter.
- **macOS Single-Key Push-to-Talk & Context Grounding**:
  - `PushToTalkStateMachine` + passive `NSEvent` `.flagsChanged` / `.keyDown` monitors drive `Hold Right ⌥` (`keyCode == 61`) and `Hold Fn` (`keyCode == 63`) without blocking system keystrokes.
  - `AXSelectionMonitor.probeVoiceContextSnippetSync()` reads only the frontmost window title and bounded ±200 chars around the caret in non-secure editable inputs; `ContextTermExtractor` strips URLs, emails, and secret prefixes locally so only technical identifiers reach `custom_vocabulary`.
