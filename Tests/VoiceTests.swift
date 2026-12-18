import XCTest
import UIKit
import SwiftUI
@testable import VoiceKeyboard

private struct Fake: TranscriptionEngine {
    var result = " A short message. "
    func transcribe(_ chunks: AsyncStream<Clip>, preview: PreviewHandler?) async throws -> String {
        await preview?("A provisional guess")
        for await _ in chunks {}
        // Deliberately return a late result even when cancelled.
        try? await Task.sleep(for: .milliseconds(20))
        return result
    }
}

private struct StreamProbe: TranscriptionEngine {
    var failWhileLive = false

    func transcribe(_ chunks: AsyncStream<Clip>, preview: PreviewHandler?) async throws -> String {
        var samples = 0
        for await chunk in chunks {
            samples += chunk.samples.count
            await preview?("Draft \(samples)")
            if failWhileLive, preview != nil { throw VoiceError("Interrupted analysis") }
        }
        // A late provisional result must not replace a new session's preview.
        await preview?("Late guess")
        return "Final \(samples)"
    }
}

private struct BatchProbe: BatchTranscriptionEngine {
    let fails: Bool
    var loadDelay: Duration = .zero

    func isEnabled() async -> Bool { true }

    func transcribe(_ recording: BatchRecording, modelReady: @MainActor @Sendable () -> Void) async throws -> String {
        if loadDelay > .zero { try await Task.sleep(for: loadDelay) }
        let clip = try await recording.finishedClip()
        await modelReady()
        if fails { throw VoiceError("Batch inference failed") }
        return "Batch \(clip.samples.count)"
    }
}

@MainActor private final class ColdBatchProbe: BatchTranscriptionEngine {
    private(set) var loading = false
    private(set) var loads = 0
    private(set) var returned = false

    func isEnabled() async -> Bool { true }

    func transcribe(_ recording: BatchRecording, modelReady: @MainActor @Sendable () -> Void) async throws -> String {
        loads += 1
        loading = true
        // Simulate a model load returning after its task was cancelled.
        try? await Task.sleep(for: .seconds(30))
        modelReady()
        returned = true
        return "Late batch result"
    }
}

final class VoiceTests: XCTestCase {
    @MainActor func testKeyboardSwitchHighlightsWithoutResizing() throws {
        var pressed = false
        let owner = UIInputViewController()
        let key = KeyboardSwitchKey(owner: owner, pressed: Binding(get: { pressed }, set: { pressed = $0 }))
        let host = UIHostingController(rootView: key.frame(width: 52, height: 48))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let center = CGPoint(x: host.view.bounds.midX, y: host.view.bounds.midY)
        let button = try XCTUnwrap(host.view.hitTest(center, with: nil) as? UIButton)
        let restingFrame = button.frame
        for state in [true, false] {
            button.isHighlighted = state
            button.layoutIfNeeded()
            XCTAssertEqual(pressed, state)
            XCTAssertEqual(button.frame, restingFrame)
        }
    }

