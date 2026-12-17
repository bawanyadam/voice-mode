import UIKit

final class VoiceInputView: UIInputView {
    private static let panelHeight: CGFloat = 236

    // Report the final height even before the hosting controller is attached.
    // UIKit chooses the width based on the host and orientation.
    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.panelHeight)
    }

    static func makePanel() -> VoiceInputView {
        let panel = VoiceInputView(
            frame: CGRect(x: 0, y: 0, width: 0, height: panelHeight),
            inputViewStyle: .keyboard
        )
        panel.allowsSelfSizing = true
        let height = panel.heightAnchor.constraint(equalToConstant: panelHeight)
        height.priority = .defaultHigh
        height.isActive = true
        return panel
    }
}
