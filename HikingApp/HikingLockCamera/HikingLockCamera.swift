import AVFoundation
import AVKit
import ExtensionKit
import LockedCameraCapture
import Photos
import SwiftUI

@main
struct HikingLockCamera: LockedCameraCaptureExtension {
    var body: some LockedCameraCaptureExtensionScene {
        LockedCameraCaptureUIScene { _ in LockView() }
    }
}

@MainActor
private final class CaptureController: NSObject, AVCapturePhotoCaptureDelegate {
    let session = AVCaptureSession()
    let output = AVCapturePhotoOutput()
    var busy = false
    var status: (String) -> Void = { _ in }

    func start() async {
        guard await AVCaptureDevice.requestAccess(for: .video),
              let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else {
            status(String(localized: "请解锁并在徒步相机中授权相机"))
            return
        }
        session.sessionPreset = .photo
        session.addInput(input)
        guard session.canAddOutput(output) else { status(String(localized: "无法启动相机")); return }
        session.addOutput(output)
        await runner.start(session)
    }

    private let runner = SessionRunner()

    func snap() {
        guard session.isRunning, !busy else { return }
        busy = true
        status(String(localized: "拍摄中"))
        output.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
    }

    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = photo.fileDataRepresentation()
        Task { @MainActor in
            defer { busy = false }
            guard let data else { status(String(localized: "拍摄失败，请重试")); return }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
                }
                status(String(localized: "已保存到照片"))
            } catch { status(String(localized: "请解锁并允许添加照片")) }
        }
    }
}

extension AVCaptureSession: @retroactive @unchecked Sendable {}
private actor SessionRunner {
    func start(_ session: AVCaptureSession) { session.startRunning() }
}

private final class Preview: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
}

private struct Viewfinder: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> Preview {
        let view = Preview()
        let layer = view.layer as? AVCaptureVideoPreviewLayer
        layer?.session = session
        layer?.videoGravity = .resizeAspectFill
        return view
    }
    func updateUIView(_ uiView: Preview, context: Context) {}
}

private struct LockView: View {
    @State private var camera = CaptureController()
    @State private var message = ""

    var body: some View {
        ZStack(alignment: .bottom) {
            Viewfinder(session: camera.session).ignoresSafeArea()
            VStack(spacing: 18) {
                Text(message).shadow(radius: 3)
                Button { camera.snap() } label: {
                    Circle().fill(.white).padding(5).overlay(Circle().stroke(.white, lineWidth: 3))
                        .frame(width: 72, height: 72)
                }.accessibilityLabel(String(localized: "拍照"))
            }.foregroundStyle(.white).padding(.bottom, 32)
        }
        .onCameraCaptureEvent { event in if event.phase == .ended { camera.snap() } }
        .task {
            camera.status = { [binding = $message] in binding.wrappedValue = $0 }
            await camera.start()
        }
    }
}
