# Voice Mode

Voice Mode is an iOS keyboard extension for on-device dictation. You can preview the transcript as you speak. When you stop recording, the keyboard inserts the final text into the active field.

## Audio and transcription

The extension calls `getUserMedia` from a page bundled with the keyboard and loaded in a `WKWebView`. Web Audio passes mono PCM samples to Swift. The capture code adapts [Stephan Cilliers’ WebKit workaround](https://github.com/stephancill/ios-keyboard-dictation).

Apple’s `SpeechAnalyzer` and `SpeechTranscriber` provide the live preview and the default final transcript. If you bundle and enable **Cohere Transcribe 2.0 Nano**, Core ML transcribes the original recording when you stop. Apple Speech still handles the preview and serves as a fallback if Nano fails.

Microphone capture requires **Allow Full Access**, which also gives the keyboard network access. The keyboard buffers audio in memory and transcribes it locally. Initial setup may require downloading speech models.

## Build and run

Open [VoiceKeyboard.xcodeproj](VoiceKeyboard.xcodeproj) in Xcode and select the **VoiceKeyboard** scheme. The simulator uses a sample transcript. To test microphone capture, install a development build on an iPhone running iOS 27 or later.

[Setup and testing](docs/development.md) · [Architecture](docs/architecture.md) · [Bundling Cohere Nano](docs/cohere.md)

## License

[MIT](LICENSE). See [Notices.txt](Notices.txt) for third-party attribution. Dependencies and model weights have separate licenses.
