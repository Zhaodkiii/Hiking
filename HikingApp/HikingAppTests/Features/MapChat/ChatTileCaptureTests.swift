import AVFoundation
import os
import UIKit
import XCTest
@testable import HikingApp

private nonisolated final class CaptureRecord: Sendable {
    let events = OSAllocatedUnfairLock(initialState: [String]())
    let delay: TimeInterval
    init(delay: TimeInterval = 0) { self.delay = delay }
    func append(_ event: String) {
        events.withLock { $0.append(Thread.isMainThread ? "main:" + event : event) }
    }
    var history: [String] { events.withLock { $0 } }
}

private nonisolated final class ProbeCamera: ChatTileSource {
    let record: CaptureRecord
    init(_ record: CaptureRecord) { self.record = record; record.append("created") }
    func start(_ frames: ChatTileFrames) -> Bool { record.append("start"); return true }
    func stop() {
        record.append("stopping")
        if record.delay > 0 { Thread.sleep(forTimeInterval: record.delay) }
        record.append("stopped")
    }
    deinit { record.append("released") }
}

nonisolated final class ChatTileCaptureTests: XCTestCase {
    @MainActor private func waitFor(_ predicate: () -> Bool, timeout: TimeInterval = 4) async throws {
        let deadline = CACurrentMediaTime() + timeout
        while !predicate() {
            if CACurrentMediaTime() >= deadline { throw WaitError.deadline }
            try await Task.sleep(for: .milliseconds(12))
        }
    }
    private enum WaitError: Error { case deadline }

    @MainActor func testSlowStopKeepsMainActorFreeAndOrdersHandoff() async throws {
        let record = CaptureRecord(delay: 0.65)
        let capture = ChatTileCapture(queue: DispatchQueue(label: "test.chat.slow")) { ProbeCamera(record) }
        let surface = AVSampleBufferDisplayLayer()
        let target = ChatTileFrames(surface.sampleBufferRenderer)
        capture.start(target)
        try await waitFor { record.history.contains("start") }
        let start = CACurrentMediaTime()
        capture.stop(target)
        capture.stop(target)
        XCTAssertTrue(target.isCancelled)
        XCTAssertLessThan(CACurrentMediaTime() - start, 0.1)
        try await waitFor { record.history.contains("stopping") }
        try await Task.sleep(for: .milliseconds(45))
        XCTAssertFalse(record.history.contains("stopped"))
        await capture.prepareForFullScreen()
        XCTAssertEqual(record.history, ["created", "start", "stopping", "stopped", "released"])
    }

    @MainActor func testCancelledStartsAreSkippedAndStaleStopCannotCloseNewPreview() async throws {
        let record = CaptureRecord()
        let queue = DispatchQueue(label: "test.chat.burst")
        let capture = ChatTileCapture(queue: queue) { ProbeCamera(record) }
        let surface = AVSampleBufferDisplayLayer()
        let renderer = surface.sampleBufferRenderer
        queue.suspend()
        for _ in 0..<100 {
            let dropped = ChatTileFrames(renderer)
            capture.start(dropped)
            capture.stop(dropped)
        }
        let first = ChatTileFrames(renderer)
        capture.start(first)
        queue.resume()
        try await waitFor { record.history.contains("start") }
        let second = ChatTileFrames(renderer)
        capture.stop(first)
        capture.start(second)
        capture.start(second)
        capture.stop(first)
        try await waitFor { record.history.count >= 5 }
        XCTAssertFalse(second.isCancelled)
        await capture.prepareForFullScreen()
        XCTAssertTrue(second.isCancelled)
        XCTAssertEqual(record.history, ["created", "start", "stopping", "stopped", "start", "stopping", "stopped", "released"])
    }

    @MainActor func testStoppedSourceExpiresOnWorker() async throws {
        let record = CaptureRecord()
        let capture = ChatTileCapture(queue: DispatchQueue(label: "test.chat.expiry")) { ProbeCamera(record) }
        let surface = AVSampleBufferDisplayLayer()
        let target = ChatTileFrames(surface.sampleBufferRenderer)
        capture.start(target)
        try await waitFor { record.history.contains("start") }
        capture.stop(target)
        try await waitFor { record.history.contains("released") }
        XCTAssertEqual(record.history, ["created", "start", "stopping", "stopped", "released"])
    }
}

