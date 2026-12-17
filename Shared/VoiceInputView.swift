import OSLog
import SwiftUI
import UIKit

// Build 64 on device: only the 216 → 236 presentation lacked the system's
// 17-point top gap. Remember the first keyboard frame, not the settled height.
@MainActor @Observable final class KeyboardPresentation {
    private(set) var initialHeight: CGFloat?
    var toolbarInset: CGFloat { initialHeight == 216 ? 17 : 0 }

    func observe(height: CGFloat, screenHeight: CGFloat) {
        guard initialHeight == nil, height > 0, height < screenHeight else { return }
        initialHeight = height
        KeyboardDiagnostics.record("initial keyboard height \(height) toolbar inset \(toolbarInset)")
    }

    func reset() { initialHeight = nil }
}

final class VoiceInputView: UIInputView {
    let presentation = KeyboardPresentation()
    private var measuring = false
    private static let layoutLog = Logger(subsystem: "com.adamgb.voicekeyboard", category: "KeyboardLayout")
    private var lastScreenFrame = CGRect.null
    private var lastTopInset: CGFloat = -1

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Panel.height)
    }

    static func makePanel() -> VoiceInputView {
        let frame = CGRect(x: 0, y: 0, width: 0, height: Panel.height)
        let panel = VoiceInputView(frame: frame, inputViewStyle: .keyboard)
        panel.allowsSelfSizing = true
        let height = panel.heightAnchor.constraint(equalToConstant: Panel.height)
        height.priority = UILayoutPriority(999)
        height.isActive = true
        return panel
    }

    func beginPresentation() {
        presentation.reset()
        measuring = true
    }

    func measurePresentation() {
        guard measuring, let window, bounds.width > 0, bounds.height == window.bounds.height else { return }
        presentation.observe(height: bounds.height, screenHeight: window.screen.bounds.height)
    }

    func endPresentation() {
        measuring = false
        presentation.reset()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        measurePresentation()
        guard let window else { return }
        let frame = convert(bounds, to: window.screen.coordinateSpace)
        let topInset = safeAreaInsets.top
        guard frame != lastScreenFrame || topInset != lastTopInset else { return }
        lastScreenFrame = frame
        lastTopInset = topInset
        KeyboardDiagnostics.record("extension frame \(frame) top inset \(topInset) window \(window.bounds)")
        Self.layoutLog.info("Extension frame \(String(describing: frame), privacy: .public), top safe-area inset \(topInset, privacy: .public)")
    }

    func embed(_ host: UIHostingController<Panel>) {
        let content = host.view!
        content.backgroundColor = .clear
        content.isOpaque = false
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
}
