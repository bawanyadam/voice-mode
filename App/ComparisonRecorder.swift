import AVFoundation

@MainActor
final class ComparisonRecorder: NSObject, AVAudioRecorderDelegate {
    static let limit: TimeInterval = 30
    private static let rate: Double = 16_000
    private let file = URL.temporaryDirectory.appending(path: "VoiceComparison.caf")
    private var recorder: AVAudioRecorder?
    var didReachLimit: (() -> Void)?
    var didFail: (() -> Void)?

    func start() throws {
        discard()
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.record, mode: .measurement)
        try audio.setActive(true)
        do {
            let recorder = try AVAudioRecorder(url: file, settings: [
                AVFormatIDKey: Int(kAudioFormatLinearPCM),
                AVSampleRateKey: Self.rate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMBitDepthKey: 32
            ])
            self.recorder = recorder
            recorder.delegate = self
            guard recorder.prepareToRecord() else { throw VoiceError("Couldn’t prepare the microphone.") }
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete],
                                                   ofItemAtPath: file.path)
            guard recorder.record(forDuration: Self.limit) else {
                throw VoiceError("Couldn’t start the microphone.")
            }
        } catch {
            discard()
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            throw error
        }
    }

    func stop() throws -> Clip {
        finish()
        defer { try? FileManager.default.removeItem(at: file) }
        let audio = try AVAudioFile(forReading: file)
        guard audio.length > Int64(Self.rate * 0.12),
              audio.length <= Int64(Self.rate * Self.limit + 4096),
              let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat,
                                            frameCapacity: AVAudioFrameCount(audio.length)) else {
            throw VoiceError("Record a short phrase and try again.")
        }
        try audio.read(into: buffer)
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else {
            throw VoiceError("Couldn’t read the recording.")
        }
        return Clip(samples: Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))),
                    rate: audio.processingFormat.sampleRate)
    }

    func discard() {
        finish()
        try? FileManager.default.removeItem(at: file)
    }

    private func finish() {
        guard let recorder else { return }
        self.recorder = nil
        recorder.delegate = nil
        recorder.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in
            guard self.recorder === recorder else { return }
            if flag { self.didReachLimit?() } else { self.didFail?() }
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor in
            guard self.recorder === recorder else { return }
            self.didFail?()
        }
    }
}
