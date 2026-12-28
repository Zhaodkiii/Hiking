//
//  CustomCameraManager+PhotoOutput.swift of MijickCamera
//
//  Created by Tomasz Kurylik. Sending ❤️ from Kraków!
//    - Mail: tomasz.kurylik@mijick.com
//    - GitHub: https://github.com/FulcrumOne
//    - Medium: https://medium.com/@mijick
//
//  Copyright ©2024 Mijick. All rights reserved.




import AVFoundation
import AVKit
import Combine
import CoreImage
import CoreLocation

@MainActor class CustomCameraManagerPhotoOutput: NSObject {
    private(set) var parent: CustomCameraManager!
    private(set) var output: AVCapturePhotoOutput = .init()
    /// 拍摄瞬间的 `frameOrientation`，与实时预览一致，避免异步回调时方向已变化。
    private var captureFrameOrientation: CGImagePropertyOrientation?
    private(set) var inFlight = false
    private var original = CameraOriginal()
    private var preview: UIImage?
    private var movieURL: URL?
    private var remaining = 0
    private var renderedPortrait = false
}

// MARK: Setup
extension CustomCameraManagerPhotoOutput {
    func bindChatOutput(_ output: AVCapturePhotoOutput, parent: CustomCameraManager) {
        self.output = output
        self.parent = parent
    }

    func setup(parent: CustomCameraManager) throws(CustomCameraError) {
        self.parent = parent
        try self.parent.captureSession.add(output: output)
    }
}


// MARK: - CAPTURE PHOTO



// MARK: Capture
extension CustomCameraManagerPhotoOutput {
    func capture() {
        guard let parent else {
            SparkLogger.log(
                level: .error,
                module: .camera,
                message: "CustomCameraManagerPhotoOutput: 忽略拍照，parent 为空"
            )
            return
        }

        guard !inFlight, output.connection(with: .video)?.isActive == true else { return }
        remaining = parent.tools.mode == .burst ? min(5, parent.attributes.multiCaptureStore.remainingCapacity) : 1
        parent.tools.burstCount = 0
        nextFrame()
    }

    private func nextFrame() {
        guard let parent, parent.photoOutput === self, parent.attributes.isSessionReady,
              output.connection(with: .video)?.isActive == true else { return }
        inFlight = true
        preview = nil
        renderedPortrait = false
        original = CameraOriginal()
        movieURL = nil
        if parent.standalone { original.location = parent.geotag.location }
        let settings = getPhotoOutputSettings(parent: parent)

        SparkLogger.log(
            level: .info,
            module: .camera,
            message: "CustomCameraManagerPhotoOutput: 开始拍照 flash=\(parent.attributes.flashMode) orientation=\(parent.attributes.deviceOrientation)"
        )
        captureFrameOrientation = parent.attributes.frameOrientation
        configureOutput(parent: parent)
        output.capturePhoto(with: settings, delegate: self)
        parent.cameraMetalView.performImageCaptureAnimation()
    }
}
private extension CustomCameraManagerPhotoOutput {
    func getPhotoOutputSettings(parent: CustomCameraManager) -> AVCapturePhotoSettings {
        let mode = parent.tools.mode
        let codec: AVVideoCodecType = output.availablePhotoCodecTypes.contains(.hevc) ? .hevc : .jpeg
        let format = [AVVideoCodecKey: codec]
        let settings: AVCapturePhotoSettings
        if mode == .raw, let raw = output.availableRawPhotoPixelFormatTypes.first(where: AVCapturePhotoOutput.isAppleProRAWPixelFormat) {
            settings = AVCapturePhotoSettings(rawPixelFormatType: raw, processedFormat: format)
        } else {
            settings = AVCapturePhotoSettings(format: format)
        }
        if parent.standalone {
            if let size = parent.tools.size, [.photo, .professional, .raw].contains(mode) { settings.maxPhotoDimensions = size }
            if mode != .raw { settings.photoQualityPrioritization = mode == .burst ? .speed : .quality }
            if mode == .live && output.isLivePhotoCaptureEnabled && !output.isLivePhotoCaptureSuspended {
                movieURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
                settings.livePhotoMovieFileURL = movieURL
            }
            if mode == .depth && output.isDepthDataDeliveryEnabled {
                settings.isDepthDataDeliveryEnabled = true
                settings.embedsDepthDataInPhoto = true
            }
        }
        let flash = parent.attributes.flashMode.toDeviceFlashMode()
        if mode != .burst && output.supportedFlashModes.contains(flash) { settings.flashMode = flash }
        return settings
    }
    func configureOutput(parent: CustomCameraManager) {
        guard let connection = output.connection(with: .video) else {
            SparkLogger.log(
                level: .warning,
                module: .camera,
                message: "CustomCameraManagerPhotoOutput: 配置照片输出时无视频连接"
            )
            return
        }

        guard connection.isVideoMirroringSupported else {
            SparkLogger.log(
                level: .warning,
                module: .camera,
                message: "CustomCameraManagerPhotoOutput: 不支持视频镜像"
            )
            connection.videoOrientation = parent.attributes.deviceOrientation
            return
        }

        connection.isVideoMirrored = parent.attributes.mirrorOutput ? parent.attributes.cameraPosition != .front : parent.attributes.cameraPosition == .front
        connection.videoOrientation = parent.attributes.deviceOrientation
    }
}

