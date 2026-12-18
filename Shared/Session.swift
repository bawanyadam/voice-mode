import OSLog
import SwiftUI
import WebKit

@MainActor final class Session: NSObject, ObservableObject, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    enum Phase: Equatable { case ready, starting, recording, stopping, processing, review(String), error(String) }
    @Published private(set) var phase = Phase.ready
    enum TrialResult { case cohere, appleFallback }
    @Published private(set) var trialResult: TrialResult?
    @Published private(set) var preview = ""
    @Published private(set) var showsPreview = false
    @Published private(set) var seconds = 0
    @Published private(set) var levels = Array(repeating: Float(0), count: 29)
    var validateStart: () -> String? = { nil }
    var targetValid: () -> Bool = { true }
    var insert: (String) -> Void = { _ in }
    weak var surface: UIView?
    private var web: WKWebView?
    private var pageLoad: WKNavigation?
    private var capturePageReady = false
    private var captureRequested = false
    private var forcingMicStop = false
    private var startTap: ContinuousClock.Instant?
    private static let captureLog = Logger(subsystem: "com.adamgb.voicekeyboard", category: "Capture")
    private static let transcriptionTimeout: TimeInterval = 20
    // Give short messages a fast fallback when Nano is still loading.
    private static let batchLoadTimeout: TimeInterval = 3
    private var clip = Clip()
    private var generation = UUID()
    private var audioFeed: AsyncStream<Clip>.Continuation?
    private var live: Task<String?, Error>?
    private var draft: Task<Void, Never>?
    private enum BatchStep: String { case closingPreview, loadingModel, decoding }
    private var batchStep: BatchStep?
    private var batchSelection: Task<Bool, Never>?
    private var batchResult: Task<String, Error>?
    private var finishedRecording: AsyncStream<Clip>.Continuation?
    private var reachedLimit = false
    private var job: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var lastAudio = Date()
    private var deadline = Date()
    #if targetEnvironment(simulator)
    var simulate = false
    private var simulation: Task<Void, Never>?
    #endif
    private let engine: TranscriptionEngine
    private let batchEngine: BatchTranscriptionEngine?
    private let previewEnabled: () async -> Bool
    init(engine: TranscriptionEngine = LocalSpeech(),
         batchEngine: BatchTranscriptionEngine? = nil,
         previewEnabled: @escaping () async -> Bool = { await VoicePreferences.livePreview.isEnabled() }) {
        self.engine = engine
        self.batchEngine = batchEngine
        self.previewEnabled = previewEnabled
    }

    var active: Bool {
        switch phase { case .ready, .error: false; default: true }
    }

    func tap() {
        switch phase {
        case .recording: stop(atLimit: false)
        case .review(let text): commit(text)
        case .starting: cancel()
        case .ready, .error:
            let tapped = ContinuousClock.now
            trialResult = nil
            if let problem = validateStart() { fail(problem); return }
            KeyboardDiagnostics.record("record tap")
            preloadBatchEngine()
            #if targetEnvironment(simulator)
            if simulate {
                phase = .recording
                beginTranscription()
                simulation = Task { [weak self] in
                    for tick in 1...600 {
                        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                        guard let self, phase == .recording else { return }
                        seconds = tick / 10
                        levels = Array(levels.dropFirst()) + [.random(in: 0.05...1)]
                    }
                    self?.stop(atLimit: true)
                }
                return
            }
            #endif
            prepareCapturePage()
            guard web != nil else {
                fail("Microphone unavailable."); return
            }
            startTap = tapped
            phase = .starting
            deadline = Date().addingTimeInterval(8)
            watch()
            startCaptureIfReady()
        default: break
        }
    }

    // Load the inert capture page while the keyboard is visible. Only the tap
    // path moves into .starting and can authorize microphone access.
    func prepareCapturePage() {
        guard !active, web == nil, let surface, surface.window != nil,
              let url = Bundle.main.url(forResource: "Capture", withExtension: "html"),
              let html = try? String(contentsOf: url, encoding: .utf8) else { return }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(self, name: "voice")
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        web = view
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        view.uiDelegate = self
        view.navigationDelegate = self
        surface.addSubview(view)
        pageLoad = view.loadHTMLString(html, baseURL: URL(string: "https://voice.invalid/"))
    }

    private func startCaptureIfReady() {
        guard capturePageReady, !captureRequested, phase == .starting, let web else { return }
        guard targetValid(), surface?.window != nil else { cancel(); return }
        captureRequested = true
        web.evaluateJavaScript("void begin()")
    }

    private func heartbeat() { web?.evaluateJavaScript("beat()") }

    private func watch() {
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { return }
                guard targetValid(), surface?.window != nil else { cancel(); return }
                checkDeadline(at: Date())
                heartbeat()
            }
        }
    }

    func checkDeadline(at now: Date) {
        guard now > deadline || (phase == .recording && now.timeIntervalSince(lastAudio) > 3) else { return }
        KeyboardDiagnostics.record("timeout \(batchStep?.rawValue ?? "other")")
        if phase == .stopping, !forcingMicStop, web != nil {
            forceMicrophoneStop()
        } else if phase == .processing, let batchStep, clip.duration > 0.12 {
            Self.captureLog.error("Cohere take timed out at \(batchStep.rawValue, privacy: .public)")
            useAppleFallback()
        } else {
            Self.captureLog.error("Timed out in \(String(describing: self.phase), privacy: .public)")
            fail("Timed out. Tap to retry.")
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === web, let pageLoad, navigation === pageLoad else { return }
        capturePageReady = true
        startCaptureIfReady()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        capturePageFailed(webView, navigation: navigation)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        capturePageFailed(webView, navigation: navigation)
    }

    private func capturePageFailed(_ webView: WKWebView, navigation: WKNavigation?) {
        guard webView === web, let pageLoad, navigation === pageLoad else { return }
        if phase == .starting { fail("Couldn’t open the microphone. Tap to retry.") }
        else { releaseMic() }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let allowed = action.targetFrame?.isMainFrame == true &&
            ["about:blank", "https://voice.invalid/"].contains(action.request.url?.absoluteString ?? "")
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let allowed = webView === web && captureRequested && phase == .starting && targetValid() &&
            frame.isMainFrame && origin.protocol == "https" && origin.host == "voice.invalid" && type == .microphone
        decisionHandler(allowed ? .grant : .deny)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === web else { return }
        if active { fail("Microphone interrupted.") }
        else { releaseMic() }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let web, message.webView === web, message.frameInfo.isMainFrame,
              let body = message.body as? [String: Any] else { return }
        switch body["type"] as? String {
        case "pcm":
            guard phase == .starting || phase == .recording || phase == .stopping,
                  let rate = body["rate"] as? Double, let encoded = body["bytes"] as? String,
                  let bytes = Data(base64Encoded: encoded) else { fail("Audio interrupted."); return }
            do { try receiveAudio(bytes, rate: rate) }
            catch { fail("Audio interrupted.") }
        case "done" where phase == .stopping:
            captureEnded()
        case "error" where phase == .stopping:
            forceMicrophoneStop()
        case "denied": fail("WebKit denied microphone access.")
        case "unavailable": fail("WebKit couldn’t open the microphone.")
        default: fail("Microphone interrupted. Tap to retry.")
        }
    }

    // Appearance and Record share one pending load. Retry a busy or disabled
    // engine on the tap if the appearance check already finished.
    func preloadBatchEngine() {
        guard batchSelection == nil, let batchEngine else { return }
        let id = generation
        batchSelection = Task { [weak self] in
            let enabled = await batchEngine.isEnabled()
            guard let self, generation == id, !Task.isCancelled else { return false }
            guard enabled else {
                batchSelection = nil
                KeyboardDiagnostics.record("batch unavailable")
                return false
            }
            let (stream, feed) = AsyncStream.makeStream(of: Clip.self)
            finishedRecording = feed
            batchResult = Task { [weak self] in
                try await batchEngine.transcribe(BatchRecording(stream: stream)) { [weak self] in
                    guard let self, generation == id, phase == .processing,
                          batchStep == .loadingModel, !Task.isCancelled else { return }
                    batchStep = .decoding
                    KeyboardDiagnostics.record("model ready")
                    deadline = Date().addingTimeInterval(Self.transcriptionTimeout)
                }
            }
            return true
        }
    }

    private func cancelBatch() {
        batchSelection?.cancel()
        batchSelection = nil
        batchResult?.cancel()
        batchResult = nil
        finishedRecording?.finish()
        finishedRecording = nil
    }

    private func beginTranscription() {
        let id = generation
        let (chunks, feed) = AsyncStream.makeStream(of: Clip.self)
        audioFeed = feed
        let update: PreviewHandler = { [weak self] text in
            guard let self, generation == id, phase == .recording else { return }
            guard targetValid() else { cancel(); return }
            if preview != text { preview = text }
        }
        // Read once per take, even if iOS keeps the keyboard alive between apps.
        live = Task { [weak self, engine, batchSelection, previewEnabled] in
            let handler = await previewEnabled() ? update : nil
            let useBatchEngine = await batchSelection?.value == true
            KeyboardDiagnostics.record("batch \(useBatchEngine) preview \(handler != nil)")
            try Task.checkCancellation()
            guard self?.generation == id else { throw CancellationError() }
            self?.showsPreview = handler != nil
            if useBatchEngine {
                if let handler, self?.phase == .recording {
                    self?.draft = Task {
                        defer { feed.finish() }
                        _ = try? await engine.transcribe(chunks, preview: handler)
                    }
                    return nil
                }
                feed.finish()
                self?.audioFeed = nil
                return nil
            }
            return try await engine.transcribe(chunks, preview: handler)
        }
    }

    func receiveAudio(_ bytes: Data, rate: Double) throws {
        guard phase == .starting || phase == .recording || phase == .stopping else { return }
        let start = clip.samples.count
        let level = try clip.append(bytes, rate: rate)
        lastAudio = Date()
        if phase == .starting {
            if let startTap {
                KeyboardDiagnostics.record("first audio")
                let elapsed = startTap.duration(to: .now).components
                let milliseconds = elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
                Self.captureLog.info("Tap to first audio: \(milliseconds, privacy: .public) ms")
            }
            phase = .recording
            deadline = Date().addingTimeInterval(Double(Clip.limit + 3))
            beginTranscription()
        }
        // Copy only the new frames so appending to the fallback clip stays inexpensive.
        if clip.samples.count > start {
            audioFeed?.yield(Clip(samples: Array(clip.samples[start...]), rate: rate))
        }
        levels = Array(levels.dropFirst()) + [level]
        seconds = Int(clip.duration)
        if seconds >= Clip.limit { stop(atLimit: true) }
    }

    private func stop(atLimit: Bool) {
        guard phase == .recording else { return }
        reachedLimit = atLimit
        phase = .stopping
        KeyboardDiagnostics.record("stop requested, seconds \(clip.duration)")
        deadline = Date().addingTimeInterval(2)
        #if targetEnvironment(simulator)
        if simulate {
            simulation?.cancel()
            captureEnded()
            return
        }
        #endif
        web?.evaluateJavaScript("endCapture()")
    }

    private func forceMicrophoneStop() {
        guard let web, !forcingMicStop else { return }
        forcingMicStop = true
        KeyboardDiagnostics.record("native stop requested")
        deadline = Date().addingTimeInterval(2)
        Self.captureLog.notice("Using native microphone shutdown after a missing WebKit stop reply.")
        web.setMicrophoneCaptureState(.none) { [weak self, weak web] in
            guard let self, let web, self.web === web, phase == .stopping,
                  web.microphoneCaptureState == .none else { return }
            captureEnded()
        }
    }

    // Start final transcription only after WebKit or native shutdown acknowledges Stop.
    private func captureEnded() {
        guard phase == .stopping, let live, targetValid() else { cancel(); return }
        releaseMic()
        phase = .processing
        KeyboardDiagnostics.record("stop acknowledged")
        deadline = Date().addingTimeInterval(Self.transcriptionTimeout)
        Self.captureLog.info("Microphone stopped. Resolving transcription engine.")
        audioFeed?.finish()
        audioFeed = nil
        let id = generation
        let audio = clip
        job = Task { [weak self, engine] in
            do {
                let liveResult: Result<String?, Error> = await live.result
                try Task.checkCancellation()
                let result: String
                let trialResult: TrialResult?
                switch liveResult {
                case .success(.some(let text)):
                    result = text
                    trialResult = nil
                case .success(nil):
                    guard let batchResult = self?.batchResult else { throw VoiceError("Transcription unavailable.") }
                    // Close the live preview before handing off the complete recording.
                    if let draft = self?.draft {
                        self?.batchStep = .closingPreview
                        Self.captureLog.info("Closing Apple transcript preview.")
                        draft.cancel()
                        KeyboardDiagnostics.record("waiting for preview shutdown")
                        await draft.value
                        KeyboardDiagnostics.record("preview shutdown returned")
                    }
                    try Task.checkCancellation()
                    self?.batchStep = .loadingModel
                    KeyboardDiagnostics.record("batch requested")
                    self?.deadline = Date().addingTimeInterval(Self.batchLoadTimeout)
                    self?.finishedRecording?.yield(audio)
                    self?.finishedRecording?.finish()
                    self?.finishedRecording = nil
                    do {
                        result = try await batchResult.value
                        trialResult = .cohere
                    } catch {
                        try Task.checkCancellation()
                        self?.useAppleFallback()
                        return
                    }
                case .failure(let error):
                    guard audio.duration > 0.12 else { throw error }
                    self?.deadline = Date().addingTimeInterval(Self.transcriptionTimeout)
                    result = try await engine.transcribe(Self.replay(audio), preview: nil)
                    trialResult = nil
                }
                guard let self, generation == id, !Task.isCancelled else { return }
                finishTranscription(result, trialResult: trialResult)
            } catch {
                guard let self, generation == id, !Task.isCancelled else { return }
                fail((error as? VoiceError)?.message ?? "Transcription failed. Try again.")
            }
        }
    }

    private func useAppleFallback() {
        KeyboardDiagnostics.record("Apple replay")
        guard targetValid() else { cancel(); return }
        batchStep = nil
        cancelBatch()
        job?.cancel()
        deadline = Date().addingTimeInterval(Self.transcriptionTimeout)
        let id = generation
        let audio = clip
        job = Task { [weak self, engine] in
            do {
                let result = try await engine.transcribe(Self.replay(audio), preview: nil)
                guard let self, generation == id, !Task.isCancelled else { return }
                finishTranscription(result, trialResult: .appleFallback)
            } catch {
                guard let self, generation == id, !Task.isCancelled else { return }
                fail((error as? VoiceError)?.message ?? "Transcription failed. Try again.")
            }
        }
    }

    private func finishTranscription(_ result: String, trialResult: TrialResult?) {
        KeyboardDiagnostics.record("final result \(String(describing: trialResult))")
        guard phase == .processing else { return }
        guard targetValid() else { cancel(); return }
        let text = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { fail("No speech detected."); return }
        self.trialResult = trialResult
        batchStep = nil
        if reachedLimit {
            clip = Clip()
            live = nil
            deadline = .distantFuture
            preview = text
            phase = .review(text)
        } else {
            commit(text)
        }
    }

    private static func replay(_ clip: Clip) -> AsyncStream<Clip> {
        AsyncStream { $0.yield(clip); $0.finish() }
    }

    static func keyboardInsertion(_ text: String, contextAfter: String?) -> String {
        // Separate consecutive takes without changing spacing when editing mid-message.
        guard contextAfter?.isEmpty != false, text.last?.isWhitespace == false else { return text }
        return text + " "
    }

    private func commit(_ text: String) {
        guard targetValid() else { cancel(); return }
        KeyboardDiagnostics.record("commit")
        let result = trialResult
        cancel()
        insert(text)
        trialResult = result
    }

    private func releaseMic() {
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "voice")
        web?.evaluateJavaScript("window.endCapture?.()")
        web?.setMicrophoneCaptureState(.none, completionHandler: nil)
        web?.removeFromSuperview()
        web = nil
        pageLoad = nil
        capturePageReady = false
        captureRequested = false
        forcingMicStop = false
        startTap = nil
    }

    func cancel() {
        if active { KeyboardDiagnostics.record("reset \(batchStep?.rawValue ?? "other")") }
        #if targetEnvironment(simulator)
        simulation?.cancel()
        simulation = nil
        #endif
        generation = UUID()
        watchdog?.cancel()
        watchdog = nil
        live?.cancel()
        live = nil
        draft?.cancel()
        draft = nil
        cancelBatch()
        batchStep = nil
        audioFeed?.finish()
        audioFeed = nil
        preview = ""
        showsPreview = false
        trialResult = nil
        reachedLimit = false
        job?.cancel()
        job = nil
        releaseMic()
        clip = Clip()
        seconds = 0
        levels = Array(repeating: 0, count: 29)
        phase = .ready
    }

    private func fail(_ message: String) { cancel(); phase = .error(message) }
}
