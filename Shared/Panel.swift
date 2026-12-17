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
    private var meterActive: Bool { session.phase == .starting || recording }
    private var reviewing: Bool {
        if case .review = session.phase { return true }
        return false
    }
    private var busy: Bool { session.phase == .processing || session.phase == .stopping }
    private var status: String {
        switch session.phase {
        case .ready: "Tap to dictate"
        case .starting: "Starting microphone…"
        case .recording:
            String(format: "%02d:%02d", session.seconds / 60, session.seconds % 60)
        case .stopping, .processing: "Finishing…"
        case .review: "1 min limit · Tap to insert"
        case .error(let message): message
        }
    }

    private var cancelLabel: String {
        switch session.phase {
        case .recording, .stopping, .review: "Discard recording"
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
                    if session.phase == .ready || meterActive || busy {
                        LevelMeter(levels: session.levels, recording: recording,
                                   buttonRadius: Self.buttonDiameter / 2,
                                   highlight: meterActive ? 1 : 0)
                            .animation(.easeOut(duration: 0.2), value: meterActive)
                            .padding(.horizontal, 18)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .overlay(alignment: .top) {
            if !session.preview.isEmpty {
                statusLabel
                    .font(.subheadline.weight(.medium))
                    .frame(height: 30)
                    .padding(.horizontal, 12)
                    .allowsHitTesting(false)
            }
        }
        .background(CaptureSurface(session: session))
        .sensoryFeedback(.selection, trigger: recording)
        .onDisappear { session.cancel() }
    }

    private var statusLabel: some View {
        // Equal side widths keep elapsed time centered even when the limit appears.
        HStack(spacing: 9) {
            if recording {
                Circle().fill(.red).frame(width: 10, height: 10).accessibilityHidden(true)
                    .frame(minWidth: 10, maxWidth: .infinity, alignment: .trailing)
            }
            Text(status)
                .monospacedDigit()
                .foregroundStyle(.primary.opacity(recording ? 1 : 0.82))
                .multilineTextAlignment(.center)
                .lineLimit(2).minimumScaleFactor(0.7)
                .layoutPriority(1)
            if recording {
                Text(session.seconds >= Clip.limit - 10 ? "/ 01:00" : "")
                    .monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .frame(minWidth: 10, maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .combine)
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
            Group {
                if session.preview.isEmpty {
                    statusLabel.font(.body.weight(recording ? .semibold : .medium))
                } else {
                    TranscriptPreview(text: session.preview)
                }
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
                .padding(2)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        // Keep the glyph outside the glass button's press/release animation.
        .overlay {
            ZStack {
                if session.phase == .starting {
                    ProgressView().tint(.primary).scaleEffect(1.6)
                } else if recording {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.red).frame(width: 44, height: 44)
                } else if reviewing {
                    Image(systemName: "checkmark")
                        .font(.system(size: 44, weight: .semibold))
                } else {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 48, weight: .medium))
                }
            }
            .foregroundStyle(.primary)
            .transaction { $0.animation = nil }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .accessibilityLabel(recording ? "Stop and insert" : reviewing ? "Insert transcript" :
                            session.phase == .starting ? "Cancel startup" : busy ? status : "Record")
    }
}

private struct TranscriptPreview: View {
    let text: String

    var body: some View {
        // Native multiline head truncation pins the first line. Use the height of
        // up to two lines as a window onto the end of the full, wrapped text.
        Text(verbatim: text)
            .lineLimit(2)
            .hidden()
            .frame(maxWidth: .infinity)
            .overlay(alignment: .bottom) {
                Text(verbatim: text)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.center)
            }
            .font(.body)
            .clipped()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Transcript preview: \(text)")
    }
}

// The resting dots share the live meter's baseline through microphone startup.
private struct LevelMeter: View, Animatable {
    let levels: [Float]
    let recording: Bool
    let buttonRadius: CGFloat
    var highlight: Double

    // Only the color interpolates. New samples drive bar heights immediately.
    var animatableData: Double {
        get { highlight }
        set { highlight = newValue }
    }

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
                let height = recording ? 4 + CGFloat(value) * 80 * taper : 4
                for x in [halfWidth - distance, halfWidth + distance] {
                    bars.addRoundedRect(in: CGRect(x: x - 2, y: (size.height - height) / 2,
                                                   width: 4, height: height),
                                        cornerSize: CGSize(width: 2, height: 2))
                }
            }
            let liveOpacity = 0.85
            if highlight >= 1 {
                context.fill(bars, with: .color(.primary.opacity(liveOpacity)))
            } else {
                let edge = Color.primary.opacity(0.12 + (liveOpacity - 0.12) * highlight)
                let center = Color.primary.opacity(0.48 + (liveOpacity - 0.48) * highlight)
                context.fill(bars, with: .linearGradient(
                    Gradient(colors: [edge, center, center, center, edge]),
                    startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)
                ))
            }
        }
    }
}
