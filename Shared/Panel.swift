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
    static let height: CGFloat = 236
    private static let buttonDiameter: CGFloat = 120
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
        VStack(spacing: 8) {
            header
            recordButton
                .frame(maxWidth: .infinity)
                .background {
                    if session.phase == .ready {
                        QuietWaveform(buttonRadius: Self.buttonDiameter / 2)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    } else if recording {
                        LevelMeter(levels: session.levels, buttonRadius: Self.buttonDiameter / 2)
                            .padding(.horizontal, 18)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .background(CaptureSurface(session: session))
        .sensoryFeedback(.selection, trigger: recording)
        .onDisappear { session.cancel() }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Group {
                if session.phase != .ready {
                    Button { session.cancel() } label: {
                        Image(systemName: "xmark").font(.title3.weight(.medium))
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel(cancelLabel)
                } else if let key = globe?() { key }
                else { Color.clear }
            }.frame(width: 44, height: 44)
            HStack(spacing: 9) {
                if recording {
                    Circle().fill(.red).frame(width: 10, height: 10).accessibilityHidden(true)
                }
                Text(status)
                    .font(.body.weight(recording ? .semibold : .medium))
                    .monospacedDigit()
                    .foregroundStyle(.primary.opacity(recording ? 1 : 0.82))
                    .multilineTextAlignment(.center)
                    .lineLimit(2).minimumScaleFactor(0.7)
            }.frame(maxWidth: .infinity)
            Group {
                if session.phase != .ready, let key = globe?() { key }
                else if !session.active, let delete {
                    Button(action: delete) {
                        Image(systemName: "delete.left").font(.title2)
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
                .frame(width: Self.buttonDiameter, height: Self.buttonDiameter)
                .glassEffect(.regular.interactive(), in: .circle)
                .overlay {
                    if busy || session.phase == .starting {
                        ProgressView().tint(.primary).scaleEffect(1.6)
                    } else if recording {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(.red).frame(width: 44, height: 44)
                    } else {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 48, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                }
                .padding(2)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityLabel(recording ? "Stop and transcribe" : session.phase == .starting ? "Cancel startup" : busy ? status : "Record")
    }
}

// The ready state uses a fixed pattern, independent of microphone input.
private struct QuietWaveform: View {
    let buttonRadius: CGFloat
    private static let heights: [CGFloat] = [8, 16, 28, 21, 36, 47, 27, 15, 23, 32, 17, 11, 16, 10, 6, 4]

    var body: some View {
        Canvas { context, size in
            let center = size.width / 2
            let firstBar = buttonRadius + 18
            let spacing = min(7, (center - firstBar - 18) / CGFloat(Self.heights.count - 1))
            guard spacing > 0 else { return }
            let width = min(4, spacing * 0.6)
            for (i, height) in Self.heights.enumerated() {
                let distance = firstBar + CGFloat(i) * spacing
                let opacity = 0.38 * min(1, Double(Self.heights.count + 1 - i) / 9)
                for x in [center - distance, center + distance] {
                    let rect = CGRect(x: x - width / 2, y: (size.height - height) / 2,
                                      width: width, height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: width / 2),
                                 with: .color(.primary.opacity(opacity)))
                }
            }
        }
    }
}

// New samples start beside the button and travel outward on both sides.
private struct LevelMeter: View {
    let levels: [Float]
    let buttonRadius: CGFloat

    var body: some View {
        Canvas { context, size in
            let halfWidth = size.width / 2
            let firstBar = buttonRadius + 18
            let count = min(levels.count, Int((halfWidth - firstBar + 5) / 7))
            guard count > 0 else { return }
            var bars = Path()
            for (i, value) in levels.suffix(count).reversed().enumerated() {
                let distance = firstBar + CGFloat(i) * 7
                let taper = min(1, CGFloat(count - i) / 7)
                let height = 4 + CGFloat(value) * 80 * taper
                for x in [halfWidth - distance, halfWidth + distance] {
                    bars.addRoundedRect(in: CGRect(x: x - 2, y: (size.height - height) / 2,
                                                   width: 4, height: height),
                                        cornerSize: CGSize(width: 2, height: 2))
                }
            }
            context.fill(bars, with: .color(.primary.opacity(0.85)))
        }
    }
}