    private func brightness(_ image: CGImage, atX x: Int, y: Int) throws -> Int {
        let pixel = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let buffer = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                             bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(),
                                             bitmapInfo: CGImageAlphaInfo.none.rawValue))
        buffer.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Int(try XCTUnwrap(buffer.data).load(as: UInt8.self))
    }
    @MainActor func testIdlePanelDrawsTopAlignedKeyAndMeter() throws {
        // Glass may darken the edge and casts a faint shadow past the face.
        // Measure edge contrast rather than assuming a lighter matte fill.
        func keyContrast(_ image: CGImage, y: Int) throws -> Int {
            try abs(brightness(image, atX: 360, y: y) - brightness(image, atX: 400, y: y))
        }

        let presentation = KeyboardPresentation()
        let panel = Panel(session: Session(), presentation: presentation, delete: {})
            .frame(width: 402)
            .background(.black)
            .environment(\.colorScheme, .dark)
        let image = try XCTUnwrap(ImageRenderer(content: panel).cgImage)
        XCTAssertLessThan(try keyContrast(image, y: 49), 8)
        XCTAssertGreaterThan(try keyContrast(image, y: 46), 10)
        XCTAssertGreaterThan(try keyContrast(image, y: 1), 10)
        XCTAssertGreaterThan(try brightness(image, atX: 123, y: 146),
                             try brightness(image, atX: 120, y: 146) + 12)
        XCTAssertGreaterThan(try brightness(image, atX: 279, y: 146),
                             try brightness(image, atX: 282, y: 146) + 25)

        presentation.observe(height: 216, screenHeight: 874)
        presentation.observe(height: 236, screenHeight: 874)
        let adjusted = try XCTUnwrap(ImageRenderer(content: panel).cgImage)
        XCTAssertEqual(adjusted.height, 236)
        XCTAssertLessThan(try keyContrast(adjusted, y: 16), 8)
        XCTAssertGreaterThan(try keyContrast(adjusted, y: 18), 10)
        for x in [123, 279] {
            XCTAssertGreaterThan(try brightness(adjusted, atX: x, y: 161),
                                 try brightness(adjusted, atX: x - 3, y: 161) + 12)
        }
    }

    @MainActor func testToolbarInsetOnlyForInitial216PerPresentation() {
        let view = VoiceInputView.makePanel()
        for (start, inset): (CGFloat, CGFloat) in [(216, 17), (236, 0), (226, 0), (216, 17)] {
            view.beginPresentation()
            for height: CGFloat in [0, 874, start, 236, 216] {
                view.presentation.observe(height: height, screenHeight: 874)
            }
            XCTAssertEqual(view.presentation.initialHeight, start)
            XCTAssertEqual(view.presentation.toolbarInset, inset)
            view.endPresentation()
            XCTAssertEqual(view.presentation.toolbarInset, 0)
        }
    }

    func testRevisionsReplaceDraftAndOnlyFinalSegmentsAccumulate() {
        var transcript = Transcript()
        XCTAssertEqual(transcript.update("Meet me at ate", isFinal: false), "Meet me at ate")
        XCTAssertEqual(transcript.update("Meet me at eight", isFinal: false), "Meet me at eight")
        XCTAssertEqual(transcript.final, "")
        XCTAssertEqual(transcript.update("Meet me at eight.", isFinal: true), "Meet me at eight.")
        XCTAssertEqual(transcript.update(" See you", isFinal: false), "Meet me at eight. See you")
        XCTAssertEqual(transcript.final, "Meet me at eight.")
        XCTAssertEqual(transcript.update(" See you soon!", isFinal: true), "Meet me at eight. See you soon!")
        XCTAssertEqual(transcript.final, "Meet me at eight. See you soon!")
    }

    @MainActor func testControlsAreVisibleAndInteractiveOnFirstLayout() throws {
        let panel = VoiceInputView.makePanel()
        let host = UIHostingController(rootView: Panel(session: Session()))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        parent.view.addSubview(panel)
        parent.addChild(host)
        panel.embed(host)
        host.didMove(toParent: parent)
        panel.frame.size.width = 402
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let center = CGPoint(x: panel.bounds.midX, y: panel.bounds.height * 0.62)
        XCTAssertEqual(host.view.alpha, 1)
        XCTAssertTrue(host.view.transform.isIdentity)
        let target = try XCTUnwrap(host.view.hitTest(center, with: nil))
        XCTAssertTrue(panel.hitTest(center, with: nil) === target)
    }

    @MainActor func testKeyboardRequests236PointsAcrossHostHeights() {
        let panel = VoiceInputView.makePanel()
        XCTAssertEqual(panel.bounds.height, 236)
        XCTAssertEqual(panel.intrinsicContentSize.height, 236)
        let host = UIHostingController(rootView: Panel(session: Session()))
        panel.embed(host)
        for width: CGFloat in [375, 402, 430] {
            let size = panel.systemLayoutSizeFitting(
                CGSize(width: width, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
            )
            XCTAssertEqual(size, CGSize(width: width, height: 236))
            for height: CGFloat in [190, 216, 236, 253] {
                let proposed = CGSize(width: width, height: height)
                XCTAssertEqual(host.sizeThatFits(in: proposed), CGSize(width: width, height: 236))
            }
        }
    }

    func testPCMAndTimeLimit() throws {
        var clip = Clip()
        let data = [Float](repeating: 0.05, count: 8000).withUnsafeBytes { Data($0) }
        XCTAssertGreaterThan(try clip.append(data, rate: 8000), 0)
        XCTAssertEqual(clip.duration, 1)
        XCTAssertThrowsError(try clip.append(data, rate: 16000))
        XCTAssertThrowsError(try clip.append(Data([0]), rate: 8000))
        for _ in 0...60 { _ = try clip.append(data, rate: 8000) }
        XCTAssertEqual(clip.duration, 60)
    }

    #if targetEnvironment(simulator)
    @MainActor private func waitFor(_ condition: () -> Bool, file: StaticString = #filePath,
                                    line: UInt = #line) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Expected session state did not arrive", file: file, line: line)
    }

    @MainActor func testMeterShowsDotsThenMirrorsAudioAndReturnsToIdle() throws {
        for scheme in [ColorScheme.dark, .light] {
            let session = Session(engine: StreamProbe())
            session.simulate = true
            defer { session.cancel() }
            let presentation = KeyboardPresentation()
            presentation.observe(height: 216, screenHeight: 874)
            let panel = Panel(session: session, presentation: presentation)
                .frame(width: 402)
                .background(scheme == .dark ? Color.black : Color.white)
                .environment(\.colorScheme, scheme)
            func contrast(_ image: CGImage, x: Int, y: Int) throws -> Int {
                try abs(brightness(image, atX: x, y: y) - brightness(image, atX: x - 3, y: y))
            }
            let idle = try XCTUnwrap(ImageRenderer(content: panel).cgImage)
            session.tap()
            try session.receiveAudio(Array(repeating: Float(0.1), count: 1024).withUnsafeBytes { Data($0) },
                                     rate: 16_000)
            let live = try XCTUnwrap(ImageRenderer(content: panel).cgImage)
            session.cancel()
            let reset = try XCTUnwrap(ImageRenderer(content: panel).cgImage)
            for x in [123, 279] {
                XCTAssertGreaterThan(try contrast(idle, x: x, y: 161), 20)
                XCTAssertLessThan(try contrast(idle, x: x, y: 126), 8)
                // ImageRenderer substitutes a patterned background for the UIKit
                // capture view. Compare each bar to the same pixel before audio.
                // Sample both ends of the bar around the idle center at y = 161.
                for y in [136, 186] {
                    let background = try brightness(idle, atX: x, y: y)
                    let bar = try brightness(live, atX: x, y: y)
                    let headroom = scheme == .dark ? 255 - background : background
                    let difference = scheme == .dark ? bar - background : background - bar
                    XCTAssertGreaterThan(difference, headroom / 2)
                }
                XCTAssertGreaterThan(try contrast(reset, x: x, y: 161), 20)
                XCTAssertLessThan(try contrast(reset, x: x, y: 126), 8)
            }
        }
    }

    @MainActor func testStatusPillExpandsBetweenFixedKeysAndContractsOnCancel() async throws {
        let session = Session(engine: StreamProbe(), previewEnabled: { true })
        session.simulate = true
        defer { session.cancel() }
        let panel = Panel(session: session, delete: {})
            .frame(width: 402)
            .background(.black)
            .environment(\.colorScheme, .dark)
        func topEdge() throws -> [UInt8] {
            let image = try XCTUnwrap(ImageRenderer(content: panel).cgImage)
            let strip = try XCTUnwrap(image.cropping(to: CGRect(x: 0, y: 1, width: 402, height: 1)))
            var pixels = [UInt8](repeating: 0, count: 402)
            try pixels.withUnsafeMutableBytes { bytes in
                let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 402, height: 1,
                    bitsPerComponent: 8, bytesPerRow: 402, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue))
                context.draw(strip, in: CGRect(x: 0, y: 0, width: 402, height: 1))
            }
            return pixels
        }
        let idle = try topEdge()
        session.tap()
        try await waitFor { session.showsPreview }
        let live = try topEdge()
        for x in [112, 290] {
            XCTAssertGreaterThan(abs(Int(live[x]) - Int(idle[x])), 10)
        }
        XCTAssertEqual(idle[360], live[360])
        session.cancel()
        XCTAssertEqual(try topEdge(), idle)
    }

    @MainActor func testDraftIsLocalUntilStopAndAllFramesAreIncludedOnce() async throws {
        let session = Session(engine: StreamProbe(), previewEnabled: { true })
        session.simulate = true
        var output = [String]()
        session.insert = { output.append($0) }
        session.tap()
        let data = Data(count: 2048 * 4)
        try session.receiveAudio(data, rate: 16000)
        try await waitFor { session.preview == "Draft 2048" }
        try session.receiveAudio(data, rate: 16000)
        try await waitFor { session.preview == "Draft 4096" }
        XCTAssertTrue(output.isEmpty)
        let host = UIHostingController(rootView: Panel(session: session))
        XCTAssertEqual(host.sizeThatFits(in: CGSize(width: 320, height: 216)).height, 236)
        session.tap()
        try await waitFor { session.phase == .ready }
        XCTAssertEqual(output, ["Final 4096"])
        XCTAssertEqual(session.preview, "")
    }

    @MainActor func testBatchWaitsForStopAndReportsAppleFallback() async throws {
        for (showsPreview, fails) in [(false, false), (true, false), (true, true)] {
            let session = Session(engine: StreamProbe(),
                                  batchEngine: BatchProbe(fails: fails, loadDelay: .milliseconds(60)),
                                  previewEnabled: { showsPreview })
            session.simulate = true
            var output = [String]()
            session.insert = { output.append($0) }
            session.tap()
            let data = Data(count: 2048 * 4)
            try session.receiveAudio(data, rate: 16_000)
            try session.receiveAudio(data, rate: 16_000)
            if showsPreview {
                try await waitFor { session.preview == "Draft 4096" }
            } else {
                XCTAssertTrue(session.preview.isEmpty)
            }
            XCTAssertTrue(output.isEmpty)
            session.tap()
            XCTAssertEqual(session.phase, .processing)
            XCTAssertTrue(output.isEmpty)
            try await waitFor { session.phase == .ready }
            XCTAssertEqual(output, [fails ? "Final 4096" : "Batch 4096"])
            XCTAssertEqual(session.trialResult, fails ? .appleFallback : .cohere)
        }
    }

    @MainActor func testIdlePreloadCancelsOnDismissal() async throws {
        let batch = ColdBatchProbe()
        let session = Session(batchEngine: batch)
        session.validateStart = { XCTFail("Preload requested capture"); return nil }
        session.insert = { _ in XCTFail("Idle preload inserted text") }
        session.preloadBatchEngine()
        try await waitFor { batch.loading }
        XCTAssertEqual(session.phase, .ready)
        session.cancel()
        try await waitFor { batch.returned }
        XCTAssertEqual(session.phase, .ready)
    }

    @MainActor func testColdBatchTimeoutReplaysTheSameTakeAndIgnoresLateModelResult() async throws {
        let batch = ColdBatchProbe()
        let session = Session(engine: StreamProbe(), batchEngine: batch, previewEnabled: { false })
        session.simulate = true
        var output = [String]()
        session.insert = { output.append($0) }
        session.preloadBatchEngine()
        try await waitFor { batch.loading }
        XCTAssertEqual(session.phase, .ready)
        session.tap()
        try session.receiveAudio(Data(count: 2048 * 4), rate: 16_000)
        try session.receiveAudio(Data(count: 2048 * 4), rate: 16_000)
        XCTAssertEqual(session.phase, .recording)
        XCTAssertTrue(output.isEmpty)
        session.tap()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(output.isEmpty)

        session.checkDeadline(at: Date().addingTimeInterval(2))
        XCTAssertEqual(batch.loads, 1)
        XCTAssertFalse(batch.returned)
        session.checkDeadline(at: Date().addingTimeInterval(3.5))
        try await waitFor { batch.returned && session.phase == .ready }
        XCTAssertEqual(output, ["Final 4096"])
        XCTAssertEqual(session.trialResult, .appleFallback)
    }

    @MainActor func testCancelDropsPreviewAndOldCallbacksDuringNextTake() async throws {
        let session = Session(engine: StreamProbe(), previewEnabled: { true })
        session.simulate = true
        session.insert = { _ in XCTFail("Cancelled take inserted") }
        session.tap()
        try session.receiveAudio(Data(count: 1024 * 4), rate: 8000)
        try await waitFor { session.preview == "Draft 1024" }
        session.cancel()
        session.tap()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(session.preview, "")
        XCTAssertEqual(session.phase, .recording)
        session.cancel()
    }

    @MainActor func testRecoverFailedLiveStreamOnlyAfterStop() async throws {
        let session = Session(engine: StreamProbe(failWhileLive: true), previewEnabled: { true })
        session.simulate = true
        var output = [String]()
        session.insert = { output.append($0) }
        session.tap()
        try session.receiveAudio(Data(count: 2048 * 4), rate: 16000)
        try await waitFor { session.preview == "Draft 2048" }
        try session.receiveAudio(Data(count: 2048 * 4), rate: 16000)
        XCTAssertTrue(output.isEmpty)
        session.tap()
        try await waitFor { session.phase == .ready }
        XCTAssertEqual(output, ["Final 4096"])
    }

    @MainActor func testPreviewPreferencePersistsAcrossTakesAndDefaultsOff() async throws {
        let setting = VoicePreferences(account: UUID().uuidString)
        let reader = VoicePreferences(account: setting.account)
        let session = Session(engine: StreamProbe(), previewEnabled: { await reader.isEnabled() })
        session.simulate = true
        var output = [String]()
        session.insert = { output.append($0) }

        for (index, enabled) in [false, true, false].enumerated() {
            if index > 0 {
                let saved = await setting.setEnabled(enabled)
                XCTAssertTrue(saved)
            }
            let stored = await reader.isEnabled()
            XCTAssertEqual(stored, enabled)
            session.tap()
            try session.receiveAudio(Data(count: 2048 * 4), rate: 16000)
            if enabled {
                try await waitFor { session.preview == "Draft 2048" }
            } else {
                try await Task.sleep(for: .milliseconds(50))
                XCTAssertTrue(session.preview.isEmpty)
            }
            XCTAssertEqual(output.count, index)
            session.tap()
            try await waitFor { session.phase == .ready }
            XCTAssertEqual(output, Array(repeating: "Final 2048", count: index + 1))
        }
    }

    @MainActor func testMinuteLimitStopsAndWaitsForConfirmation() async throws {
        let session = Session(engine: StreamProbe())
        session.simulate = true
        var output = [String]()
        session.insert = { output.append($0) }
        session.tap()
        try session.receiveAudio(Data(count: 8000 * 60 * 4), rate: 8000)
        try await waitFor { session.phase == .review("Final 480000") }
        XCTAssertTrue(output.isEmpty)
        session.tap()
        XCTAssertEqual(output, ["Final 480000"])
        XCTAssertEqual(session.phase, .ready)
    }

    @MainActor func testCancellationAndFocusLoss() async throws {
        for cancel in [true, false] {
            let session = Session(engine: Fake())
            session.insert = { _ in XCTFail("Stale insertion") }
            session.simulate = true
            session.tap()
            session.tap()
            if cancel { session.cancel() } else { session.targetValid = { false } }
            try await Task.sleep(for: .milliseconds(120))
            XCTAssertEqual(session.phase, .ready)
        }
    }

    @MainActor func testSilence() async throws {
        let session = Session(engine: Fake(result: "  "))
        session.insert = { _ in XCTFail("Inserted silence") }
        session.simulate = true
        session.tap()
        session.tap()
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(session.phase, .error("No speech detected."))
    }
    #endif

    @MainActor func testKeyboardReachesCaptureSetupWithoutAppPermissionPreflight() {
        let session = Session()
        session.validateStart = { nil } // Full Access is enabled.
        session.tap()
        // No window in this test. Startup must reach the capture surface check.
        XCTAssertEqual(session.phase, .error("Microphone unavailable."))
    }

    @MainActor func testPreloadKeepsMicrophoneIdleAndReusesThePage() throws {
        let parent = UIViewController()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = parent
        window.isHidden = false
        defer { window.isHidden = true }
        let session = Session()
        session.surface = parent.view
        session.validateStart = { XCTFail("Preloading must not start a take"); return nil }
        defer { session.cancel() }

        session.prepareCapturePage()
        let page = try XCTUnwrap(parent.view.subviews.first)
        session.prepareCapturePage()
        XCTAssertEqual(parent.view.subviews.count, 1)
        XCTAssertTrue(parent.view.subviews.first === page)
        XCTAssertEqual(session.phase, .ready)

        session.cancel()
        XCTAssertTrue(parent.view.subviews.isEmpty)
    }

    @MainActor func testAccessRequired() {
        let session = Session()
        session.validateStart = { "Permission required" }
        session.tap()
        XCTAssertEqual(session.phase, .error("Permission required"))
        session.cancel()
        XCTAssertFalse(session.active)
    }

    #if targetEnvironment(simulator)
    @MainActor func testDiscardWhileRecordingResetsMeterAndDoesNotInsert() async throws {
        let session = Session(engine: Fake())
        session.simulate = true
        session.insert = { _ in XCTFail("Inserted discarded dictation") }
        session.tap()
        XCTAssertEqual(session.phase, .recording)
        let host = UIHostingController(rootView: Panel(session: session))
        for width: CGFloat in [320, 375, 402, 430] {
            XCTAssertEqual(host.sizeThatFits(in: CGSize(width: width, height: 216)).height, 236)
        }
        session.cancel()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.seconds, 0)
        XCTAssertTrue(session.levels.allSatisfy { $0 == 0 })
    }

    @MainActor func testKeyboardSpacesConsecutiveTakesAtEndOfMessage() {
        let first = Session.keyboardInsertion("On my way.", contextAfter: nil)
        let second = Session.keyboardInsertion("See you soon!", contextAfter: "")
        XCTAssertEqual(first + second, "On my way. See you soon! ")
        XCTAssertEqual(Session.keyboardInsertion("Hi ", contextAfter: ""), "Hi ")
        XCTAssertEqual(Session.keyboardInsertion("Hi", contextAfter: " there"), "Hi")
        XCTAssertEqual(Session.keyboardInsertion("Hi", contextAfter: "!"), "Hi")
    }

    @MainActor func testTwoTapsAndSingleInsertion() async throws {
        let session = Session(engine: Fake())
        session.simulate = true
        var output = [String]()
        session.insert = { output.append($0) }
        XCTAssertEqual(session.phase, .ready)
        session.tap()
        XCTAssertEqual(session.phase, .recording)
        XCTAssertTrue(output.isEmpty)
        session.tap()
        session.tap()
        XCTAssertEqual(session.phase, .processing)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(output, ["A short message."])
        XCTAssertEqual(session.phase, .ready)
    }
    #endif
}
