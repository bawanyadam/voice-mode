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

final class VoiceTests: XCTestCase {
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

    @MainActor func testKeyboardStaysAt236PointsBeforeAndAfterEmbeddingAcrossWidths() {
        let panel = VoiceInputView.makePanel()
        XCTAssertEqual(panel.bounds.height, 236)
        XCTAssertEqual(panel.intrinsicContentSize.height, 236)
        let host = UIHostingController(rootView: Panel(session: Session()))
        panel.embed(host)
        XCTAssertEqual(panel.intrinsicContentSize.width, UIView.noIntrinsicMetric)
        XCTAssertEqual(panel.intrinsicContentSize.height, 236)
        for width: CGFloat in [375, 402, 430] {
            XCTAssertEqual(host.sizeThatFits(in: CGSize(width: width, height: 500)).height, 236)
            let size = panel.systemLayoutSizeFitting(
                CGSize(width: width, height: 0),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            )
            XCTAssertEqual(size, CGSize(width: width, height: 236))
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
        XCTAssertEqual(host.sizeThatFits(in: CGSize(width: 320, height: 500)).height, 236)
        session.tap()
        try await waitFor { session.phase == .ready }
        XCTAssertEqual(output, ["Final 4096"])
        XCTAssertEqual(session.preview, "")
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
            XCTAssertEqual(host.sizeThatFits(in: CGSize(width: width, height: 500)).height, 236)
        }
        session.cancel()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.seconds, 0)
        XCTAssertFalse(session.showsBackspace)
        XCTAssertTrue(session.levels.allSatisfy { $0 == 0 })
    }

    @MainActor func testTwoTapsAndSingleInsertion() async throws {
        let session = Session(engine: Fake())
        session.simulate = true
        var output = [String]()
        session.insert = { output.append($0) }
        XCTAssertEqual(session.phase, .ready)
        XCTAssertFalse(session.showsBackspace)
        session.tap()
        XCTAssertEqual(session.phase, .recording)
        XCTAssertTrue(output.isEmpty)
        session.tap()
        session.tap()
        XCTAssertEqual(session.phase, .processing)
        XCTAssertFalse(session.showsBackspace)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(output, ["A short message."])
        XCTAssertEqual(session.phase, .ready)
        XCTAssertTrue(session.showsBackspace)
        session.tap()
        XCTAssertFalse(session.showsBackspace)
        session.cancel()
        XCTAssertFalse(session.showsBackspace)
    }
    #endif
}
