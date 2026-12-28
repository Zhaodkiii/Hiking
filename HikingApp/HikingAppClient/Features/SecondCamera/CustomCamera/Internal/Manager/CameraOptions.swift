import AVFoundation
import CoreLocation
import SwiftUI

enum CaptureMode: String, CaseIterable {
    case photo = "照片", professional = "专业", live = "实况", depth = "人像", raw = "ProRAW", burst = "连拍"
    case movie = "录像", fourK = "4K", slow = "慢动作", lapse = "延时"

    var video: Bool { [.movie, .fourK, .slow, .lapse].contains(self) }
    var audio: Bool { self == .live || self == .movie || self == .fourK }
}

struct CameraOptions {
    var mode: CaptureMode = .photo
    var dimensions: [CMVideoDimensions] = []
    var size: CMVideoDimensions?
    var saving = false
    var saveError: String?
    var configuring = false
    var finishing = false
    var locked = false
    var focus: CGPoint?
    var message: String?
    var macro = false
    var roll: Double?
    var burstCount = 0
}

extension CMVideoDimensions {
    var megapixels: Int { Int((Double(width) * Double(height) / 1_000_000).rounded()) }
}

final class CameraGeotag: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    func start() {
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        else { locationManagerDidChangeAuthorization(manager) }
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if [.authorizedAlways, .authorizedWhenInUse].contains(manager.authorizationStatus) {
            manager.startUpdatingLocation()
        }
    }
    var location: CLLocation? {
        guard let value = manager.location, value.horizontalAccuracy >= 0,
              abs(value.timestamp.timeIntervalSinceNow) < 60 else { return nil }
        return value
    }
    func stop() {
        manager.stopUpdatingLocation()
        manager.delegate = nil
    }
}

extension CustomCameraManager {
    var isBusy: Bool {
        tools.configuring || tools.finishing || photoOutput.inFlight || videoOutput.output.isRecording
    }

    private var wideCamera: AVCaptureDevice? {
        guard let current = getCameraInput()?.device as? AVCaptureDevice else { return nil }
        return current.constituentDevices.first { $0.deviceType == .builtInWideAngleCamera } ?? current
    }

