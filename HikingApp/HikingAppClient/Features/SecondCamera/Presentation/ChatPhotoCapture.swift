import AVFoundation

/// A single ownership transfer: build a stopped graph entirely on the capture queue,
/// then hand it to SecondCamera. No UI objects or delegates are accessed during setup.
nonisolated final class ChatPhotoCapture: @unchecked Sendable {
    let session = AVCaptureSession()
    let front = AVCaptureDeviceInput.get(mediaType: .video, position: .front)
    let back = AVCaptureDeviceInput.get(mediaType: .video, position: .back)
    let photo = AVCapturePhotoOutput()
    let video = AVCaptureVideoDataOutput()
    let position: AVCaptureDevice.Position

    private init?(preset: AVCaptureSession.Preset, preferFront: Bool) {
        dispatchPrecondition(condition: .onQueue(ChatTileCapture.queue))
        guard let input = preferFront ? (front ?? back) : (back ?? front) else { return nil }
        position = input.device.position
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if session.canSetSessionPreset(preset) { session.sessionPreset = preset }
        guard session.canAddInput(input) else { return nil }
        session.addInput(input)
        guard session.canAddOutput(photo) else { return nil }
        session.addOutput(photo)
        video.alwaysDiscardsLateVideoFrames = true
        guard session.canAddOutput(video) else { return nil }
        session.addOutput(video)
    }

    static func prepare(preset: AVCaptureSession.Preset, preferFront: Bool) async -> ChatPhotoCapture? {
        await withCheckedContinuation { continuation in
            ChatTileCapture.queue.async {
                continuation.resume(returning: ChatPhotoCapture(preset: preset, preferFront: preferFront))
            }
        }
    }
}
