import SwiftUI
import WebKit

@MainActor final class Session: NSObject, ObservableObject, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    enum Phase: Equatable { case ready, starting, recording, stopping, processing, review(String), error(String) }
    @Published private(set) var phase = Phase.ready
    @Published private(set) var showsBackspace = false
    @Published private(set) var preview = ""
    @Published private(set) var seconds = 0
    @Published private(set) var levels = Array(repeating: Float(0), count: 29)
    var validateStart: () -> String? = { nil }
    var targetValid: () -> Bool = { true }
    var insert: (String) -> Void = { _ in }
    weak var surface: UIView?
    private var web: WKWebView?
    private var clip = Clip()
    private var generation = UUID()
    private var audioFeed: AsyncStream<Clip>.Continuation?
    private var live: Task<String, Error>?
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
    private let previewEnabled: () async -> Bool
    init(engine: TranscriptionEngine = LocalSpeech(),
         previewEnabled: @escaping () async -> Bool = { await VoicePreferences.livePreview.isEnabled() }) {
        self.engine = engine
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
            showsBackspace = false
            if let problem = validateStart() { fail(problem); return }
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
            guard let surface, surface.window != nil,
                  let url = Bundle.main.url(forResource: "Capture", withExtension: "html"),
                  let html = try? String(contentsOf: url, encoding: .utf8) else {
                fail("Microphone unavailable."); return
            }
            phase = .starting
            beginTranscription()
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.allowsInlineMediaPlayback = true
            config.mediaTypesRequiringUserActionForPlayback = []
            config.userContentController.add(self, name: "voice")
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
            web = view
            view.alpha = 0.01
            view.uiDelegate = self
            view.navigationDelegate = self
            surface.addSubview(view)
            view.loadHTMLString(html, baseURL: URL(string: "https://voice.invalid/"))
            deadline = Date().addingTimeInterval(8)
            watch()
        default: break
        }
    }

    private func heartbeat() { web?.evaluateJavaScript("beat()") }

    private func watch() {
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { return }
                guard targetValid(), surface?.window != nil else { cancel(); return }
                if Date() > deadline || (phase == .recording && Date().timeIntervalSince(lastAudio) > 3) {
                    fail("Timed out. Tap the mic to retry."); return
                }
                heartbeat()
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === web, phase == .starting else { return }
        webView.evaluateJavaScript("void begin()")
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
        let allowed = webView === web && phase == .starting && targetValid() &&
            frame.isMainFrame && origin.protocol == "https" && origin.host == "voice.invalid" && type == .microphone
        decisionHandler(allowed ? .grant : .deny)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === web { fail("Microphone interrupted.") }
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
        case "denied": fail("WebKit denied microphone access.")
        case "unavailable": fail("WebKit couldn’t open the microphone.")
        default: fail("Microphone interrupted. Tap to retry.")
        }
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
        live = Task { [engine, previewEnabled] in
            let handler = await previewEnabled() ? update : nil
            try Task.checkCancellation()
            return try await engine.transcribe(chunks, preview: handler)
        }
    }

    func receiveAudio(_ bytes: Data, rate: Double) throws {
        guard phase == .starting || phase == .recording || phase == .stopping else { return }
        let start = clip.samples.count
        let level = try clip.append(bytes, rate: rate)
        lastAudio = Date()
        if phase == .starting {
            phase = .recording
            deadline = Date().addingTimeInterval(Double(Clip.limit + 3))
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

    // Only WebKit's stop acknowledgement closes the stream on device. Until then
    // even a complete phrase is just a preview and may never reach the host.
    private func captureEnded() {
        guard phase == .stopping, let live, targetValid() else { cancel(); return }
        releaseMic()
        phase = .processing
        deadline = Date().addingTimeInterval(20)
        audioFeed?.finish()
        audioFeed = nil
        let id = generation
        job = Task { [weak self, engine] in
            do {
                let result: String
                do {
                    result = try await live.value
                } catch {
                    // A live analyzer failure can still be recovered locally after stop.
                    try Task.checkCancellation()
                    guard let audio = self?.clip, audio.duration > 0.12 else { throw error }
                    let replay = AsyncStream<Clip> { $0.yield(audio); $0.finish() }
                    result = try await engine.transcribe(replay, preview: nil)
                }
                guard let self, generation == id, phase == .processing else { return }
                guard targetValid() else { cancel(); return }
                let text = result.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { fail("No speech detected."); return }
                if reachedLimit {
                    clip = Clip()
                    self.live = nil
                    deadline = .distantFuture
                    preview = text
                    phase = .review(text)
                } else {
                    commit(text)
                }
            } catch {
                guard let self, generation == id else { return }
                fail((error as? VoiceError)?.message ?? "Transcription failed. Try again.")
            }
        }
    }

    private func commit(_ text: String) {
        guard targetValid() else { cancel(); return }
        cancel()
        insert(text)
        showsBackspace = true
    }

    private func releaseMic() {
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "voice")
        web?.evaluateJavaScript("window.endCapture?.()")
        web?.setMicrophoneCaptureState(.none, completionHandler: nil)
        web?.removeFromSuperview()
        web = nil
    }

    func cancel() {
        #if targetEnvironment(simulator)
        simulation?.cancel()
        simulation = nil
        #endif
        generation = UUID()
        watchdog?.cancel()
        watchdog = nil
        live?.cancel()
        live = nil
        audioFeed?.finish()
        audioFeed = nil
        preview = ""
        showsBackspace = false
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
