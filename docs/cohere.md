# Cohere Nano trial

[README](../README.md) · [Architecture](architecture.md) · [Device testing](development.md)

The app can compare two engines on one recording. The keyboard can optionally use Nano for final text. Those features use separate copies of the model because the app and extension have separate containers. A normal build supports Apple dictation and the comparison screen without bundling weights.

## Compare two engines

1. Run the app on a development iPhone. Open **Compare Apple and Cohere → Prepare models** while online. This prepares English and downloads roughly 500 MB of Nano assets into the app’s cache.
2. Tap **Record a phrase**, speak for up to 30 seconds, then **Stop and compare**. Try quiet articles, proper names and pauses. Compare the exact text as well as elapsed time.
3. [SpeechComparisonView](../App/SpeechComparisonView.swift) runs Apple first and Nano second on the same clip. This measures transcription inside the app. It excludes keyboard launch and uses a different capture path from the extension.

## Bundle the keyboard model

Use the prepared cache from the previous step. With the paired phone unlocked, run the following from the repository root on your Mac. Replace the device identifier and app ID as needed. This creates a fresh directory outside the checkout. Keep the same shell open for the build.

```sh
xcrun devicectl list devices
DEVICE='replace-with-device-identifier'
APP='com.adamgb.voicekeyboard'
mkdir -p "$HOME/Library/Caches/VoiceKeyboard"
CACHE=$(mktemp -d "$HOME/Library/Caches/VoiceKeyboard/nano.XXXXXX")
Q8="$CACHE/q8"
xcrun devicectl device copy from --device "$DEVICE" \
  --domain-type appDataContainer --domain-identifier "$APP" \
  --source Library/Caches/TranscriptionComparison/q8 --destination "$Q8"
ls -la "$Q8"
```

Check that the directory contains all four inputs below. If the cache has been evicted, prepare the models again. Keep the hidden revision file when copying. The app’s `.prepared-v1` marker alone is insufficient.

| Input | Expected value or role |
| --- | --- |
| `.fluidaudio-revision` | `79acae34e5ca9a7f6c21615788db8fd67305423e` |
| `cohere_encoder_v3.mlmodelc/` | Compiled encoder directory |
| `cohere_decoder_cache_external_v4.mlmodelc/` | Compiled decoder directory |
| `vocab.json` | Token vocabulary |

Set **COHERE_TRIAL_MODELS** as an Xcode **build setting** on VoiceInput for the configuration you run. Use the absolute path printed by `echo "$Q8"`. The copy phase executes during the build, before scheme launch environment variables take effect. Keep the setting local. Alternatively, the following MobileBuildMCP command supplies it for one Release build without editing the project.

```sh
TEAM='replace-with-development-team-id'
OPTIONS=$(python3 -c 'import json,sys; print(json.dumps({"extraArgs": ["DEVELOPMENT_TEAM="+sys.argv[1], "CODE_SIGN_STYLE=Automatic", "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration", "COHERE_TRIAL_MODELS="+sys.argv[2]]}))' "$TEAM" "$Q8")
mobilebuildmcp device build-and-run --project-path "$PWD/VoiceKeyboard.xcodeproj" \
  --scheme VoiceKeyboard --configuration Release --device-id "$DEVICE" --json "$OPTIONS"
```

The **Copy Cohere trial model** phase in [project.yml](../project.yml) validates the revision and copies the three model assets into `VoiceInput.appex/CohereNano/`. An empty setting removes the bundled model on the next build. The app shows **Try Cohere Nano in the keyboard** only when it finds the assets in the embedded extension. Enable that switch and test a short take in the actual keyboard. Keep Apple English prepared for preview and fallback.

## Interpret a take

With live preview enabled, Apple Speech supplies the draft. When you stop, Nano transcribes the recorded audio independently in English verbatim mode. It receives no draft text or custom list of names. A spelling change between preview and insertion can come from the two engines hearing the same audio differently.

Use the [device trace instructions](development.md#read-a-device-trace). Check the extension log for these events in order.

- **Before recording** — `Nano loading`, separate encoder and decoder timings, then `Nano preloaded`. Appearance and Record share one pending load. The keyboard can start recording before the models finish loading.
- **After stop** — If preview is active, the session waits for it to close. At `batch requested` the session gives the model three more seconds to become ready. At `model ready` it starts the 20-second decoding deadline. The three seconds are only the remaining model-load allowance.
- **Result** — `Nano returned` and a final result containing `cohere` indicate Nano completed. `Apple replay` and `appleFallback` indicate a local retry of the same take. A `nil` trial result means the Apple path handled the take. An enabled toggle alone does not tell you which engine produced the text.

[Keyboard/CohereKeyboard.swift](../Keyboard/CohereKeyboard.swift) prevents overlapping attempts and sets an interruption marker during loading and inference. A terminated extension may leave it set. The next session then uses Apple. Re-enable the trial in the app to retry. The marker alone cannot tell you why the process ended.

## Changing models

The current combination is FluidAudio 0.18.7 and the q8 Core ML export of Cohere Transcribe 2.0 Nano. The model card lists the terms for the separately downloaded weights. [Core ML model card](https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml)

[CohereSpeech.swift](../Shared/CohereSpeech.swift) resamples to 16 kHz and uses English verbatim mode. Clips over 30 seconds use pause-aligned chunks of up to 20 seconds. The keyboard loads the two components separately to measure startup and checks a fixed decoder cache layout. The comparison app uses FluidAudio’s combined loader.

When updating assets, check both loaders, the revision and filenames in the build phase, the decoder layout checks and the package lockfile. Re-test comparison, cold and warm keyboard takes, preview on and off, and Apple fallback. Do not commit downloaded weights or local model paths.
