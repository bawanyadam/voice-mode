import UIKit
import SwiftUI
import AVFoundation

final class KeyboardController: UIInputViewController {
    private let session = Session(batchEngine: CohereKeyboard.shared)
    private let keyboardView = VoiceInputView.makePanel()
    private var original: Target?
    private var deletingBackward = false
    private struct Target: Equatable {
        let document: UUID
        let before: Int?
        let after: Int?
        let selection: Int?
        init(_ proxy: UITextDocumentProxy) {
            document = proxy.documentIdentifier
            before = proxy.documentContextBeforeInput?.hashValue
            after = proxy.documentContextAfterInput?.hashValue
            selection = proxy.selectedText?.hashValue
        }
    }
    override func loadView() {
        view = keyboardView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        hasDictationKey = true
        // The extension's native recording status doesn't reflect the app's grant.
        // WebKit checks microphone authorization when the user taps Record.
        session.validateStart = { [weak self] in
            guard let self, hasFullAccess else { return "Enable Allow Full Access in Settings." }
            original = Target(textDocumentProxy)
            return nil
        }
        session.targetValid = { [weak self] in
            guard let self, viewIfLoaded?.window != nil, hasFullAccess else { return false }
            return original == Target(textDocumentProxy)
        }
        session.insert = { [weak self] text in
            guard let self else { return }
            original = nil
            let proxy = textDocumentProxy
            proxy.insertText(Session.keyboardInsertion(text, contextAfter: proxy.documentContextAfterInput))
            if hasFullAccess { session.prepareCapturePage() }
        }
        let panel = Panel(session: session, presentation: keyboardView.presentation, keyboardSwitch: { [weak self] pressed in
            guard let self else { return nil }
            return KeyboardSwitchKey(owner: self, pressed: pressed)
        }, delete: { [weak self] in self?.deleteBackward() })
        let host = UIHostingController(rootView: panel)
        addChild(host)
        keyboardView.embed(host)
        host.didMove(toParent: self)
        NotificationCenter.default.addObserver(self, selector: #selector(interrupt),
            name: AVAudioSession.interruptionNotification, object: nil)
    }

    @objc private func interrupt() { session.cancel(); original = nil }

    private func deleteBackward() {
        let proxy = textDocumentProxy
        guard session.active else { proxy.deleteBackward(); return }
        let before = Target(proxy)
        guard session.phase == .recording, before == original else { interrupt(); return }

        // Authorize the keyboard's own edit while preserving the focus guard.
        deletingBackward = true
        defer { deletingBackward = false }
        proxy.deleteBackward()
        let after = Target(proxy)
        guard session.phase == .recording, after.document == before.document else { interrupt(); return }
        original = after
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        keyboardView.beginPresentation()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        keyboardView.measurePresentation()
        guard hasFullAccess else { return }
        KeyboardDiagnostics.record("keyboard appeared")
        session.preloadBatchEngine()
        session.prepareCapturePage()
    }

    override func viewWillDisappear(_ animated: Bool) {
        interrupt()
        super.viewWillDisappear(animated)
    }

    override func viewDidDisappear(_ animated: Bool) {
        keyboardView.endPresentation()
        super.viewDidDisappear(animated)
    }

    override func textWillChange(_ textInput: UITextInput?) {
        if session.active, !deletingBackward { interrupt() }
    }
    override func selectionWillChange(_ textInput: UITextInput?) {
        if session.active, !deletingBackward { interrupt() }
    }
}
