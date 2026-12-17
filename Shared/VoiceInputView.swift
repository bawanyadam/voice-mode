import SwiftUI
import UIKit

final class VoiceInputView: UIInputView {
    private weak var host: UIHostingController<Panel>?
    private var controls: UIView? { host?.viewIfLoaded }
    private static let entranceKey = "voiceControlsEntrance"
    private var entrancePending = false

    func prepareEntrance() {
        entrancePending = true
        controls?.layer.removeAnimation(forKey: Self.entranceKey)
    }

    func showControls(reduceMotion: Bool) {
        guard let controls, entrancePending || reduceMotion else { return }
        entrancePending = false
        let layer = controls.layer
        layer.removeAnimation(forKey: Self.entranceKey)
        guard !reduceMotion else { return }

        // The system may already be showing a snapshot. Never fade visible controls back to zero.
        let settle = CABasicAnimation(keyPath: "transform.translation.y")
        settle.fromValue = 4
        settle.toValue = 0
        settle.duration = 0.15
        settle.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(settle, forKey: Self.entranceKey)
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
        self.host = host
        prepareEntrance()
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

    func updateLayout(_ layout: VoicePanelLayout) {
        guard let host, host.rootView.layout != layout else { return }
        host.rootView.layout = layout
        host.view.invalidateIntrinsicContentSize()
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }
}
