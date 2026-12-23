import AVFoundation
import os

/// A fresh display target for each visibility interval. Only the video delivery queue
/// touches the renderer after publication. No layer or view owns the capture session.
nonisolated final class ChatTileFrames: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let renderer: AVSampleBufferVideoRenderer
    private let cancelled = OSAllocatedUnfairLock(initialState: false)
    var isCancelled: Bool { cancelled.withLock { $0 } }
    func cancel() { cancelled.withLock { $0 = true } }

    init(_ renderer: AVSampleBufferVideoRenderer) { self.renderer = renderer }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !isCancelled else { return }
        if renderer.requiresFlushToResumeDecoding || renderer.status == .failed { renderer.flush() }
        guard renderer.isReadyForMoreMediaData else { return }
        if !buffer.sampleAttachments.isEmpty { buffer.sampleAttachments[0][.displayImmediately] = true }
        renderer.enqueue(buffer)
    }
}

nonisolated protocol ChatTileSource: AnyObject {
    func start(_ frames: ChatTileFrames) -> Bool
    func stop()
}

/// Constructed, configured, stopped and released exclusively on the chat capture queue.
private nonisolated final class CameraTileSource: ChatTileSource {
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let delivery = DispatchQueue(label: "hiking.camera.chat.frames", qos: .userInitiated)

    private func configure() -> Bool {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let input = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
        guard session.canAddInput(input) else { return false }
        session.addInput(input)
        output.alwaysDiscardsLateVideoFrames = true
        guard session.canAddOutput(output) else { return false }
        session.addOutput(output)
        guard let connection = output.connection(with: .video) else { return false }
        if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = device.position == .front
        }
        return true
    }

    func start(_ frames: ChatTileFrames) -> Bool {
        dispatchPrecondition(condition: .notOnQueue(.main))
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
              !frames.isCancelled, !session.inputs.isEmpty || configure(), !frames.isCancelled else { return false }
        output.setSampleBufferDelegate(frames, queue: delivery)
        session.startRunning()
        return session.isRunning
    }

    func stop() {
        dispatchPrecondition(condition: .notOnQueue(.main))
        output.setSampleBufferDelegate(nil, queue: nil)
        if session.isRunning { session.stopRunning() }
    }
}

/// All mutable state below is confined to queue. In particular, the UI never owns a
/// session, even indirectly through a closure that could release its last reference.
nonisolated final class ChatTileCapture: @unchecked Sendable {
    static let queue = DispatchQueue(label: "hiking.camera.chat", qos: .userInitiated)
    static let shared = ChatTileCapture(queue: queue) { CameraTileSource() }
    private static let log = OSSignposter(subsystem: "cn.zhaodk.DreamHua", category: "ChatCamera")
    private let worker: DispatchQueue
    private let makeSource: @Sendable () -> any ChatTileSource
    private var source: (any ChatTileSource)?
    private var active: ChatTileFrames?
    private var revision: UInt64 = 0

    init(queue: DispatchQueue, makeSource: @escaping @Sendable () -> any ChatTileSource) {
        worker = queue
        self.makeSource = makeSource
    }

    func start(_ frames: ChatTileFrames) {
        worker.async {
            guard !frames.isCancelled, self.active !== frames else { return }
            self.stopCurrent()
            self.revision &+= 1
            if self.source == nil { self.source = self.makeSource() }
            self.active = frames
            let interval = Self.log.beginInterval("TileStart")
            let started = self.source?.start(frames) == true
            Self.log.endInterval("TileStart", interval)
            if !started {
                self.stopCurrent()
                self.source = nil
            }
        }
    }

    func stop(_ frames: ChatTileFrames) {
        frames.cancel()
        worker.async { [self] in
            guard self.active === frames else { return }
            self.stopCurrent()
            // Reuse only a stopped session. Never keep the camera running offscreen.
            let stoppedAt = self.revision
            self.worker.asyncAfter(deadline: .now() + .milliseconds(900)) { [weak self] in
                guard let self, self.revision == stoppedAt, self.active == nil else { return }
                self.source = nil
            }
        }
    }

    private func stopCurrent() {
        dispatchPrecondition(condition: .onQueue(worker))
        guard let active else { return }
        active.cancel()
        let interval = Self.log.beginInterval("TileStop")
        source?.stop()
        self.active = nil
        Self.log.endInterval("TileStop", interval)
    }

    func discardIdle() {
        worker.async { if self.active == nil { self.source = nil } }
    }

    /// Full-screen capture can await this without blocking UIKit or racing a pending stop.
    func prepareForFullScreen() async {
        await withCheckedContinuation { continuation in
            worker.async {
                self.stopCurrent()
                self.source = nil
                continuation.resume()
            }
        }
    }
}
