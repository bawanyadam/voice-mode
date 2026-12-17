import AVFoundation
import Speech

struct VoiceError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Clip: Sendable {
    var samples = [Float]()
    var rate = 0.0
    var duration: Double { rate > 0 ? Double(samples.count) / rate : 0 }
    static let limit = 60
    mutating func append(_ data: Data, rate hz: Double) throws -> Float {
        guard (8000...96000).contains(hz), rate == 0 || rate == hz,
              !data.isEmpty, data.count % 4 == 0 else { throw VoiceError("Invalid microphone audio.") }
        rate = hz
        let count = min(data.count / 4, Int(rate) * Self.limit - samples.count)
        var power: Float = 0
        data.withUnsafeBytes { raw in
            for i in 0..<count {
                let value = raw.loadUnaligned(fromByteOffset: i * 4, as: Float.self)
                power += value * value
                samples.append(value)
            }
        }
        return min(1, sqrt(power / Float(max(1,count))) * 9)
    }
}

typealias PreviewHandler = @MainActor @Sendable (String) -> Void

protocol TranscriptionEngine: Sendable {
    func transcribe(_ chunks: AsyncStream<Clip>, preview: PreviewHandler?) async throws -> String
}

// A take supplies one complete clip after Stop, or closes without audio on cancellation.
struct BatchRecording: Sendable {
    let stream: AsyncStream<Clip>

    func finishedClip() async throws -> Clip {
        var iterator = stream.makeAsyncIterator()
        guard let clip = await iterator.next() else { throw CancellationError() }
        try Task.checkCancellation()
        return clip
    }
}

protocol BatchTranscriptionEngine: Sendable {
    func isEnabled() async -> Bool
    func transcribe(_ recording: BatchRecording, modelReady: @MainActor @Sendable () -> Void) async throws -> String
}

// Apple revises the current phrase until it becomes final. Never append a guess.
struct Transcript {
    private(set) var final = ""
    private var draft = ""

    mutating func update(_ text: String, isFinal: Bool) -> String {
        if isFinal {
            final += text
            draft = ""
        } else {
            draft = text
        }
        return (final + draft).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct LocalSpeech: TranscriptionEngine {
    static func module(install: Bool = false, live: Bool = false) async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US"))
        else { throw VoiceError("English speech recognition unavailable.") }
        let module = SpeechTranscriber(locale: locale, preset: live ? .progressiveTranscription : .transcription)
        if install, let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
        guard await SpeechTranscriber.installedLocales.contains(locale) else {
            throw VoiceError("Prepare English in Voice Keyboard first.")
        }
        return module
    }

    func transcribe(_ chunks: AsyncStream<Clip>, preview: PreviewHandler?) async throws -> String {
        let module = try await Self.module(live: preview != nil)
        let converter = try await AnalyzerInputConverter.converter(compatibleWith: [module])
        try Task.checkCancellation()
        let (inputs, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let analyzer = SpeechAnalyzer(inputSequence: inputs, modules: [module])
        return try await withTaskCancellationHandler {
            async let result = Self.collect(module, preview: preview)
            do {
                var format: AVAudioFormat?
                var duration = 0.0
                for await chunk in chunks {
                    try Task.checkCancellation()
                    if format == nil {
                        format = AVAudioFormat(standardFormatWithSampleRate: chunk.rate, channels: 1)
                    }
                    guard let format, format.sampleRate == chunk.rate else {
                        throw VoiceError("Audio format unavailable.")
                    }
                    duration += chunk.duration
                    try Self.convert(chunk, format: format, converter: converter, feed: feed)
                }
                try Task.checkCancellation()
                guard duration > 0.12 else { throw VoiceError("Recording too short.") }
                for input in try converter.flush() { feed.yield(input) }
                feed.finish()
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                return try await result
            } catch {
                feed.finish()
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            feed.finish()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    private static func convert(_ clip: Clip, format: AVAudioFormat, converter: AnalyzerInputConverter,
                                feed: AsyncStream<AnalyzerInput>.Continuation) throws {
        for start in stride(from: 0, to: clip.samples.count, by: 4096) {
            try Task.checkCancellation()
            let n = min(4096, clip.samples.count - start)
            // A passthrough converter can retain the input until analysis completes.
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)),
                  let channel = buffer.floatChannelData?[0] else { throw VoiceError("Audio buffer unavailable.") }
            buffer.frameLength = AVAudioFrameCount(n)
            clip.samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress! + start, count: n) }
            for input in try converter.convert(buffer, at: nil) { feed.yield(input) }
        }
    }

    private static func collect(_ module: SpeechTranscriber, preview: PreviewHandler?) async throws -> String {
        var transcript = Transcript()
        for try await result in module.results {
            try Task.checkCancellation()
            let text = transcript.update(String(result.text.characters), isFinal: result.isFinal)
            await preview?(text)
        }
        return transcript.final
    }
}
