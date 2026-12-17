import SwiftUI
import UIKit

final class VoiceInputView: UIInputView {
    private weak var controls: UIView?

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric,
               height: controls?.intrinsicContentSize.height ?? UIView.noIntrinsicMetric)
    }

    static func makePanel() -> VoiceInputView {
        let panel = VoiceInputView(frame: .zero, inputViewStyle: .keyboard)
        panel.allowsSelfSizing = true
        return panel
    }

    func embed(_ host: UIHostingController<Panel>) {
        host.sizingOptions = .intrinsicContentSize
        let content = host.view!
        content.backgroundColor = .clear
        content.isOpaque = false
        content.translatesAutoresizingMaskIntoConstraints = false
        controls = content
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        invalidateIntrinsicContentSize()
        frame.size.height = content.intrinsicContentSize.height
    }
}
