# SayKey in SmallDiff for iPhone

SmallDiff uses one app and one keyboard extension. SayKey records in the foreground app. The keyboard handles preview, insertion and the existing Refine workflow. The macOS targets keep their current behavior.

## Try it

1. Build SmallDiffiOS. Sign both targets with the same team. Configure the shared App Group and Keychain. If your team needs different identifiers, update both entitlements and SmallDiffStorageKeys together.
2. Open **SayKey**. Choose English (US) or Mandarin (China) and tap **Record**. Grant Speech and Microphone access. Speak and tap **Stop recording**. Sessions last up to 60 seconds. The selected language must support on-device recognition. You can type a draft even if recording is unavailable.
3. Check the transcript. Tap **Share with keyboard for 30 seconds**. Only the current version is shared. Share again after editing. Use **Withdraw shared draft** to revoke that version.
4. Return to the destination app. Place the caret and open SmallDiff with Allow Full Access enabled. Tap **Voice draft**, review the text and tap **Insert at Cursor**. An active selection prevents insertion. If the host hides context or blocks custom keyboards, use **Copy** in the app.
5. To refine, select the inserted English and tap **Refine**. The configured model may receive selected text after the existing consent checks. Recording and sharing do not call Refine or send a message.

## Implementation

- VoiceRecorder owns the audio tap and Apple Speech task in the main app. It requires on-device recognition. It cancels on app departure, interruption or audio device removal. Failure or cancellation restores the previous draft.
- VoiceDraftStore saves one protected text file in the App Group cache. A new UUID identifies every share. No audio or host context is saved there. Expiry controls access. An expired file is removed on the next successful read, since the app may be suspended at the deadline.
- Publication and version-checked removal share a nonblocking file lock. The keyboard claims the version before insertion. UITextDocumentProxy cannot acknowledge a transactional write. If the host rejects it, recover the text from the main app. No automatic retry.
- VoiceInsertionTarget checks document identity, local context digests, security and absence of selection. Missing both sides of context prevents insertion. Cursor and text changes cancel previews. The host may expose limited context, so always check the destination.
- The keyboard needs shared write access to consume a draft. Without Full Access, offline typing and manual Copy remain available. No background recording, polling or automatic clipboard reads.

## Verification and remaining scope

Run the SmallDiffiOS scheme tests, then the [device matrix](../SayKey/docs/Device-QA.csv). Verify both locales, offline dictation, permission denial, cancellation, lock, interruption, route changes and secure fields. Try sharing twice, moving the cursor, changing apps, withdrawing a preview and waiting 30 seconds. Expect zero unintended insertions and at most one confirmed insertion per draft.

One language is selected per session. Mixed-language quality, project lexicons, in-keyboard capture, shortcuts and pre-insertion refinement remain future work. Test on hardware before relying on microphone behavior or real host insertion.

The SayKey folder preserves the [original product and evaluation snapshot](https://github.com/zhuang42/SayKey/tree/0d312d51cbe593f981930c658f0f0327737f07b6). Run its [offline evaluation](../SayKey/README.md) from the SayKey directory. Its synthetic fixtures verify scoring logic only.
