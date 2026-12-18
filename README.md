# Voice Keyboard

An iPhone keyboard for dictating short messages one-handed. Tap the waveform, speak, then tap Stop. The keyboard inserts the finished text at the cursor once. At the end of a message it adds a space so you can dictate another sentence right away.

Backspace stays available throughout dictation. Tap once to delete or hold to keep deleting. It edits the message in the original app and leaves the live preview alone.

The microphone stays off until you tap Record. With **Live transcript preview** enabled, a single line of draft text scrolls inside the keyboard. The newest word stays bright as earlier words fade. Drafts never enter the text field. At 60 seconds, capture stops and the keyboard waits for a checkmark tap before inserting.

**Development status** — This is a personal, device-tested prototype. Its keyboard microphone path depends on experimental WebKit behavior. Verify it on real hardware after OS changes. App Store and TestFlight distribution remain unvalidated.

## First run on a Mac

The repository includes the Xcode project, shared schemes and Swift package lockfile. The project targets **iOS 27.0+ on iPhone**. The development setup uses Xcode 27.3 and an iPhone 17 simulator. Allow network access for the first Swift package resolution.

1. Open [VoiceKeyboard.xcodeproj](VoiceKeyboard.xcodeproj), select the **VoiceKeyboard** scheme and choose an iOS 27 iPhone simulator.
2. Run the app. Under **Test message**, tap **Preview voice controls**.
3. Tap the waveform, wait two seconds and tap Stop. Expect “I’ll be there in ten minutes.” in the preview. This simulator-only demo exercises the controls without microphone access or model downloads.
4. Run **Product → Test** to exercise the Swift tests. For the capture script tests, run `node --test Checks/capture.test.mjs` from the repository root with Node 22. No npm install is needed.

## First real dictation

Start with Apple Speech. Once the keyboard works, you can [bundle Cohere Transcribe 2.0 Nano](docs/cohere.md#bundle-the-keyboard-model) for final transcription while keeping Apple Speech for the live preview and fallback.

1. In **Signing & Capabilities**, select the same development team for **VoiceKeyboard** and **VoiceInput**. Both targets use [VoiceKeyboard.entitlements](VoiceKeyboard.entitlements). If the bundle IDs are unavailable, follow [Signing and project generation](docs/development.md#signing-and-project-generation).
2. Run **VoiceKeyboard** on an unlocked iPhone. In the app, grant **Microphone** access and tap **Prepare English (US)** while online. Wait for both checkmarks.
3. In iOS **Settings → General → Keyboard → Keyboards → Add New Keyboard**, choose **Voice Keyboard**. Open its entry again and enable **Allow Full Access**. This grants network capability and is required by this prototype.
4. In Notes, focus an ordinary text field and hold the globe to select Voice Keyboard. Tap the large waveform, say a short sentence, then tap the red square. Confirm the text appears once. Use the upper-left keyboard button to switch back or hold it to choose a keyboard.

The app’s preview and the installed keyboard run in separate processes. A successful preview only validates the app path. Secure fields, phone pads and apps that exclude third-party keyboards are poor test targets.

## Where to start changing things

| Goal | Start here |
| --- | --- |
| Change the glass toolbar, waveform or transcript | [Panel.swift](Shared/Panel.swift) |
| Adjust keyboard height or first-open spacing | [VoiceInputView.swift](Shared/VoiceInputView.swift) and [layout notes](docs/architecture.md#keyboard-layout) |
| Understand Record, Stop, cancellation and insertion | [Session.swift](Shared/Session.swift) and [KeyboardController.swift](Keyboard/KeyboardController.swift) |
| Debug audio capture or recognition | [Capture.html](Shared/Capture.html), [SpeechEngine.swift](Shared/SpeechEngine.swift) and [device diagnostics](docs/development.md#read-a-device-trace) |
| Compare Apple and Cohere or bundle Nano | [Cohere trial guide](docs/cohere.md) |
| Change settings or the onboarding screen | [VoiceApp.swift](App/VoiceApp.swift) and [VoicePreferences.swift](Shared/VoicePreferences.swift) |
| Add a target, dependency or file | [project.yml](project.yml) and [developer guide](docs/development.md) |

## Data and permissions

Dictation runs on device. The keyboard buffers audio in memory for the current take and any local retry. It has no transcript history or cloud transcription endpoint. Apple language assets and the optional comparison model may require downloads. The comparison tool uses a protected temporary recording file. See [architecture and data handling](docs/architecture.md) for the capture boundary, shared settings and diagnostics.

The WebKit capture adaptation is credited in [Notices.txt](Notices.txt). FluidAudio is pinned separately. Model weights are external to this repository. Review the applicable dependency and model terms before distributing a build.
