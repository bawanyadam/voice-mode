import Foundation
import OSLog

actor CohereKeyboard: BatchTranscriptionEngine {
    static let shared = CohereKeyboard()
    private let folder = Bundle.main.bundleURL.appending(path: CohereSpeech.bundledFolderName)
    private let logger = Logger(subsystem: "com.adamgb.voicekeyboard", category: "CohereKeyboard")
    private var running = false

    func isEnabled() async -> Bool {
        guard !running, CohereSpeech.hasModel(in: folder),
              await VoicePreferences.cohereTrial.isEnabled() else { return false }
        return await !VoicePreferences.cohereInterrupted.isEnabled()
    }

    func transcribe(_ recording: BatchRecording, modelReady: @MainActor @Sendable () -> Void) async throws -> String {
        guard !running else { throw VoiceError("Cohere is unavailable for this take.") }
        running = true
        defer { running = false }

        // Jetsam cannot report an error to the UI. Leave a marker if iOS kills
        // the extension so the next take can use Apple without another attempt.
        guard await VoicePreferences.cohereInterrupted.setEnabled(true) else {
            throw VoiceError("Couldn’t start the Cohere trial.")
        }
        do {
            try Task.checkCancellation()
            logger.info("Nano start. Extension memory available: \(os_proc_available_memory(), privacy: .public) bytes")
            let speech = CohereSpeech(inferenceFolder: folder)
            KeyboardDiagnostics.record("Nano loading")
            try await speech.preload()
            KeyboardDiagnostics.record("Nano preloaded")
            // Idle dismissal after a successful preload isn't an inference crash.
            _ = await VoicePreferences.cohereInterrupted.setEnabled(false)
            let clip = try await recording.finishedClip()
            try Task.checkCancellation()
            guard await VoicePreferences.cohereInterrupted.setEnabled(true) else {
                throw VoiceError("Couldn’t start the Cohere trial.")
            }
            await modelReady()
            try Task.checkCancellation()
            let text = try await speech.transcribe(clip)
            KeyboardDiagnostics.record("Nano returned")
            logger.info("Nano finished. Extension memory available: \(os_proc_available_memory(), privacy: .public) bytes")
            _ = await VoicePreferences.cohereInterrupted.setEnabled(false)
            return text
        } catch {
            logger.info("Nano attempt ended early. Apple is available for fallback.")
            _ = await VoicePreferences.cohereInterrupted.setEnabled(false)
            throw error
        }
    }
}
