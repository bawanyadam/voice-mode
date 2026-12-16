import AVFoundation
import Speech

struct VoiceError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Clip {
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

protocol TranscriptionEngine {
    func transcribe(_ clip: Clip) async throws -> String
}

struct LocalSpeech: TranscriptionEngine {
    static func module(install: Bool = false) async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US"))
        else { throw VoiceError("English speech recognition unavailable.") }
        let module = SpeechTranscriber(locale: locale, preset: .transcription)
        if install, let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
        guard await SpeechTranscriber.installedLocales.contains(locale) else {
            throw VoiceError("Prepare English in Voice Keyboard first.")
        }
        return module
    }

    func transcribe(_ clip: Clip) async throws -> String {
        guard clip.duration > 0.12 else { throw VoiceError("Recording too short.") }
        let module = try await Self.module()
        let converter = try await AnalyzerInputConverter.converter(compatibleWith: [module])
        guard let format = AVAudioFormat(standardFormatWithSampleRate: clip.rate, channels: 1)
        else { throw VoiceError("Audio format unavailable.") }
        var inputs = [AnalyzerInput]()
        for start in stride(from: 0, to: clip.samples.count, by: 4096) {
            try Task.checkCancellation()
            let n = min(4096, clip.samples.count - start)
            // A passthrough converter can retain the input until analysis completes.
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)),
                  let channel = buffer.floatChannelData?[0] else { throw VoiceError("Audio buffer unavailable.") }
            buffer.frameLength = AVAudioFrameCount(n)
            clip.samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress! + start, count: n) }
            inputs += try converter.convert(buffer, at: nil)
        }
        inputs += try converter.flush()
        let sequence = AsyncStream<AnalyzerInput> { continuation in
            for input in inputs { continuation.yield(input) }
            continuation.finish()
        }
        let analyzer = SpeechAnalyzer(modules: [module])
        return try await withTaskCancellationHandler {
            async let result = Self.collect(module)
            do {
                try Task.checkCancellation()
                guard let end = try await analyzer.analyzeSequence(sequence) else { throw VoiceError("No speech detected.") }
                try await analyzer.finalizeAndFinish(through: end)
                return try await result
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: { Task { await analyzer.cancelAndFinishNow() } }
    }

    private static func collect(_ module: SpeechTranscriber) async throws -> String {
        var text = ""
        for try await result in module.results where result.isFinal {
            text += String(result.text.characters)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
