import AVFoundation
import SwiftUI

struct SpeechComparisonView: View {
    @Environment(\.scenePhase) private var scene
    @Environment(\.dynamicTypeSize) private var textSize
    @StateObject private var test = SpeechComparison()

    var body: some View {
        List {
            Section {
                if !test.modelsReady {
                    Button("Prepare models", systemImage: "arrow.down.circle") {
                        test.prepare()
                    }
                    .disabled(test.busy)
                    if let progress = test.downloadProgress {
                        LabeledContent("Downloading Cohere Nano") {
                            Text("\(progress.completed) of \(progress.total) files")
                                .monospacedDigit()
                        }
                    }
                } else {
                    Button(test.recording ? "Stop and compare" : "Record a phrase",
                           systemImage: test.recording ? "stop.circle.fill" : "mic.circle") {
                        test.recording ? test.stop() : test.start()
                    }
                    .disabled(test.busy)

                    if test.recording {
                        Button("Discard recording", role: .destructive) { test.cancel() }
                    }
                }

                if let status = test.status {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(status)
                    }
                }
                if let error = test.error {
                    Text(error).foregroundStyle(.secondary)
                }
                if AVAudioApplication.shared.recordPermission == .denied,
                   let settings = URL(string: UIApplication.openSettingsURLString) {
                    Link("Open microphone settings", destination: settings)
                }
            } footer: {
                Text(test.modelsReady
                     ? "Say the same names or phrases that Apple usually misses. Each recording can be up to 30 seconds."
                     : "Cohere Nano needs a one-time download of about 500 MB. Both engines run on your iPhone.")
            }

            if test.apple != nil || test.cohere != nil {
                Section("Same recording") {
                    let layout = textSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                        : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                    layout {
                        result("Apple Speech", test.apple)
                        result("Cohere Nano", test.cohere)
                    }
                    .textSelection(.enabled)
                    .padding(.vertical, 4)
                }
            }
        }
        .navigationTitle("Compare transcription")
        .navigationBarTitleDisplayMode(.inline)
        .task { await test.checkSetup() }
        .onDisappear { test.cancel() }
        .onChange(of: scene) {
            if scene == .background { test.cancel() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.didBecomeInactiveNotification)) { _ in
            test.interruptRecording()
        }
    }

    private func result(_ name: String, _ result: SpeechComparison.Result?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(name).font(.headline)
            if let result {
                Text(result.text)
                if let elapsed = result.elapsed {
                    Text(elapsed.formatted(.number.precision(.fractionLength(2))) + " s")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Processing time " + elapsed.formatted(.number.precision(.fractionLength(2))) + " seconds")
                }
            } else {
                Text("Waiting…").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
private final class SpeechComparison: ObservableObject {
    struct Result {
        let text: String
        let elapsed: Double?
    }

    @Published private(set) var modelsReady = false
    @Published private(set) var recording = false
    @Published private(set) var status: String?
    @Published private(set) var error: String?
    @Published private(set) var downloadProgress: (completed: Int, total: Int)?
    @Published private(set) var apple: Result?
    @Published private(set) var cohere: Result?
    var busy: Bool { status != nil }

    private let microphone = ComparisonRecorder()
    private let nano = CohereSpeech()
    private var job: Task<Void, Never>?
    private var generation = UUID()

    init() {
        microphone.didReachLimit = { [weak self] in self?.stop() }
        microphone.didFail = { [weak self] in self?.interruptRecording() }
    }

    func checkSetup() async {
        guard CohereSpeech.isPrepared, !busy else { return }
        let appleReady = (try? await LocalSpeech.module()) != nil
        if !Task.isCancelled, !busy { modelsReady = appleReady }
    }

    func prepare() {
        guard !busy else { return }
        error = nil
        status = "Preparing Apple Speech…"
        let id = generation
        job = Task { [weak self, nano] in
            do {
                _ = try await LocalSpeech.module(install: true)
                try Task.checkCancellation()
                self?.status = "Preparing Cohere Nano…"
                try await nano.prepare { [weak self] progress in
                    if case let .downloading(completed, total) = progress.phase {
                        Task { @MainActor in
                            guard let self, self.generation == id, self.busy else { return }
                            self.downloadProgress = (completed, total)
                        }
                    }
                }
                guard let self, generation == id else { return }
                modelsReady = true
            } catch {
                guard let self, generation == id else { return }
                self.error = error.localizedDescription
            }
            guard let self, generation == id else { return }
            downloadProgress = nil
            status = nil
        }
    }

    func start() {
        guard modelsReady, !busy, !recording else { return }
        error = nil
        status = "Opening microphone…"
        let id = generation
        job = Task { [weak self] in
            let granted = await AVAudioApplication.requestRecordPermission()
            guard let self, generation == id else { return }
            defer { status = nil }
            do {
                guard granted else { throw VoiceError("Allow microphone access in Settings to record.") }
                try microphone.start()
                apple = nil
                cohere = nil
                recording = true
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func stop() {
        guard recording else { return }
        recording = false
        let clip: Clip
        do {
            clip = try microphone.stop()
        } catch {
            self.error = error.localizedDescription
            return
        }

        status = "Running Apple Speech…"
        let id = generation
        job = Task { [weak self, nano] in
            let apple = await Self.measure {
                let audio = AsyncStream<Clip> { $0.yield(clip); $0.finish() }
                return try await LocalSpeech().transcribe(audio, preview: nil)
            }
            guard !Task.isCancelled, self?.generation == id else { return }
            self?.apple = apple
            self?.status = "Running Cohere Nano…"
            let cohere = await Self.measure { try await nano.transcribe(clip) }
            guard let self, generation == id else { return }
            self.cohere = cohere
            status = nil
        }
    }

    func interruptRecording() {
        guard recording else { return }
        cancel()
        error = "Recording was interrupted. Try again."
    }

    func cancel() {
        generation = UUID()
        job?.cancel()
        job = nil
        microphone.discard()
        recording = false
        status = nil
        downloadProgress = nil
    }

    private static func measure(_ transcribe: () async throws -> String) async -> Result {
        let clock = ContinuousClock()
        let start = clock.now
        do {
            let text = try await transcribe().trimmingCharacters(in: .whitespacesAndNewlines)
            let elapsed = start.duration(to: clock.now).components
            return Result(text: text.isEmpty ? "No speech detected." : text,
                          elapsed: Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
        } catch {
            return Result(text: error.localizedDescription, elapsed: nil)
        }
    }
}
