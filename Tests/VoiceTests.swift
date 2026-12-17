import XCTest
import UIKit
import SwiftUI
@testable import VoiceKeyboard

private struct Fake: TranscriptionEngine {
    var result = " A short message. "
    func transcribe(_ clip: Clip) async throws -> String {
        // Deliberately return a late result even when cancelled.
        try? await Task.sleep(for: .milliseconds(20))
        return result
    }
}

final class VoiceTests: XCTestCase {
    @MainActor func testEntrancePreservesLayoutAndInteractionAndRespectsReduceMotion() throws {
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
        let size = panel.intrinsicContentSize
        let center = CGPoint(x: panel.bounds.midX, y: panel.bounds.height * 0.62)
        XCTAssertEqual(host.view.alpha, 1)
        XCTAssertTrue(host.view.transform.isIdentity)
        panel.showControls(reduceMotion: false)
        let target = host.view.hitTest(center, with: nil)
        XCTAssertNotNil(target)
        let entrance = try XCTUnwrap(host.view.layer.animation(forKey: "voiceControlsEntrance") as? CABasicAnimation)
        XCTAssertEqual(entrance.keyPath, "transform.translation.y")
        XCTAssertNil(panel.layer.animation(forKey: "voiceControlsEntrance"))
        XCTAssertEqual(panel.intrinsicContentSize, size)
        XCTAssertTrue(panel.hitTest(center, with: nil) === target)
        XCTAssertEqual(host.view.alpha, 1)
        XCTAssertTrue(host.view.transform.isIdentity)
        panel.showControls(reduceMotion: true)
        XCTAssertNil(host.view.layer.animation(forKey: "voiceControlsEntrance"))
    }

    @MainActor func testEntranceOnlyReplaysAfterDismissal() {
        let panel = VoiceInputView.makePanel()
        let host = UIHostingController(rootView: Panel(session: Session()))
        panel.embed(host)
        panel.showControls(reduceMotion: false)
        host.view.layer.removeAnimation(forKey: "voiceControlsEntrance")
        panel.showControls(reduceMotion: false)
        XCTAssertNil(host.view.layer.animation(forKey: "voiceControlsEntrance"))
        panel.prepareEntrance()
        XCTAssertEqual(host.view.alpha, 1)
        XCTAssertNil(host.view.layer.animation(forKey: "voiceControlsEntrance"))
        panel.showControls(reduceMotion: false)
        XCTAssertEqual(host.view.alpha, 1)
        let replay = host.view.layer.animation(forKey: "voiceControlsEntrance") as? CABasicAnimation
        XCTAssertEqual(replay?.keyPath, "transform.translation.y")
        panel.prepareEntrance()
        panel.showControls(reduceMotion: true)
        XCTAssertEqual(host.view.alpha, 1)
        XCTAssertTrue(host.view.transform.isIdentity)
        XCTAssertNil(host.view.layer.animation(forKey: "voiceControlsEntrance"))
    }

    @MainActor func testKeyboardStaysAt190PointsBeforeAndAfterEmbeddingAcrossWidths() {
        let panel = VoiceInputView.makePanel()
        XCTAssertEqual(panel.bounds.height, 190)
        XCTAssertEqual(panel.intrinsicContentSize.height, 190)
        let host = UIHostingController(rootView: Panel(session: Session()))
        panel.embed(host)
        XCTAssertEqual(panel.intrinsicContentSize.width, UIView.noIntrinsicMetric)
        XCTAssertEqual(panel.intrinsicContentSize.height, 190)
        for width: CGFloat in [375, 402, 430] {
            XCTAssertEqual(host.sizeThatFits(in: CGSize(width: width, height: 500)).height, 190)
            let size = panel.systemLayoutSizeFitting(
                CGSize(width: width, height: 0),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            )
            XCTAssertEqual(size, CGSize(width: width, height: 190))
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

    @MainActor func testCancellationAndFocusLoss() async throws {
        for cancel in [true, false] {
            let session = Session(engine: Fake())
            session.insert = { _ in XCTFail("Stale insertion") }
            session.recognize(Clip())
            if cancel { session.cancel() } else { session.targetValid = { false } }
            try await Task.sleep(for: .milliseconds(120))
            XCTAssertEqual(session.phase, .ready)
        }
    }

    @MainActor func testSilence() async throws {
        let session = Session(engine: Fake(result: "  "))
        session.insert = { _ in XCTFail("Inserted silence") }
        session.recognize(Clip())
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(session.phase, .error("No speech detected."))
    }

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
        try await Task.sleep(for: .milliseconds(1100))
        XCTAssertEqual(output, ["A short message."])
        XCTAssertEqual(session.phase, .ready)
    }
    #endif
}
