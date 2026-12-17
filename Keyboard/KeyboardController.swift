import UIKit
import SwiftUI
import AVFoundation

final class KeyboardController: UIInputViewController {
    private let session = Session()
    private let keyboardView = VoiceInputView.makePanel()
    private var original: Target?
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
            textDocumentProxy.insertText(text)
        }
        let panel = Panel(session: session, layout: fieldLayout, globe: { [weak self] in
            guard let self, needsInputModeSwitchKey else { return nil }
            return Globe(owner: self)
        }, delete: { [weak self] in self?.textDocumentProxy.deleteBackward() })
        let host = UIHostingController(rootView: panel)
        addChild(host)
        keyboardView.embed(host)
        host.didMove(toParent: self)
        NotificationCenter.default.addObserver(self, selector: #selector(interrupt),
            name: AVAudioSession.interruptionNotification, object: nil)
    }

    private var fieldLayout: VoicePanelLayout {
        let proxy = textDocumentProxy
        return .forField(type: proxy.keyboardType, autocorrection: proxy.autocorrectionType)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        keyboardView.updateLayout(fieldLayout)
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        if !session.active { keyboardView.updateLayout(fieldLayout) }
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        // Resolve the initial host bounds without animating from a temporary size.
        UIView.performWithoutAnimation { view.layoutIfNeeded() }
        keyboardView.showControls(reduceMotion: UIAccessibility.isReduceMotionEnabled)
    }

    @objc private func interrupt() { session.cancel(); original = nil }
    override func viewWillDisappear(_ animated: Bool) {
        interrupt()
        super.viewWillDisappear(animated)
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        keyboardView.prepareEntrance()
    }
    override func textWillChange(_ textInput: UITextInput?) { if session.active { interrupt() } }
    override func selectionWillChange(_ textInput: UITextInput?) { if session.active { interrupt() } }
}
