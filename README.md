# Voice Keyboard

## Xcode project requirement

Deliver a native, directly openable `.xcodeproj` with an iOS app, an embedded custom keyboard extension, test targets, and shared schemes. Support signing, capabilities, device builds, debugging, testing, profiling, and archiving from Xcode.

Command-line generation is fine. Keep the generated project in version control alongside any generator configuration and document how to regenerate it. Opening and running the project in Xcode should require no manual generation step.

## Rough V1

Open **VoiceKeyboard.xcodeproj** in Xcode 27.3. Select **VoiceKeyboard** and an iOS 27 iPhone simulator, then Run. Tap **Preview voice controls** for a simulated two-tap loop with fixed sample text. Only the in-app simulator preview uses sample text. The extension uses real audio capture and defaults to Apple SpeechAnalyzer. Use Product → Test for the Swift suite. Run `node --test Checks/capture.test.mjs` with Node 22+ for isolated WebKit script tests with fake audio.

The shared **VoiceInput** scheme builds the keyboard and containing app. Run `xcodegen generate` from this folder after changing project.yml or adding source files (generated with XcodeGen 2.49). Update target settings in project.yml to preserve changes across regeneration.

## Cohere Nano keyboard trial

Build the `VoiceKeyboard` scheme for a device with `COHERE_TRIAL_MODELS` set to the local FluidAudio Nano `q8` cache directory. It must contain the pinned revision marker and the compiled encoder, decoder, and vocabulary listed in the XcodeGen copy phase. The development build copies these assets into the keyboard bundle. The weights are kept outside the repository.

In the app, enable **Try Cohere Nano in the keyboard**, then dictate in a text field using Voice Keyboard. The keyboard starts loading Nano when it appears. Tap the waveform to record and tap again to transcribe. Apple Speech provides the optional live preview. After insertion, the pill returns to **Waiting…**. The keyboard’s timing log records whether Nano or the Apple fallback produced the result. If iOS terminates the extension during inference, a subsequent take uses Apple. Re-enable the trial in the app to make another Nano attempt.

## Later hardware validation

WebKit capture and live Apple transcription worked on an iPhone 17 running iOS 27.3. WebKit capture in a keyboard is experimental and can fail on any iOS version.

1. Select a development team for both targets. If necessary, change both bundle IDs in project.yml to unique registered values and regenerate.
2. In the app, grant microphone access and prepare US English while online. Only model preparation may require a download. The in-app preview on hardware tests actual audio and replaces the scratch message.
3. Add Voice Keyboard in Settings → General → Keyboard → Keyboards. Enable Allow Full Access. This grants network capability. The capture page is bundled and blocks network requests. On Voice Keyboard, tap the top-left keyboard button to switch to the next enabled keyboard. Hold it to pick a keyboard from the system list. The app and keyboard share preferences and Cohere trial state through the Keychain access group in VoiceKeyboard.entitlements.
4. With the app closed, use the globe in Notes. Check that selection alone leaves the mic off. Tap, wait for the red stop square, speak, pause, then speak again. By default the keyboard shows the timer and waveform while recording. Enable **Dictation → Live transcript preview** in the app and repeat. The next recording should show the latest words in the keyboard. In both cases the field stays unchanged during recording. Tap stop. Confirm the microphone turns off before the final text appears once. Nothing should send. At 60 seconds the mic stops and the keyboard waits for a checkmark tap before inserting. Backspace is available in the top-right corner while idle and during recording.
5. Try Messages, Mail and ChatGPT in airplane mode. Test interruptions, switching apps, moving the cursor, changing fields, locking, denying permissions and cancelling during recognition. Verify the mic stops and no delayed text appears. Document identity and cursor context checks are best effort. Secure fields, phone pads and apps blocking third-party keyboards cannot use this keyboard.
6. Before relying on it, compare short texts against Eloquent, measure startup and finish latency, and check repeated sessions for memory termination without a debugger.

The keyboard streams mono Float32 samples through Apple's input converter and on-device SpeechAnalyzer. Each draft replaces the current provisional phrase. Only finalized phrases contribute to the inserted message. If live recognition fails, the keyboard retries the in-memory clip locally after stop. No continuous listening, partial insertion, cloud fallback, Gemma runtime or transcript history. See Notices.txt for the WebKit reference license.
