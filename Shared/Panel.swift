import SwiftUI
import UIKit

private struct CaptureSurface: UIViewRepresentable {
    let session: Session
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        session.surface = view
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

struct Globe: UIViewRepresentable {
    let owner: UIInputViewController
    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "globe"), for: .normal)
        button.tintColor = .label
        button.accessibilityLabel = "Next keyboard"
        button.addTarget(owner, action: #selector(UIInputViewController.handleInputModeList(from:with:)), for: .allTouchEvents)
        return button
    }
    func updateUIView(_ view: UIButton, context: Context) {}
}

enum VoicePanelLayout {
    case compact, standard

    // UIKit exposes field traits, not whether the previous keyboard displayed suggestions.
    static func forField(type: UIKeyboardType?, autocorrection: UITextAutocorrectionType?) -> Self {
        guard autocorrection != .no else { return .compact }
        switch type ?? .default {
        case .default, .twitter, .asciiCapable: return .standard
        default: return .compact
        }
    }
}

struct Panel: View {
    @ObservedObject var session: Session
    var layout: VoicePanelLayout = .compact
    var globe: (() -> Globe?)? = nil
    var delete: (() -> Void)? = nil
    private var recording: Bool { session.phase == .recording }
    private var busy: Bool { session.phase == .processing || session.phase == .stopping }
    private var status: String {
        switch session.phase {
        case .ready: "Ready to dictate"
        case .starting: "Starting microphone…"
        case .recording: String(format: "%02d:%02d / 01:00", session.seconds / 60, session.seconds % 60)
        case .stopping: "Stopping…"
        case .processing: "Transcribing on device…"
        case .error(let message): message
        }
    }
    var body: some View {
        // Use the prediction row's 44 points above the mic so its reach stays constant.
        let wave: CGFloat = layout == .standard ? 40 : 16
        let diameter: CGFloat = 92
        VStack(spacing: 4) {
            HStack(spacing: 0) {
                Group {
                    if session.active || session.phase != .ready {
                        Button { session.cancel() } label: {
                            Image(systemName: "xmark").frame(width: 44, height: 44)
                        }.accessibilityLabel("Cancel")
                    } else if let key = globe?() { key }
                    else { Color.clear }
                }.frame(width: 44, height: 44)
                Text(status).font(.subheadline.weight(.medium)).monospacedDigit()
                    .foregroundStyle(recording ? Color.red : .secondary)
                    .multilineTextAlignment(.center).minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity)
                Group {
                    if session.active, let key = globe?() { key }
                    else if !session.active, let delete {
                        Button(action: delete) {
                            Image(systemName: "delete.left").frame(width: 44, height: 44)
                        }.accessibilityLabel("Delete backward")
                    } else { Color.clear }
                }.frame(width: 44, height: 44)
            }.font(.title2).tint(.primary).frame(height: 44)
                .padding(.top, layout == .standard ? 12 : 0)
            Color.clear.frame(height: wave).overlay {
                if recording {
                    HStack(spacing: 4) {
                        ForEach(session.levels.indices, id: \.self) { i in
                            Capsule().frame(width: 3, height: 3 + CGFloat(session.levels[i]) * (wave - 3))
                        }
                    }
                }
            }.accessibilityHidden(true)
                .padding(.bottom, layout == .standard ? 8 : 0)
            Button { session.tap() } label: {
                ZStack {
                    Circle().fill(recording ? Color.red : Color.primary)
                    if busy || session.phase == .starting {
                        ProgressView().tint(Color(uiColor: .systemBackground)).scaleEffect(1.3)
                    } else {
                        Image(systemName: recording ? "stop.fill" : "mic.fill")
                            .font(.system(size: diameter * 0.41, weight: .medium))
                            .foregroundStyle(recording ? Color.white : Color(uiColor: .systemBackground))
                    }
                }.frame(width: diameter, height: diameter)
            }.buttonStyle(.plain).disabled(busy)
                .accessibilityLabel(recording ? "Stop and transcribe" : session.phase == .starting ? "Cancel startup" : busy ? status : "Record")
            Text(recording ? "Tap to finish" : session.active ? "" : "Tap to record")
                .font(.subheadline).foregroundStyle(.secondary).frame(height: 22)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity)
        .background(CaptureSurface(session: session))
        .sensoryFeedback(.selection, trigger: recording)
        .onDisappear { session.cancel() }
    }
}
