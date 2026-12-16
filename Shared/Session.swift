import SwiftUI
import WebKit
import AVFoundation

enum Preferences {
    static var shared: UserDefaults? {
        guard let id = Bundle.main.object(forInfoDictionaryKey: "SharedGroup") as? String else { return nil }
        return UserDefaults(suiteName: id)
    }
    static var advance: Bool {
        get { shared?.bool(forKey: "advance") ?? false }
        set { shared?.set(newValue, forKey: "advance") }
    }
}

@MainActor final class Session: NSObject, ObservableObject, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    enum Phase: Equatable { case ready, starting, recording, stopping, processing, error(String) }
    @Published private(set) var phase = Phase.ready
    @Published private(set) var seconds = 0
    @Published private(set) var levels = Array(repeating: Float(0), count: 29)
    var validateStart: () -> String? = { nil }
    var targetValid: () -> Bool = { true }
    var insert: (String) -> Void = { _ in }
    weak var surface: UIView?
    private var web: WKWebView?
    private var clip = Clip()
    private var generation = UUID()
    private var job: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var lastAudio = Date()
    private var deadline = Date()
    #if targetEnvironment(simulator)
    var simulate = false
    private var simulation: Task<Void, Never>?
    #endif
    private let engine: TranscriptionEngine
    init(engine: TranscriptionEngine = LocalSpeech()) { self.engine = engine }

    var active: Bool {
        switch phase { case .ready, .error: false; default: true }
    }

    func tap() {
        switch phase {
        case .recording:
            phase = .stopping
            deadline = Date().addingTimeInterval(2)
            #if targetEnvironment(simulator)
            if simulate {
                simulation?.cancel()
                simulation = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
                    self?.recognize(Clip())
                }
                phase = .processing
                return
            }
            #endif
            web?.evaluateJavaScript("endCapture()")
        case .starting: cancel()
        case .ready, .error:
            if let problem = validateStart() { fail(problem); return }
            #if targetEnvironment(simulator)
            if simulate {
                phase = .recording
                simulation = Task { [weak self] in
                    for tick in 1...600 {
                        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                        guard let self, phase == .recording else { return }
                        seconds = tick / 10
                        levels = Array(levels.dropFirst()) + [.random(in: 0.05...1)]
                    }
                    self?.tap()
                }
                return
            }
            #endif
            guard AVAudioApplication.shared.recordPermission == .granted else {
                fail("Allow the mic in Voice Keyboard first."); return
            }
            guard let surface, surface.window != nil,
                  let url = Bundle.main.url(forResource: "Capture", withExtension: "html"),
                  let html = try? String(contentsOf: url, encoding: .utf8) else {
                fail("Microphone unavailable."); return
            }
            phase = .starting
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
                  let bytes = Data(base64Encoded: encoded),
                  let level = try? clip.append(bytes, rate: rate) else { fail("Audio interrupted."); return }
            lastAudio = Date()
            if phase == .starting {
                phase = .recording
                deadline = Date().addingTimeInterval(Double(Clip.limit + 3))
            }
            levels = Array(levels.dropFirst()) + [level]
            seconds = Int(clip.duration)
            if seconds >= Clip.limit && phase == .recording { tap() }
        case "done" where phase == .stopping:
            guard targetValid() else { cancel(); return }
            releaseMic()
            recognize(clip)
        default: fail("Mic interrupted. Check access and retry.")
        }
    }

    // Only enter inference after the page confirms its tracks have stopped.
    func recognize(_ audio: Clip) {
        clip = Clip()
        phase = .processing
        deadline = Date().addingTimeInterval(20)
        let id = generation
        job = Task { [weak self, engine] in
            do {
                let text = try await engine.transcribe(audio).trimmingCharacters(in: .whitespacesAndNewlines)
                guard let self, generation == id, phase == .processing else { return }
                guard targetValid() else { cancel(); return }
                guard !text.isEmpty else { fail("No speech detected."); return }
                cancel()
                insert(text)
            } catch {
                guard let self, generation == id else { return }
                fail((error as? VoiceError)?.message ?? "Transcription failed. Try again.")
            }
        }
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
