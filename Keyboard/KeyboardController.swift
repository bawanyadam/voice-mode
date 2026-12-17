import UIKit
import SwiftUI
import AVFoundation

final class KeyboardController: UIInputViewController {
    private let session = Session()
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
        super.loadView()
        // Give the first frame the same height as the eventual Auto Layout result.
        // Preserve UIKit's input view, width and keyboard background.
        let panelHeight: CGFloat = 236
        view.frame.size.height = panelHeight
        let height = view.heightAnchor.constraint(equalToConstant: panelHeight)
        height.priority = .defaultHigh
        height.isActive = true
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
        let panel = Panel(session: session, globe: { [weak self] in
            guard let self, needsInputModeSwitchKey else { return nil }
            return Globe(owner: self)
        }, delete: { [weak self] in self?.textDocumentProxy.deleteBackward() })
        let host = UIHostingController(rootView: panel)
        addChild(host)
        host.view.backgroundColor = .clear
        host.view.isOpaque = false
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)])
        host.didMove(toParent: self)
        NotificationCenter.default.addObserver(self, selector: #selector(interrupt),
            name: AVAudioSession.interruptionNotification, object: nil)
    }
    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        // Resolve the initial host bounds without animating from a temporary size.
        UIView.performWithoutAnimation { view.layoutIfNeeded() }
    }

    @objc private func interrupt() { session.cancel(); original = nil }
    override func viewWillDisappear(_ animated: Bool) {
        interrupt()
        super.viewWillDisappear(animated)
    }
    override func textWillChange(_ textInput: UITextInput?) { if session.active { interrupt() } }
    override func selectionWillChange(_ textInput: UITextInput?) { if session.active { interrupt() } }
}
