# How Voice Keyboard works

[README](../README.md) · [Developer guide](development.md) · [Cohere trial](cohere.md)

## Process boundaries

The containing app and extension each compile the sources in `Shared/`. They create separate sessions. The host app is whichever app owns the focused text field.

| Component | Responsibility |
| --- | --- |
| [VoiceKeyboard app](../App/VoiceApp.swift) | Microphone permission, English assets, preview setting, scratch field and engine comparison |
| [VoiceInput extension](../Keyboard/KeyboardController.swift) | Hosts SwiftUI in a UIKit input view, owns the document proxy, validates focus and handles keyboard switching |
| [Panel](../Shared/Panel.swift) | Renders session state and forwards taps. The app preview supplies different callbacks from the extension. |
| [Session](../Shared/Session.swift) | Main-actor owner of capture, deadlines, recognition tasks, cancellation and the final insertion callback |
| [VoicePreferences](../Shared/VoicePreferences.swift) | Three shared Keychain flags for live preview, Nano opt-in and interrupted Nano work |

## Follow a single take

```mermaid
stateDiagram-v2
    [*] --> Ready
    Ready --> Starting: Tap waveform
    Starting --> Recording: First PCM buffer
    Starting --> Ready: Tap again to cancel
    Recording --> Stopping: Stop or 60 seconds
    Stopping --> Processing: Microphone stopped
    Processing --> Ready: Insert final text once
    Processing --> Review: Reached time limit
    Review --> Ready: Confirm and insert
    Processing --> Error: Empty result or failure
    Error --> Starting: Retry
```

The diagram shows the main path. Interruption, disappearance or invalid focus can cancel an active take. Startup and capture can also fail before processing.

1. **Appear.** With Full Access, the controller prepares the inert capture page and asks the batch engine to preload if eligible. This can load model weights while the keyboard says “Ready…”. It does not request audio.
2. **Tap.** The controller snapshots the active document identifier plus hashes of the available text around the cursor and selection. The session reuses any preload and requests capture once the page is ready.
3. **Capture.** [Capture.html](../Shared/Capture.html) uses Web Audio to send mono Float32 PCM in 2,048-frame blocks through the `voice` message handler. [Clip](../Shared/SpeechEngine.swift) validates the rate and byte count, caps duration and computes the meter level. The first buffer starts transcription. The full clip stays available for retry.
4. **Recognize.** Apple SpeechAnalyzer consumes the stream with an input converter. When preview is on, volatile phrases replace the draft and finalized phrases accumulate. With [Nano enabled](cohere.md), Apple can still supply the preview while Nano waits for the finished clip. Preview text can differ from the final result.
5. **Stop.** The session stops capture and closes the audio stream. For Nano, it closes the Apple draft task before delivering the clip. A failed Apple stream can be replayed locally. A failed or timed-out Nano attempt can also replay the same clip through Apple.
6. **Commit.** The session trims the result, rejects empty text and checks the target again. A manual stop commits immediately. The minute limit enters review. The controller uses `textDocumentProxy.insertText` only after the session has cleared the take.

### Changes that need extra care

- Keep the session generation and task cancellation checks together. A late model completion must never insert text from an earlier take or duplicate a fallback result.
- Target matching is best effort. The host controls how much surrounding text is available. External selection or document changes cancel active work. Backspace during recording edits the host field, refreshes the target snapshot and leaves the spoken draft alone.
- Keep the page preload separate from `begin()`. The nonpersistent web view loads bundled HTML with a synthetic HTTPS origin. Navigation is restricted, the page blocks network connections, and the permission delegate checks the frame, origin, microphone request, target and startup state. A heartbeat and page visibility handlers stop abandoned capture.
- Keep device timing events free of audio, transcript strings and document context. [KeyboardDiagnostics](../Shared/KeyboardDiagnostics.swift) writes bounded, per-build files in each process’s cache. The comparison tool separately records a protected temporary CAF and attempts removal on stop or discard. See [ComparisonRecorder.swift](../App/ComparisonRecorder.swift).

## Keyboard layout

The extension requests **236 pt** for its content. The visible sheet also includes system-owned space. The top row uses 48 pt glass controls with 19 pt symbols. The status pill expands from the center when capture starts. Its width stays stable through processing. The waveform and dots share a mirrored SwiftUI shape over the record row.

[KeyboardPresentation](../Shared/VoiceInputView.swift) remembers the first keyboard-sized frame for each appearance. On the development phone, a 216 → 236 pt start produced a 311 pt sheet. Returning from the system keyboard produced a 328 pt sheet with the same final extension height and zero reported top safe-area inset. Only the 216 pt start gets an additional **17 pt** above the toolbar. Starts at 226 or 236 pt get none.

This is a device-derived heuristic. Before changing it, compare both entry paths using [paired timing logs](development.md#read-a-device-trace). Avoid adding global top padding. Keep the top buttons’ pressed effects inside their circles because the extension window can clip outward glass expansion.
