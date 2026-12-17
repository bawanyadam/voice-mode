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

struct KeyboardSwitchKey: UIViewRepresentable {
    let owner: UIInputViewController
    @Binding var pressed: Bool

    func makeUIView(context: Context) -> UIButton {
        // UIKit handles the input-mode menu. SwiftUI draws both toolbar symbols.
        let button = UIButton(type: .custom)
        button.backgroundColor = .clear
        button.configurationUpdateHandler = { [highlight = $pressed] button in
            if highlight.wrappedValue != button.isHighlighted {
                highlight.wrappedValue = button.isHighlighted
            }
        }
        button.accessibilityLabel = "Next keyboard"
        button.addTarget(owner, action: #selector(UIInputViewController.handleInputModeList(from:with:)), for: .allTouchEvents)
        return button
    }
    func updateUIView(_ view: UIButton, context: Context) {}
}

// A lifted glass circle extends above the keyboard's window. Highlight
// inside the existing circle instead, including while the system menu is up.
private struct ToolbarHighlight: View {
    let pressed: Bool

    var body: some View {
        Circle()
            .fill(.primary.opacity(pressed ? 0.16 : 0))
            .allowsHitTesting(false)
    }
}

private struct ToolbarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.overlay { ToolbarHighlight(pressed: configuration.isPressed) }
    }
}

struct Panel: View {
    static let height: CGFloat = 236
    private static let buttonDiameter: CGFloat = 120
    private static let keyWidth: CGFloat = 52
    private static let toolbarHeight: CGFloat = 48
    // Center the meter in the visible sheet, including the system row below us.
    private static let controlBottomInset: CGFloat = 28
    private static let recordingTransition = Animation.easeOut(duration: 0.22)
    private static let glyphTransition = Animation.linear(duration: 0.24)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showStartupStatus = false
    @State private var switchPressed = false
    @ObservedObject var session: Session
    var presentation: KeyboardPresentation? = nil
    var keyboardSwitch: ((Binding<Bool>) -> KeyboardSwitchKey?)? = nil
    var delete: (() -> Void)? = nil
    private var recording: Bool { session.phase == .recording }
    private var starting: Bool { session.phase == .starting }
    private var meterActive: Bool { starting || recording }
    private var meterHighlight: Double {
        switch session.phase {
        case .starting: 0.65
        case .recording: 1
        default: 0
        }
    }
    private var reviewing: Bool {
        if case .review = session.phase { return true }
        return false
    }
    private var busy: Bool { session.phase == .processing || session.phase == .stopping }
    private var waiting: Bool { session.phase == .ready || (starting && !showStartupStatus) }
    private var status: String {
        switch session.phase {
        case .ready, .starting: waiting ? "Waiting…" : "Starting microphone…"
        case .recording: "Listening…"
        case .stopping, .processing: "Finishing…"
        case .review: "1 min limit · Tap to insert"
        case .error(let message): message
        }
    }

    var body: some View {
        let diameter: CGFloat = reviewing ? 92 : Self.buttonDiameter
        ZStack {
            if !reviewing {
                LevelMeter(levels: session.levels, recording: recording,
                           buttonRadius: diameter / 2, highlight: meterHighlight)
                    .animation(reduceMotion ? nil : Self.recordingTransition, value: meterHighlight)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 18)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            recordButton(diameter: diameter)
        }
        .frame(height: diameter + 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, reviewing ? 30 : Self.controlBottomInset)
        .frame(height: Self.height)
        .overlay(alignment: .top) {
            VStack(spacing: 0) {
                GlassEffectContainer(spacing: 0) {
                    toolbar
                }
                if reviewing, !session.preview.isEmpty {
                    TranscriptPreview(text: session.preview)
                        .frame(height: 40)
                        .clipped()
                        .padding(.horizontal, 24)
                        .allowsHitTesting(false)
                }
            }
            .padding(.top, presentation?.toolbarInset ?? 0)
        }
        .ignoresSafeArea(.container, edges: .top)
        .overlay(alignment: .bottom) {
            if recording {
                recordingTimer
                    .padding(.bottom, 4)
                    .allowsHitTesting(false)
            }
        }
        .background(CaptureSurface(session: session))
        .sensoryFeedback(.selection, trigger: recording)
        .task(id: starting) {
            showStartupStatus = false
            guard starting else { return }
            do {
                try await Task.sleep(for: .milliseconds(300))
                showStartupStatus = true
            } catch {
                // Fast starts and cancelled takes need no intermediate label.
            }
        }
        .onDisappear { session.cancel() }
    }

    private var recordingTimer: some View {
        // Equal side widths keep elapsed time centered even when the limit appears.
        HStack(spacing: 9) {
            Circle().fill(.red).frame(width: 8, height: 8).accessibilityHidden(true)
                .frame(minWidth: 10, maxWidth: .infinity, alignment: .trailing)
            Text(String(format: "%02d:%02d", session.seconds / 60, session.seconds % 60))
                .lineLimit(1)
                .layoutPriority(1)
            Text(session.seconds >= Clip.limit - 10 ? "/ 01:00" : "")
                .lineLimit(1)
                .frame(minWidth: 10, maxWidth: .infinity, alignment: .leading)
        }
        .font(.subheadline.monospacedDigit().weight(.medium))
        .minimumScaleFactor(0.7)
        .frame(height: 18)
        .accessibilityElement(children: .combine)
    }

