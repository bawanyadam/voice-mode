import CoreML
import FluidAudio
import Foundation

actor CohereSpeech {
    private static let model = CohereAsrConfig.Model.transcribe2Nano
    private static let root = URL.cachesDirectory.appending(path: "TranscriptionComparison")
    private static let precision = "q8"
    private static let folder = root.appending(path: precision)
    private static let revision = "79acae34e5ca9a7f6c21615788db8fd67305423e"
    private static let readyMarker = folder.appending(path: ".prepared-v1")
    static let bundledFolderName = "CohereNano"
    private let inferenceFolder: URL
    private var models: CoherePipeline.LoadedModels?

    init(inferenceFolder: URL? = nil) {
        self.inferenceFolder = inferenceFolder ?? Self.folder
    }

    static func hasModel(in folder: URL) -> Bool {
        [
            ModelNames.CohereTranscribe.encoderV3CompiledFile,
            ModelNames.CohereTranscribe.decoderCacheExternalV4CompiledFile,
            ModelNames.CohereTranscribe.vocab
        ].allSatisfy { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }
    }

    static var isPrepared: Bool {
        FileManager.default.fileExists(atPath: readyMarker.path)
    }

    func prepare(progress: @escaping ProgressHandler) async throws {
        // Use the corrected Neural Engine graphs and skip the optional alignment head.
        ModelRegistry.revisionOverrides[Self.model.repo.remotePath] = Self.revision
        let files = [
            ModelNames.CohereTranscribe.encoderV3CompiledFile,
            ModelNames.CohereTranscribe.decoderCacheExternalV4CompiledFile,
            ModelNames.CohereTranscribe.vocab
        ].map { Self.precision + "/" + $0 }
        try await ModelHub.download(Self.model.repo, subdirectory: Self.precision, to: Self.root,
                                    progressHandler: progress) { path in
            !files.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        try Task.checkCancellation()
        models = try await load()
        try Data().write(to: Self.readyMarker, options: .atomic)
    }

    func preload() async throws {
        if models == nil { models = try await load() }
        try Task.checkCancellation()
    }

    func transcribe(_ clip: Clip) async throws -> String {
        guard clip.duration > 0.12 else { throw VoiceError("Recording too short.") }
        let samples = clip.rate == 16_000 ? clip.samples
            : try AudioConverter(sampleRate: 16_000).resample(clip.samples, from: clip.rate)
        try await preload()
        guard let loaded = models else { throw VoiceError("Model unavailable.") }
        let pipeline = CoherePipeline()
        if clip.duration <= 30 {
            return try await pipeline.transcribe(audio: samples, models: loaded,
                                                 language: .english, transcriptMode: .verbatim).text
        }
        return try await pipeline.transcribeLong(audio: samples, models: loaded,
                                                 language: .english, transcriptMode: .verbatim,
                                                 chunking: .pauseAligned(maxSeconds: 20)).text
    }

    private func load() async throws -> CoherePipeline.LoadedModels {
        let folder = inferenceFolder
        if folder != Self.folder { return try await loadBundledNano() }
        return try await CoherePipeline.loadModels(
            encoderDir: folder, decoderDir: folder, vocabDir: folder,
            model: Self.model, decoderVariant: .v4, wordTimestamps: false
        )
    }

    // FluidAudio's combined loader has no per-model timing callback. Use its
    // public model container for the fixed-shape Nano bundle in the keyboard.
    private func loadBundledNano() async throws -> CoherePipeline.LoadedModels {
        let encoderUnits = CoherePipeline.defaultEncoderComputeUnits
        let decoderUnits = CoherePipeline.defaultDecoderComputeUnits
        let encoder = try await loadComponent("encoder", ModelNames.CohereTranscribe.encoderV3CompiledFile, encoderUnits)
        let decoder = try await loadComponent("decoder", ModelNames.CohereTranscribe.decoderCacheExternalV4CompiledFile, decoderUnits)
        let inputs = decoder.modelDescription.inputDescriptionsByName
        guard let cache = inputs["k_cache_0"]?.multiArrayConstraint,
              cache.shape.map({ $0.intValue }) == [1, 4, 256, 128],
              inputs["attention_mask"]?.multiArrayConstraint?.shape.last?.intValue == 256,
              inputs.keys.filter({ $0.hasPrefix("k_cache_") }).count == 4 else {
            throw VoiceError("Unexpected Nano decoder layout.")
        }
        let data = try Data(contentsOf: inferenceFolder.appending(path: ModelNames.CohereTranscribe.vocab))
        let vocabulary = try JSONDecoder().decode([Int: String].self, from: data)
        return CoherePipeline.LoadedModels(
            encoder: encoder, decoder: decoder, vocabulary: vocabulary, decoderVariant: .v4,
            cacheLength: 256, cacheDataType: cache.dataType, encoderComputeUnits: encoderUnits,
            decoderComputeUnits: decoderUnits, model: Self.model, numDecoderLayers: 4,
            numKVHeads: 4, headDim: 128
        )
    }

    private func loadComponent(_ stage: String, _ file: String, _ units: MLComputeUnits) async throws -> MLModel {
        try Task.checkCancellation()
        let config = MLModelConfiguration()
        config.computeUnits = units
        KeyboardDiagnostics.record("Nano \(stage) loading")
        let start = ContinuousClock.now
        var status = "failed"
        defer {
            let elapsed = start.duration(to: .now).formatted(.units(allowed: [.milliseconds]))
            KeyboardDiagnostics.record("Nano \(stage) \(status) \(elapsed)")
        }
        let model = try await MLModel.load(contentsOf: inferenceFolder.appending(path: file), configuration: config)
        status = "loaded"
        try Task.checkCancellation()
        return model
    }
}
