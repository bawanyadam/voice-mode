# Development and device testing

[First run](../README.md) · [Architecture](architecture.md) · [Cohere trial](cohere.md)

## Run the project

The repository includes the Xcode project, shared schemes and Swift package lockfile. The project targets **iOS 27.0+ on iPhone**. The development setup uses Xcode 27.3 and an iPhone 17 simulator. Allow network access for the first Swift package resolution.

1. Open [VoiceKeyboard.xcodeproj](../VoiceKeyboard.xcodeproj), select the **VoiceKeyboard** scheme and choose an iOS 27 iPhone simulator.
2. Run the app. Under **Test message**, tap **Preview voice controls**.
3. Tap the waveform, wait two seconds and tap Stop. Expect “I’ll be there in ten minutes.” in the preview. This simulator-only demo exercises the controls without microphone access or model downloads.
4. Run **Product → Test** to exercise the Swift tests. For the capture script tests, run `node --test Checks/capture.test.mjs` from the repository root with Node 22. No npm install is needed.

## Set up on an iPhone

Start with Apple Speech. Once the keyboard works, you can [bundle Cohere Transcribe 2.0 Nano](cohere.md#bundle-the-keyboard-model) for final transcription while keeping Apple Speech for the live preview and fallback.

1. In **Signing & Capabilities**, select the same development team for **VoiceKeyboard** and **VoiceInput**. Both targets use [VoiceKeyboard.entitlements](../VoiceKeyboard.entitlements). If the bundle IDs are unavailable, follow [Signing and project generation](#signing-and-project-generation).
2. Run **VoiceKeyboard** on an unlocked iPhone. In the app, grant **Microphone** access and tap **Prepare English (US)** while online. Wait for both checkmarks.
3. In iOS **Settings → General → Keyboard → Keyboards → Add New Keyboard**, choose **Voice Keyboard**. Open its entry again and enable **Allow Full Access**. This grants network capability and is required by this prototype.
4. In Notes, focus an ordinary text field and hold the globe to select Voice Keyboard. Tap the large waveform, say a short sentence, then tap the red square. Confirm the text appears once. Use the upper-left keyboard button to switch back or hold it to choose a keyboard.

The app’s preview and the installed keyboard run in separate processes. A successful preview only validates the app path. Secure fields, phone pads and apps that exclude third-party keyboards are poor test targets.

## Signing and project generation

Use the **VoiceKeyboard** scheme for normal development and tests. The **VoiceInput** scheme also builds the containing app and runs that executable. To debug the extension, open a field in a host app, select Voice Keyboard and attach Xcode to the VoiceInput process.

[project.yml](../project.yml) defines targets, Info.plist values, dependencies, schemes and the build number. The generated project is checked in. Swift edits to existing files need no regeneration. After adding or removing files or changing the spec, run these commands from the repository root with XcodeGen 2.49.0.

```sh
xcodegen generate
git diff --check
git status --short
```

Review generated project, scheme and plist changes alongside the source change. Keep the SwiftPM lockfile in version control. Increment `CURRENT_PROJECT_VERSION` in the spec before a new device iteration so both targets and their diagnostic filenames agree.

For a different signing team, choose an available app identifier and keep the extension under it, for example `org.example.voicekeyboard` and `org.example.voicekeyboard.input`. Update the test identifier as needed. Use the same provisioned Keychain group for both targets in [VoiceKeyboard.entitlements](../VoiceKeyboard.entitlements), keeping the `$(AppIdentifierPrefix)` substitution. The service string in [VoicePreferences](../Shared/VoicePreferences.swift) identifies the stored items. Changing it makes existing preferences appear unset. Keep personal team IDs and local paths out of shared project files.

## Automated checks

- **Product → Test** on an iPhone simulator runs [VoiceTests.swift](../Tests/VoiceTests.swift). These tests cover focus loss, delayed results, Apple replay, preview isolation, the time limit, toolbar spacing, meter rendering and more. Several use simulator-only audio injection.
- **Node** runs [capture.test.mjs](../Checks/capture.test.mjs) against the actual bundled capture script with fake media APIs.
- **MobileBuildMCP** is optional for terminal users. Substitute an installed simulator name if needed.

```sh
node --test Checks/capture.test.mjs
mobilebuildmcp simulator test --project-path "$PWD/VoiceKeyboard.xcodeproj" \
  --scheme VoiceKeyboard --simulator-name "iPhone 17"
```

## Device smoke test

Use a scratch message. Test the extension in at least one app other than Voice Keyboard. Avoid sending test messages.

| Exercise | Expected result |
| --- | --- |
| Leave Voice Keyboard selected, relaunch the host and focus the field. Then switch to English and back. | Both paths show the full toolbar. The pill says **Ready…**, dots flank the waveform, and selection alone leaves capture idle. |
| Start with no media playing. Record a short phrase, pause, then stop. | The dots respond to speech. On a Dynamic Island iPhone, expect the orange microphone indicator without a new Now Playing item. Stop ends capture. |
| Dictate two short sentences in succession at the end of a message. Then try inserting before existing punctuation. | Each take inserts once. The sentences have a single space between them. No extra space appears before visible punctuation. Compare time to first audio and time from stop to insertion on both takes. |
| Turn live preview on, then off, in the app. Record after each change. | With preview on, words scroll inside the pill. With it off, the meter still responds. The record button stays centered in both modes. Neither path inserts drafts. |
| Tap backspace once, then hold it in a longer message. Release it and try switching keyboards. | One tap deletes once. Holding repeats deletion until release. Deletion stops when the keyboard closes. |
| Start with text in the field. Try backspace during startup, recording, stopping, processing and review. Move the cursor or change fields during a separate take. | Backspace stays visible and deletes in the field without cancelling dictation. A change of target must not cause a late insertion into the new field. |
| Switch keyboards, lock the phone or interrupt capture. | The microphone stops and the abandoned take never inserts. |
| Record to the one-minute limit. | Capture ends. Review the text and tap the checkmark to insert it. |
| Repeat offline after preparing assets. Test light and dark appearance and Reduce Motion. | Dictation still works. Both meter halves stay visible. Long-pressing the keyboard switcher opens the system menu without clipping the button. |

## Read a device trace

The app logs the full keyboard frame when it hosts the field. The extension logs its own frame and capture stages. To correlate the two, reproduce in **Test message** in Voice Keyboard. For a different host, only the extension log describes that session.

Connect an unlocked, paired development phone. Use `xcrun devicectl list devices` to find the identifier. Set `DEVICE` to that value and `BUILD` to the installed build number. Adjust the identifiers for your signing setup. Run the copies after exercising both processes.

```sh
DEVICE='replace-with-device-identifier'
BUILD='replace-with-installed-build-number'
APP='com.adamgb.voicekeyboard'
OUT=$(mktemp -d)
for id in "$APP" "$APP.input"; do
  xcrun devicectl device copy from --device "$DEVICE" \
    --domain-type appDataContainer --domain-identifier "$id" \
    --source "Library/Caches/VoiceTiming-$BUILD.log" \
    --destination "$OUT/$id.log"
done
sort "$OUT"/*.log
```

Each line begins with a UTC timestamp and process ID. Logs can rotate or disappear from Caches. A missing file can mean the process has not recorded an event for this build. Treat the logs as local debugging data.

| Symptom | First check |
| --- | --- |
| App preview works but the extension cannot record | Check Full Access, app microphone authorization, the bundled capture page and the WebKit permission callback. App authorization alone does not prove capture in the extension. |
| First word missing | Compare `record tap` with `first audio`. The pill can expand before audio arrives. |
| Stuck on “Finishing…” | Find `stop requested` and `stop acknowledged`. Then look for preview shutdown, `batch requested`, `model ready`, a timeout or `Apple replay`. See [Nano timing](cohere.md#interpret-a-take). |
| Text never appears | Compare `final result` with `commit`. Check review mode, an empty result, focus changes and cancellation. A commit records an insertion attempt, not confirmation from the host. |
| Clipped toolbar | Compare `initial keyboard height` and `toolbar inset` with the host's `app keyboard frame`. See [keyboard layout](architecture.md#keyboard-layout). |
| Install succeeds but launch fails with “Locked” | Unlock the phone and open Voice Keyboard. Check the installed bundle version before rebuilding. |
