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

struct Panel: View {
    @ObservedObject var session: Session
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
        GeometryReader { bounds in
            controls(height: bounds.size.height)
        }
        .background(CaptureSurface(session: session))
        .sensoryFeedback(.selection, trigger: recording)
        .onDisappear { session.cancel() }
    }

    private func controls(height: CGFloat) -> some View {
        let compact = height < 202
        let spacing: CGFloat = compact ? 3 : 6
        let wave: CGFloat = compact ? 16 : 26
        let hint = height >= 160
        let reserved = 44 + wave + (hint ? 22 : 0) + spacing * (hint ? 3 : 2)
        let diameter = min(92, max(44, height - reserved - 8))
        return VStack(spacing: spacing) {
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
            Color.clear.frame(height: wave).overlay {
                if recording {
                    HStack(spacing: 4) {
                        ForEach(session.levels.indices, id: \.self) { i in
                            Capsule().frame(width: 3, height: 3 + CGFloat(session.levels[i]) * (wave - 3))
                        }
                    }
                }
            }.accessibilityHidden(true)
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
            if hint {
                Text(recording ? "Tap to finish" : session.active ? "" : "Tap to record")
                    .font(.subheadline).foregroundStyle(.secondary).frame(height: 22)
            }
        }
        .padding(.horizontal, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
