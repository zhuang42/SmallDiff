# SayKey Voice in SmallDiff (macOS + iOS, v0.5.0)

SayKey brings low-latency, mixed Chinese + English voice dictation and **single-pass voice editing** to both **SmallDiff for Mac** and **SmallDiff for iPhone** using **Google Gemini Live 1** (`gemini-transcribe-live-1`) as the default streaming engine.

## One Google AI Studio Key Powers Everything

Paste a single `GEMINI_API_KEY` (`AIza…`) in either **Voice Settings** or **Model Settings**:
- **Real-time Voice Dictation & Single-Pass Voice Editing**: `gemini-transcribe-live-1` via native Swift `URLSessionWebSocketTask` (`BidiGenerateContent`, 100 ms 16 kHz mono PCM16 chunks, Manual VAD push-to-talk, automatic 88-language ZH+EN code-switching).
- **Zero Data Retention Batch Fallback**: `gemini-transcribe-1` (`POST /v1beta/interactions` with `store: false, background: false`) automatically activates if a corporate proxy blocks WebSockets.
- **English Refine**: `gemini-3.8-flash` via Google's OpenAI-compatible endpoint (`https://generativelanguage.googleapis.com/v1beta/openai`).
- **Optional Providers**: OpenAI (`gpt-transcribe`), Groq Whisper Turbo, local Ollama (`gemma4:e4b`), Apple Intelligence On-Device (macOS 26+), and Apple Speech On-Device (iOS offline fallback).

## How to Use

### On macOS (`SmallDiffMac`)
1. Grant **Accessibility** and **Microphone** permissions when prompted.
2. Open **SmallDiff → Voice** to verify your Gemini API key and add Personal Lexicon terms (up to 1,000 names, projects, and code terms at zero extra Gemini token cost).
3. **Live Dictation at Cursor**: Press **`⌥⇧V`** in any editable app, speak mixed Chinese + English while watching live captions stream in the glass HUD, and press **`↩`** (or **`⌥⇧V`**) to insert cleanly at the caret with native **`⌘Z`** undo.
4. **Single-Pass Voice Editing**: Highlight any text in TextEdit, Chrome, or Antigravity, click the **Mic** icon on the floating `[ Refine | 🎙 ]` pill (or press **`⌥⇧V`**), and speak an instruction such as *"把周二改成周三，顺便语气更客气一点"*. SmallDiff opens the Word Diff preview so you confirm before replacing in-place.

### On iPhone (`SmallDiffiOS` + `SmallDiffKeyboard`)
1. Build and sign both `SmallDiffiOS` and `SmallDiffKeyboard` with your Apple Development Team (shared App Group `group.com.smalldiff.shared` and Keychain access group).
2. Open **SmallDiff → SayKey** (or tap the **Action Button** mapped to the *"Dictate with SayKey"* App Shortcut) and tap the blue **Voice Orb** to see live streaming captions appear word-by-word.
3. Tap **Voice Edit** on any existing transcript to speak single-pass revisions, or tap **Refine** to polish English.
4. Return to Messages/Notes with the **SmallDiff Voice Pad Keyboard** (Allow Full Access enabled) and tap **Insert at Cursor** (single-use 90-second UUID draft). Tap **ABC** anytime for the offline English QWERTY keyboard (App Review Guideline 4.4.1 compliant).

## Privacy & Safety Guarantees

- **RAM-only audio**: 16 kHz mono PCM16 stays strictly in memory and is wiped immediately on stop or cancel — never written to disk.
- **Local energy gate**: Pure silence and accidental `<0.25s` taps are rejected locally before network upload.
- **Zero Data Retention**: Batch requests explicitly set `"store": false, "background": false`; WebSocket sessions use `URLSessionConfiguration.ephemeral` with no cookies or cache.
- **Explicit first-time consent**: External cloud endpoints require one-time user approval before audio or text leaves the device.
- **Per-term lexicon privacy**: Only terms with `allowCloud == true` (plus privacy-safe local identifier tokens extracted by `ContextTermExtractor`, never surrounding prose) are included in `customVocabulary`.
- **Password fields blocked**: Voice dictation and Refine remain completely disabled inside secure text fields (`IsSecureEventInputEnabled` / `isSecureTextEntry`).
