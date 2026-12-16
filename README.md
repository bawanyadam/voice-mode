# Voice Keyboard

## Xcode project requirement

Deliver a native, directly openable `.xcodeproj` with an iOS app, an embedded custom keyboard extension, test targets, and shared schemes. Support signing, capabilities, device builds, debugging, testing, profiling, and archiving from Xcode.

Command-line generation is fine. Keep the generated project in version control alongside any generator configuration and document how to regenerate it. Opening and running the project in Xcode should require no manual generation step.

## Rough V1

Open **VoiceKeyboard.xcodeproj** in Xcode 27.3. Select **VoiceKeyboard** and an iOS 27 iPhone simulator, then Run. Tap **Preview voice controls** for a simulated two-tap loop with fixed sample text. Only the in-app simulator preview uses sample text. The extension always requests real capture and Apple SpeechAnalyzer. Use Product → Test for the Swift suite. Run `node --test Checks/capture.test.mjs` with Node 22+ for isolated WebKit script tests with fake audio.

The shared **VoiceInput** scheme builds the keyboard and containing app. Run `xcodegen generate` from this folder after changing project.yml or adding source files (generated with XcodeGen 2.49). Update target settings in project.yml to preserve changes across regeneration.

## Later hardware validation

No physical-device validation yet. WebKit capture in a keyboard is experimental and can fail on any iOS version. Apple SpeechTranscriber availability inside the extension and real-world accuracy are also unverified.

1. Select a development team for both targets. If necessary, change both bundle IDs and GROUP_ID in project.yml to unique registered values, regenerate, and provision the same App Group on both targets.
2. In the app, grant microphone access and prepare US English while online. Only model preparation may require a download. The in-app preview on hardware tests actual audio and replaces the scratch message.
3. Add Voice Keyboard in Settings → General → Keyboard → Keyboards. Enable Allow Full Access. This grants network capability. The capture page is bundled and blocks network requests. No audio or transcripts are written to the group container. The shared preference controls advancing to the next keyboard.
4. With the app closed, use the globe in Notes. Check that selection alone leaves the mic off. Tap, wait for the red stop square, speak, pause, then tap again. Confirm the microphone turns off before the text appears once. Nothing should send. The safety limit is 60 seconds. Cancel with ×.
5. Try Messages, Mail and ChatGPT in airplane mode. Test interruptions, switching apps, moving the cursor, changing fields, locking, denying permissions and cancelling during recognition. Verify the mic stops and no delayed text appears. Document identity and cursor context checks are best effort. Secure fields, phone pads and apps blocking third-party keyboards cannot use this keyboard.
6. Before relying on it, compare short texts against Eloquent, measure startup and finish latency, and check repeated sessions for memory termination without a debugger.

The keyboard uses in-memory mono Float32 samples at the capture rate and Apple's input converter. No continuous listening, partial insertion, cloud fallback, Gemma runtime or transcript history. See Notices.txt for the WebKit reference license.