#if !targetEnvironment(simulator)
/// Explicitly opt in on a foreground, unlocked test phone. No photo capture, recording,
/// screenshot or photo-library access. Only lifecycle counts and timing leave the test.
nonisolated final class ChatCameraDeviceTests: XCTestCase {
    @MainActor private func waitFor(_ predicate: () -> Bool, timeout: TimeInterval = 6) async throws {
        let deadline = CACurrentMediaTime() + timeout
        while !predicate() {
            guard CACurrentMediaTime() < deadline else { throw WaitError.deadline }
            try await Task.sleep(for: .milliseconds(12))
        }
    }
    private enum WaitError: Error { case deadline }

    @MainActor func testLiveTileAndPhotoCameraHandoff() async throws {
        guard ProcessInfo.processInfo.environment["HK_CHAT_CAMERA_HARDWARE"] == "1" else {
            throw XCTSkip("Run only on an authorized test device")
        }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            XCTFail("Camera access must already be granted"); return
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        let tile = ChatCameraTileView(frame: CGRect(x: 12, y: 110, width: 128, height: 256))
        host.view.addSubview(tile)
        defer { tile.setActive(false); tile.removeFromSuperview(); ChatTileCapture.shared.discardIdle() }
        try await waitFor { UIApplication.shared.applicationState == .active }
        var firstFrames = [Double]()
        var stops = [Double]()
        var worstGap = 0.0
        let pulse = Task { @MainActor in
            var last = CACurrentMediaTime()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
                let now = CACurrentMediaTime()
                worstGap = max(worstGap, (now - last) * 1000)
                last = now
            }
        }
        defer { pulse.cancel() }
        for index in 0..<100 {
            let start = CACurrentMediaTime()
            tile.setActive(true)
            try await waitFor { tile.hasLiveImage }
            firstFrames.append((CACurrentMediaTime() - start) * 1000)
            let stop = CACurrentMediaTime()
            if index.isMultiple(of: 2) { tile.removeFromSuperview() }
            tile.setActive(false)
            stops.append((CACurrentMediaTime() - stop) * 1000)
            XCTAssertFalse(tile.hasLiveImage)
            if tile.superview == nil { host.view.addSubview(tile) }
            if index == 0 || (index + 1).isMultiple(of: 10) {
                print("CAM_QA cycles=\(index + 1) maxStopMs=\(stops.max()!) maxGapMs=\(worstGap)")
            }
        }
        print("CAM_QA firstMs=\(firstFrames[0]) p95FirstMs=\(firstFrames.sorted()[94]) p95StopMs=\(stops.sorted()[94])")
        XCTAssertLessThan(stops.max()!, 50)
        XCTAssertLessThan(worstGap, 250)
        for pass in 0..<3 {
            tile.setActive(true)
            try await waitFor { tile.hasLiveImage }
            tile.setActive(false)
            let chat = ChatCameraSession(limit: 1, requestAlbum: { _, _ in XCTFail() }, completion: { XCTAssertTrue($0.isEmpty) })
            let full = CustomCameraHostViewController(chatSession: chat, onMediaBatchCaptured: { _ in XCTFail() },
                onImageCaptured: { _ in XCTFail() }, onVideoCaptured: { _, _ in XCTFail() }, onClose: { chat.finish([]) })
            chat.host = full
            full.modalPresentationStyle = .fullScreen
            host.present(full, animated: false)
            let manager = try XCTUnwrap(chat.manager)
            try await waitFor { manager.attributes.isSessionReady && manager.cameraMetalView.currentFrame != nil }
            XCTAssertNil(manager.cameraLayer.session)
            XCTAssertTrue(manager.photoOutput.output.connection(with: .video)?.isActive == true)
            if pass == 0 {
                manager.pauseForBackground()
                await manager.resumeFromForegroundIfNeeded()
                try await waitFor { manager.attributes.isSessionReady }
                // Drain queued stops before verifying that readiness was genuine.
                await ChatTileCapture.shared.prepareForFullScreen()
                XCTAssertTrue(manager.captureSession.isRunning)
                XCTAssertNil(manager.cameraLayer.session)
                XCTAssertTrue(manager.photoOutput.output.connection(with: .video)?.isActive == true)
            }
            if pass == 1 {
                let retired = manager.captureSession as? AVCaptureSession
                manager.attributes.sessionState = .failed
                await manager.rebuildSessionAfterRuntimeErrorIfNeeded()
                try await waitFor { manager.attributes.isSessionReady }
                XCTAssertFalse(retired === (manager.captureSession as? AVCaptureSession))
                XCTAssertFalse(retired?.isRunning ?? true)
                XCTAssertTrue(manager.photoOutput.output.connection(with: .video)?.isActive == true)
            }
            print("CAM_QA fullReady=\(pass + 1) maxGapMs=\(worstGap)")
            chat.finish([])
            try await waitFor { host.presentedViewController == nil && full.presentingViewController == nil }
        }
        tile.setActive(true)
        try await waitFor { tile.hasLiveImage }
        tile.setActive(false)
        await ChatTileCapture.shared.prepareForFullScreen()
        print("CAM_QA handoffs=3 restored=true overallMaxGapMs=\(worstGap)")
        XCTAssertLessThan(worstGap, 250)
    }
}
#endif
