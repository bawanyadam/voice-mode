import SwiftUI
import UIKit

final class VoiceInputView: UIInputView {
    private weak var controls: UIView?
    private static let entranceKey = "voiceControlsEntrance"

    func showControls(reduceMotion: Bool) {
        guard let layer = controls?.layer else { return }
        layer.removeAnimation(forKey: Self.entranceKey)
        guard !reduceMotion else { return }

        // Animate only presentation. Keep the real frames and hit targets ready from the first tap.
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let settle = CABasicAnimation(keyPath: "transform.translation.y")
        settle.fromValue = 4
        settle.toValue = 0
        let entrance = CAAnimationGroup()
        entrance.duration = 0.15
        fade.duration = entrance.duration
        settle.duration = entrance.duration
        entrance.animations = [fade, settle]
        entrance.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(entrance, forKey: Self.entranceKey)
    }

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
