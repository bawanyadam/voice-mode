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
    static let height: CGFloat = 190
    @ObservedObject var session: Session
    var globe: (() -> Globe?)? = nil
    var delete: (() -> Void)? = nil
    private var recording: Bool { session.phase == .recording }
    private var busy: Bool { session.phase == .processing || session.phase == .stopping }
    private var status: String {
        switch session.phase {
        case .ready: "Tap to dictate"
        case .starting: "Starting microphone…"
        case .recording:
            String(format: "%02d:%02d", session.seconds / 60, session.seconds % 60)
                + (session.seconds >= Clip.limit - 10 ? " / 01:00" : "")
        case .stopping: "Stopping…"
        case .processing: "Transcribing on device…"
        case .error(let message): message
        }
    }

    private var cancelLabel: String {
        switch session.phase {
        case .recording, .stopping: "Discard recording"
        case .processing: "Cancel transcription"
        case .error: "Dismiss error"
        default: "Cancel"
        }
    }

    var body: some View {
        VStack(spacing: 13) {
            header
            recordButton
                .frame(maxWidth: .infinity)
                .background {
                    if recording {
                        LevelMeter(levels: session.levels)
                            .padding(.horizontal, 18)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        }
        .padding(.top, 13)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height, alignment: .top)
        .background(CaptureSurface(session: session))
        .sensoryFeedback(.selection, trigger: recording)
        .onDisappear { session.cancel() }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Group {
                if session.phase != .ready {
                    Button { session.cancel() } label: {
                        Image(systemName: "xmark").font(.body.weight(.medium))
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel(cancelLabel)
                } else if let key = globe?() { key }
                else { Color.clear }
            }.frame(width: 44, height: 44)
            HStack(spacing: 7) {
                if recording {
                    Circle().fill(.red).frame(width: 8, height: 8).accessibilityHidden(true)
                }
                Text(status)
                    .font(recording ? .system(size: 18, weight: .semibold) : .body.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.primary.opacity(recording ? 1 : 0.82))
                    .multilineTextAlignment(.center)
                    .lineLimit(2).minimumScaleFactor(0.7)
            }.frame(maxWidth: .infinity)
            Group {
                if session.phase != .ready, let key = globe?() { key }
                else if !session.active, let delete {
                    Button(action: delete) {
                        Image(systemName: "delete.left").font(.title3)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("Delete backward")
                } else { Color.clear }
            }.frame(width: 44, height: 44)
        }
        .padding(.horizontal, 11)
        .tint(.primary)
        .frame(height: 44)
    }

    private var recordButton: some View {
        Button { session.tap() } label: {
            Circle().fill(.clear)
                .frame(width: 88, height: 88)
                .glassEffect(.regular.interactive(), in: .circle)
                .overlay {
                    if busy || session.phase == .starting {
                        ProgressView().tint(.primary).scaleEffect(1.3)
                    } else if recording {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(.red).frame(width: 32, height: 32)
                    } else {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 36, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                }
                .frame(width: 92, height: 92)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityLabel(recording ? "Stop and transcribe" : session.phase == .starting ? "Cancel startup" : busy ? status : "Record")
    }
}

// New samples start beside the button and travel outward on both sides.
private struct LevelMeter: View {
    let levels: [Float]

    var body: some View {
        Canvas { context, size in
            let halfWidth = size.width / 2
            let count = min(levels.count, Int((halfWidth - 58) / 6))
            guard count > 0 else { return }
            var bars = Path()
            for (i, value) in levels.suffix(count).reversed().enumerated() {
                let distance = halfWidth - 1.5 - CGFloat(count - i - 1) * 6
                let taper = min(1, CGFloat(count - i) / 7)
                let height = 3 + CGFloat(value) * 60 * taper
                for x in [halfWidth - distance, halfWidth + distance] {
                    bars.addRoundedRect(in: CGRect(x: x - 1.5, y: (size.height - height) / 2,
                                                   width: 3, height: height),
                                        cornerSize: CGSize(width: 1.5, height: 1.5))
                }
            }
            context.fill(bars, with: .color(.primary.opacity(0.85)))
        }
    }
}
