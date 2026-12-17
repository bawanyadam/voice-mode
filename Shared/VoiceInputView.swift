import SwiftUI
import UIKit

final class VoiceInputView: UIInputView {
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