    var slowFormat: AVCaptureDevice.Format? {
        wideCamera?.formats.last {
            let size = $0.formatDescription.dimensions
            return size.width == 1920 && size.height == 1080 &&
                $0.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= 120 && $0.maxFrameRate >= 120 }
        }
    }

    var modes: [CaptureMode] {
        guard standalone, let session = captureSession as? AVCaptureSession else { return [.photo] }
        let photo = photoOutput.output
        return CaptureMode.allCases.filter {
            switch $0 {
            case .professional: wideCamera?.isExposureModeSupported(.custom) == true
            case .live: photo.isLivePhotoCaptureSupported || tools.mode.video
            case .raw: photo.isAppleProRAWSupported
            case .depth: photo.isDepthDataDeliverySupported
            case .fourK: session.canSetSessionPreset(.hd4K3840x2160)
            case .slow: slowFormat != nil
            default: true
            }
        }
    }

    func configureCameraFeatures() {
        guard let device = activeCamera, let session = captureSession as? AVCaptureSession else { return }
        focusTask?.cancel()
        tools.size = nil
        tools.focus = nil
        tools.locked = false
        zoomObservation = device.observe(\.videoZoomFactor, options: [.new]) { [weak self] device, _ in
            Task { @MainActor in
                guard let self, let device = self.activeCamera else { return }
                if self.attributes.zoomFactor != device.videoZoomFactor { self.attributes.zoomFactor = device.videoZoomFactor }
            }
        }
        if device.isLowLightBoostSupported, (try? device.lockForConfiguration()) != nil {
            device.automaticallyEnablesLowLightBoostWhenAvailable = true
            device.unlockForConfiguration()
        }
        if session.supportsControls {
            session.setControlsDelegate(self, queue: .main)
            for control in session.controls { session.removeControl(control) }
            let controls: [AVCaptureControl] = [AVCaptureSystemZoomSlider(device: device),
                                               AVCaptureSystemExposureBiasSlider(device: device)]
            for control in controls where session.canAddControl(control) { session.addControl(control) }
        }
        if standalone && !tools.mode.video {
            configureStillOutput()
        }
    }

    func configureStillOutput() {
        guard let camera = activeCamera else { return }
        let photo = photoOutput.output
        let mode = tools.mode
        let sizes = camera.activeFormat.supportedMaxPhotoDimensions.sorted { $0.width < $1.width }
        tools.dimensions = sizes.filter { $0.megapixels != 24 || photo.isAutoDeferredPhotoDeliverySupported }
        if let maxSize = sizes.last { photo.maxPhotoDimensions = maxSize }
        photo.maxPhotoQualityPrioritization = .quality
        if photo.isLivePhotoCaptureSupported { photo.isLivePhotoCaptureEnabled = mode == .live }
        if photo.isDepthDataDeliverySupported { photo.isDepthDataDeliveryEnabled = mode == .depth }
        if photo.isAppleProRAWSupported { photo.isAppleProRAWEnabled = mode == .raw }
        if photo.isAutoDeferredPhotoDeliverySupported {
            photo.isAutoDeferredPhotoDeliveryEnabled = mode == .photo && tools.size?.megapixels == 24
        }
        if photo.isZeroShutterLagSupported { photo.isZeroShutterLagEnabled = mode == .burst || mode == .photo }
        if photo.isResponsiveCaptureSupported { photo.isResponsiveCaptureEnabled = mode == .burst }
        if photo.isFastCapturePrioritizationSupported { photo.isFastCapturePrioritizationEnabled = mode == .burst }
    }

    func selectMode(_ mode: CaptureMode) {
        guard standalone, !isBusy, mode != tools.mode else { return }
        tools.configuring = true
        modeTask = Task {
            let audio = mode.audio ? await AVCaptureDevice.requestAccess(for: .audio) : false
            guard !Task.isCancelled else { return }
            defer { tools.configuring = false }
            do {
                try applyMode(mode, audio: audio)
                if mode.audio && !audio { tools.message = L10n.ui("麦克风未授权，将静音拍摄") }
            } catch {
                do {
                    try applyMode(.photo, audio: false)
                    tools.message = L10n.ui("当前镜头不支持此模式，已返回照片模式")
                } catch {
                    attributes.sessionState = .failed
                    attributes.isSessionReady = false
                    attributes.error = .cannotSetupOutput
                }
            }
        }
    }

    private func applyMode(_ mode: CaptureMode, audio: Bool) throws {
        guard let session = captureSession as? AVCaptureSession, let base = getCameraInput() as? AVCaptureDeviceInput else {
            throw CustomCameraError.cannotSetupInput
        }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        let photo = photoOutput.output
        let movie = videoOutput.output
        if photo.isFastCapturePrioritizationEnabled { photo.isFastCapturePrioritizationEnabled = false }
        if photo.isResponsiveCaptureEnabled { photo.isResponsiveCaptureEnabled = false }
        if photo.isLivePhotoCaptureEnabled { photo.isLivePhotoCaptureEnabled = false }
        if photo.isAutoDeferredPhotoDeliveryEnabled { photo.isAutoDeferredPhotoDeliveryEnabled = false }
        if photo.isDepthDataDeliveryEnabled { photo.isDepthDataDeliveryEnabled = false }
        if photo.isAppleProRAWEnabled { photo.isAppleProRAWEnabled = false }
        if session.outputs.contains(movie) { session.removeOutput(movie) }
        for case let input as AVCaptureDeviceInput in session.inputs where input.device.hasMediaType(.audio) {
            session.removeInput(input)
        }
        let previous = dedicatedInput ?? base
        if tools.mode == .slow || tools.mode == .professional || tools.locked {
            let camera = previous.device
            try camera.lockForConfiguration()
            camera.activeVideoMinFrameDuration = .invalid
            camera.activeVideoMaxFrameDuration = .invalid
            if camera.isFocusModeSupported(.continuousAutoFocus) { camera.focusMode = .continuousAutoFocus }
            if camera.isExposureModeSupported(.continuousAutoExposure) { camera.exposureMode = .continuousAutoExposure }
            if camera.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { camera.whiteBalanceMode = .continuousAutoWhiteBalance }
            camera.unlockForConfiguration()
        }
        var next = base
        if [.professional, .slow].contains(mode), let wideCamera, wideCamera !== base.device {
            next = try AVCaptureDeviceInput(device: wideCamera)
        }
        if previous !== next {
            session.removeInput(previous)
            guard session.canAddInput(next) else {
                if session.canAddInput(previous) { session.addInput(previous) }
                throw CustomCameraError.cannotSetupInput
            }
            session.addInput(next)
            dedicatedInput = next === base ? nil : next
        }
        let device = next.device
        let preset: AVCaptureSession.Preset = mode == .fourK ? .hd4K3840x2160 : (mode.video ? .hd1920x1080 : .photo)
        guard session.canSetSessionPreset(preset) else { throw CustomCameraError.cannotSetupOutput }
        session.sessionPreset = preset
        tools.mode = mode
        tools.size = nil
        tools.message = nil
        attributes.outputType = mode.video ? .video : .photo
        attributes.resolution = preset
        if audio {
            if let input = AVCaptureDeviceInput.get(mediaType: .audio, position: nil), session.canAddInput(input) {
                session.addInput(input)
            } else {
                tools.message = L10n.ui("麦克风不可用，将静音拍摄")
            }
        }
        if mode.video {
            guard session.canAddOutput(movie) else { throw CustomCameraError.cannotSetupOutput }
            try videoOutput.setup(parent: self)
            if mode == .slow {
                guard let format = slowFormat else { throw CustomCameraError.cannotSetupOutput }
                try device.lockForConfiguration()
                device.activeFormat = format
                let duration = CMTime(value: 1, timescale: 120)
                device.activeVideoMinFrameDuration = duration
                device.activeVideoMaxFrameDuration = duration
                device.unlockForConfiguration()
            }
            if let connection = movie.connection(with: .video), connection.isVideoStabilizationSupported {
                connection.preferredVideoStabilizationMode = .auto
            }
        } else {
            guard modes.contains(mode) else { throw CustomCameraError.cannotSetupOutput }
        }
        configureCameraFeatures()
        if mode == .raw && !photo.availableRawPhotoPixelFormatTypes.contains(where: AVCapturePhotoOutput.isAppleProRAWPixelFormat) {
            throw CustomCameraError.cannotSetupOutput
        }
        try applyDefaultWideZoomPreset()
        resetAttributes(device: device)
    }

    func lockFocus(at point: CGPoint) {
        guard let camera = activeCamera, camera.isFocusModeSupported(.locked),
              camera.isExposureModeSupported(.locked) else { return }
        try? setCameraFocus(at: point)
        focusTask = Task { [weak self] in
            for _ in 0..<15 {
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled else { return }
                if !camera.isAdjustingFocus && !camera.isAdjustingExposure { break }
            }
            guard let self, self.activeCamera === camera, (try? camera.lockForConfiguration()) != nil else { return }
            camera.focusMode = .locked
            camera.exposureMode = .locked
            camera.unlockForConfiguration()
            self.tools.locked = true
        }
    }
}

extension CustomCameraManager: @preconcurrency AVCaptureSessionControlsDelegate {
    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {}
    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {}
    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {}
}