// MARK: Receive Data
extension CustomCameraManagerPhotoOutput: @preconcurrency AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: (any Error)?) {
        guard parent?.photoOutput === self else { return }
        if let error {
            SparkLogger.log(
                level: .error,
                module: .camera,
                message: "CustomCameraManagerPhotoOutput: 照片处理完成，发生错误 error=\(error.localizedDescription)"
            )
        }

        guard let parent else {
            SparkLogger.log(
                level: .error,
                module: .camera,
                message: "CustomCameraManagerPhotoOutput: 照片处理完成，缺少 parent"
            )
            return
        }

        guard let imageData = photo.fileDataRepresentation() else {
            SparkLogger.log(
                level: .error,
                module: .camera,
                message: "CustomCameraManagerPhotoOutput: 照片处理完成，缺少图片数据"
            )
            return
        }

        if parent.standalone {
            if photo.isRawPhoto { original.raw = imageData }
            else {
                original.data = imageData
                preview = UIImage(data: imageData)
                if parent.tools.mode == .depth, photo.depthData != nil,
                   let filter = parent.cameraMetalView.ciContext.depthBlurEffectFilter(forImageData: imageData, options: nil),
                   let result = filter.outputImage,
                   let pixels = parent.cameraMetalView.ciContext.createCGImage(result, from: result.extent) {
                    preview = UIImage(cgImage: pixels)
                    renderedPortrait = true
                }
            }
            return
        }
        guard let ciImage = CIImage(data: imageData) else {
            SparkLogger.log(
                level: .error,
                module: .camera,
                message: "CustomCameraManagerPhotoOutput: 照片处理完成，无法创建 CIImage bytes=\(imageData.count)"
            )
            return
        }

        let frameOrientation = captureFrameOrientation ?? parent.attributes.frameOrientation
        captureFrameOrientation = nil

        let filteredCIImage = prepareCIImage(ciImage, parent.attributes.cameraFilters)
        // 与实时预览一致：先归正像素方向，再按 frameOrientation 进入预览坐标系。
        let previewSpaceCIImage = filteredCIImage.oriented(.up).oriented(frameOrientation)
        guard let fullCGImage = prepareCGImage(previewSpaceCIImage) else {
            SparkLogger.log(
                level: .error,
                module: .camera,
                message: "CustomCameraManagerPhotoOutput: 照片处理完成，无法创建 CGImage"
            )
            return
        }
        // 使用 UIImage 裁剪路径（与竖屏原先正确逻辑一致），避免 CIImage extent 与预览流比例差异导致偏移。
        let fullUIImage = UIImage(cgImage: fullCGImage, scale: 1.0, orientation: .up)
        let capturedUIImage = parent.cropImageToViewfinderIfNeeded(fullUIImage) ?? fullUIImage
        preview = capturedUIImage
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCapturingDeferredPhotoProxy proxy: AVCaptureDeferredPhotoProxy?, error: Error?) {
        guard let data = proxy?.fileDataRepresentation() else { return }
        original.data = data
        original.deferred = true
        preview = UIImage(data: data)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingLivePhotoToMovieFileAt url: URL,
                     duration: CMTime, photoDisplayTime: CMTime, resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        if error == nil { original.motion = try? Data(contentsOf: url, options: .mappedIfSafe) }
        try? FileManager.default.removeItem(at: url)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor settings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        inFlight = false
        defer {
            if let movieURL { try? FileManager.default.removeItem(at: movieURL) }
            movieURL = nil
            original = CameraOriginal()
            preview = nil
        }
        guard let parent, parent.photoOutput === self, parent.attributes.sessionState != .idle else { return }
        guard var media = CustomCameraMedia(data: preview) else {
            parent.tools.message = error?.localizedDescription ?? L10n.ui("拍摄失败，请重试")
            if parent.tools.burstCount > 0 { parent.setCapturedMedia(parent.attributes.multiCaptureStore.selectedItem?.media) }
            return
        }
        if parent.standalone {
            media.original = original
            media.saveRenderedCopy = renderedPortrait
        }
        remaining -= 1
        if remaining > 0 && parent.attributes.isSessionReady {
            parent.attributes.multiCaptureStore.appendCamera(media)
            parent.tools.burstCount += 1
            inFlight = true
            Task { [weak self] in
                guard let self else { return }
                self.inFlight = false
                self.nextFrame()
            }
        } else {
            parent.tools.burstCount = 0
            parent.presentCapturedMedia(media)
        }
    }
}
private extension CustomCameraManagerPhotoOutput {
    func prepareCIImage(_ ciImage: CIImage, _ filters: [CIFilter]) -> CIImage {
        ciImage.applyingFilters(filters)
    }
    func prepareCGImage(_ ciImage: CIImage) -> CGImage? {
        CIContext().createCGImage(ciImage, from: ciImage.extent)
    }
}