    private var toolbar: some View {
        HStack(alignment: .top, spacing: 8) {
            Group {
                if let key = keyboardSwitch?($switchPressed) {
                    toolbarKey("keyboard")
                        .overlay { ToolbarHighlight(pressed: switchPressed) }
                        .overlay {
                            key.frame(width: Self.keyWidth, height: Self.toolbarHeight)
                                .onDisappear { switchPressed = false }
                        }
                } else {
                    Color.clear
                }
            }.frame(width: Self.keyWidth, height: Self.toolbarHeight, alignment: .top)

            statusPill
                .frame(maxWidth: .infinity)

            Group {
                if (!session.active || recording), let delete {
                    Button(action: delete) {
                        toolbarKey("delete.left")
                    }
                    .buttonStyle(ToolbarButtonStyle())
                    .accessibilityLabel("Delete backward")
                } else {
                    Color.clear
                }
            }.frame(width: Self.keyWidth, height: Self.toolbarHeight, alignment: .top)
        }
        .padding(.horizontal, 16)
    }

    private var statusPill: some View {
        // Expand on tap, before the first audio arrives. Keep one glass surface
        // through preview and finishing so words never trigger a resize.
        let expanded = meterActive || busy
        return ZStack {
            if recording && session.showsPreview {
                scrollingTranscript
                    .transition(.opacity)
            } else {
                Text(status)
                    .font(waiting ? .body : .body.weight(.medium))
                    .foregroundStyle(waiting ? Color.secondary : Color.primary.opacity(0.82))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 18)
                    .contentTransition(.opacity)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: expanded ? .infinity : nil)
        .frame(height: Self.toolbarHeight)
        .clipShape(Capsule())
        .glassEffect(.regular, in: .capsule)
        .animation(reduceMotion ? nil : .smooth(duration: 0.26), value: expanded)
    }

    private var scrollingTranscript: some View {
        ScrollView(.horizontal) {
            Group {
                if session.preview.isEmpty {
                    Text(status).foregroundStyle(.secondary)
                } else {
                    LiveTranscriptLine(text: session.preview)
                }
            }
            .font(.body)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        }
        .defaultScrollAnchor(.trailing)
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollEdgeEffectHidden()
        .scrollIndicators(.hidden)
        .padding(.horizontal, 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(session.preview.isEmpty ? status : "Transcript preview: \(session.preview)")
    }

    private func toolbarKey(_ symbol: String) -> some View {
        // Keep the symbol in the glass effect's foreground and the touch area larger.
        Image(systemName: symbol)
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(.primary)
            .frame(width: Self.toolbarHeight, height: Self.toolbarHeight)
            .glassEffect(.regular, in: .circle)
            .frame(width: Self.keyWidth, height: Self.toolbarHeight, alignment: .top)
            .contentShape(Rectangle())
            .accessibilityHidden(true)
    }

    private func recordButton(diameter: CGFloat) -> some View {
        Button { session.tap() } label: {
            Circle().fill(.clear)
                .frame(width: diameter, height: diameter)
                .glassEffect(.regular.interactive(), in: .circle)
                .padding(2)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        // Keep the glyph outside the glass button's press/release animation.
        .overlay {
            ZStack {
                if reviewing {
                    Image(systemName: "checkmark")
                        .font(.system(size: 44, weight: .semibold))
                } else {
                    RecordGlyph(progress: recording ? 1 : 0)
                        .animation(recording && !reduceMotion ? Self.glyphTransition : nil,
                                   value: recording)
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

private struct LiveTranscriptLine: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var previousLine: String?

    var body: some View {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        KeyframeAnimator(initialValue: 1.0, trigger: previousLine) { fade in
            Text(styled(line, fade: fade))
        } keyframes: { _ in
            MoveKeyframe(reduceMotion ? 1.0 : 0.0)
            LinearKeyframe(1.0, duration: 0.18)
        }
        .onChange(of: line) { before, after in
            let earlierWords = after[..<lastWordStart(in: after)]
            if !before.isEmpty, earlierWords.hasPrefix(before) {
                previousLine = before
            } else if let previousLine, !earlierWords.hasPrefix(previousLine) {
                // Recognition can revise words it already displayed.
                self.previousLine = nil
            }
        }
    }

    private func styled(_ line: String, fade: Double) -> AttributedString {
        let activeStart = lastWordStart(in: line)
        let earlierWords = line[..<activeStart]
        let currentWord = colored(line[activeStart...], .primary)

        guard let previousLine, earlierWords.hasPrefix(previousLine) else {
            return colored(earlierWords, .secondary) + currentWord
        }
        let previousStart = lastWordStart(in: previousLine)
        let dimmingWord = colored(previousLine[previousStart...],
                                  Color.primary.mix(with: .secondary, by: fade))
        return colored(previousLine[..<previousStart], .secondary) + dimmingWord
            + colored(earlierWords.dropFirst(previousLine.count), .secondary) + currentWord
    }

    private func lastWordStart(in line: String) -> String.Index {
        line.lastIndex(of: " ").map { line.index(after: $0) } ?? line.startIndex
    }

    private func colored(_ text: Substring, _ color: Color) -> AttributedString {
        var attributed = AttributedString(text)
        attributed.foregroundColor = color
        return attributed
    }
}

private struct RecordGlyph: View, Animatable {
    private static let waveformHeights: [CGFloat] = [12, 32, 50, 26, 39, 17]
    private static let dotSize: CGFloat = 4
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        // Finish collapsing the bars before the stop square appears.
        let collapse = min(1, progress / 0.42)
        let dotOpacity = min(1, max(0, (0.76 - progress) / 0.24))
        let square = max(0, (progress - 0.52) / 0.48)
        ZStack {
            HStack(spacing: 4) {
                ForEach(Self.waveformHeights, id: \.self) { height in
                    Capsule()
                        .frame(width: Self.dotSize, height: height + (Self.dotSize - height) * collapse)
                }
            }
            .opacity(dotOpacity)
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.red)
                .frame(width: 44, height: 44)
                .scaleEffect(0.32 + 0.68 * square)
                .opacity(min(1, square * 2))
        }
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
