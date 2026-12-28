import AVFoundation
import AVKit
import SwiftUI

/// 仅在获得相机权限后创建。定位刷新不应重建采集会话。
struct HikingWaypointCamera: View {
    @StateObject private var manager = makeManager()
    let busy: Bool
    let beginCapture: () -> Bool
    let onPhoto: (UIImage) -> Void
    let onFailure: (String) -> Void

    static func makeManager() -> CustomCameraManager {
        let manager = CustomCameraManager(captureSession: AVCaptureSession(), captureDeviceInputType: AVCaptureDeviceInput.self)
        manager.attributes.isAudioSourceAvailable = false
        manager.attributes.outputType = .photo
        manager.attributes.isGridVisible = false
        if manager.backCameraInput == nil { manager.attributes.cameraPosition = .front }
        return manager
    }

    var body: some View {
        configuredCamera(manager).startSession()
    }

    func configuredCamera(_ manager: CustomCameraManager) -> CustomCameraView {
        CustomCameraView(manager: manager)
            .setCameraScreen { manager, namespace, close in
                WaypointCameraScreen(cameraManager: manager, namespace: namespace, closeCustomCameraAction: close,
                                     busy: busy, beginCapture: beginCapture, onFailure: onFailure)
            }
            .setErrorScreen { error, close in
                WaypointCameraError(error: error, closeCustomCameraAction: close)
            }
            .setCapturedMediaScreen(nil)
            .onImageCaptured { image, _ in
                // 交给沿途标记草稿，避免进入独立相机的多图编辑队列。
                manager.clearCapturedMediaSession()
                onPhoto(image)
            }
    }
}

private struct WaypointCameraError: CustomCameraErrorScreen {
    let error: CustomCameraError
    let closeCustomCameraAction: () -> Void

    var body: some View {
        Label(L10n.ui("相机暂不可用，可从相册添加照片"), systemImage: "camera")
            .padding()
    }
}

private struct WaypointCameraScreen: CustomCameraScreen {
    @ObservedObject var cameraManager: CustomCameraManager
    let namespace: Namespace.ID
    let closeCustomCameraAction: () -> Void
    let busy: Bool
    let beginCapture: () -> Bool
    let onFailure: (String) -> Void
    @State private var switching = false

    var body: some View {
        ZStack {
            createCameraOutputView().ignoresSafeArea().accessibilityHidden(true)
            LinearGradient(colors: [.black.opacity(0.45), .clear, .clear, .black.opacity(0.7)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea().allowsHitTesting(false)
            if cameraManager.attributes.sessionState == .failed {
                Text(L10n.ui("相机暂不可用，可从相册添加照片"))
            } else if !isCameraControlsEnabled {
                ProgressView().tint(.white).accessibilityLabel(L10n.ui("相机启动中"))
            } else if !busy {
                controls
                    .onCameraCaptureEvent(isEnabled: !switching && !busy) { event in
                        if event.phase == .ended, !cameraManager.isBusy, beginCapture() { captureOutput() }
                    }
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 20) {
            ZStack(alignment: .trailing) {
                Color.clear.frame(height: 44).allowsHitTesting(false)
                if hasFlash {
                    Button {
                        setFlashMode(flashMode == .off ? .on : .off)
                    } label: {
                        Image(systemName: flashMode == .off ? "bolt.slash.fill" : "bolt.fill")
                            .foregroundStyle(flashMode == .off ? Color.white : .yellow)
                            .frame(width: 44, height: 44).background(.black.opacity(0.45), in: Circle())
                    }
                    .accessibilityLabel(flashMode == .off ? L10n.ui("开启闪光灯") : L10n.ui("关闭闪光灯"))
                    .frame(maxWidth: .infinity)
                }
                if cameraManager.frontCameraInput != nil && cameraManager.backCameraInput != nil {
                    Button(action: flip) {
                        Image(systemName: "camera.rotate").frame(width: 44, height: 44)
                            .background(.black.opacity(0.45), in: Circle())
                    }.accessibilityLabel(L10n.ui("切换前后摄像头"))
                }
            }
            Spacer()
            if availableZoomPresets.count > 1 {
                zoomControls
            }
            Button {
                guard isCameraControlsEnabled, !switching, beginCapture() else { return }
                captureOutput()
            } label: {
                Circle().fill(.white).padding(5).overlay(Circle().stroke(.white, lineWidth: 3))
                    .frame(width: 72, height: 72)
            }
            .accessibilityLabel(L10n.ui("拍摄沿途照片")).accessibilityIdentifier("waypoint.shutter")
        }.padding(20).disabled(switching)
    }

    private var zoomControls: some View {
        let current = cameraManager.displayZoomFactor(for: zoomFactor)
        let selected = cameraManager.selectedZoomPreset(for: zoomFactor)
        return HStack(spacing: 4) {
            ForEach(availableZoomPresets) { preset in
                let active = selected?.id == preset.id
                Button {
                    do { try setZoomPreset(preset) }
                    catch { onFailure(L10n.ui("无法调整相机变焦，请重试。")) }
                } label: {
                    Text(CameraZoomPreset.zoomLabel(displayZoomFactor: preset.displayZoomFactor,
                                                    currentDisplayZoomFactor: current, isSelected: active))
                        .font(.subheadline.bold().monospacedDigit())
                        .foregroundStyle(active ? Color.yellow : .white)
                        .frame(width: 44, height: 44)
                        .background(.white.opacity(active ? 0.18 : 0), in: Circle())
                }.accessibilityAddTraits(active ? .isSelected : [])
            }
        }.padding(4).background(.black.opacity(0.5), in: Capsule())
    }

    private func flip() {
        switching = true
        Task { @MainActor in
            defer { switching = false }
            setFlashMode(.off)
            do { try await setCameraPosition(cameraPosition == .front ? .back : .front) }
            catch { onFailure(L10n.ui("切换摄像头失败，请重试。")) }
        }
    }
}
