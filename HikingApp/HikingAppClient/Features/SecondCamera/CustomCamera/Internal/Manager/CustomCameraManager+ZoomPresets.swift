import AVFoundation
import Foundation

extension CustomCameraManager {
    var currentDevice: (any CaptureDevice)? {
        if let dedicatedInput { return dedicatedInput.device }
        return getCameraInput()?.device
    }

    var activeCamera: AVCaptureDevice? {
        currentDevice as? AVCaptureDevice
    }

    var availableZoomPresets: [CameraZoomPreset] {
        guard let device = currentDevice else { return [] }
        return makeZoomPresets(for: device)
    }

    func setCameraZoomPreset(_ preset: CameraZoomPreset) throws {
        SparkLogger.log(
            level: .info,
            module: .camera,
            message: "SecondCamera ZoomPreset select display=\(preset.displayZoomFactor) device=\(preset.deviceZoomFactor) current=\(attributes.zoomFactor)"
        )
        guard let device = activeCamera else {
            try setCameraZoomFactor(preset.deviceZoomFactor)
            return
        }
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        device.ramp(toVideoZoomFactor: clampDeviceZoom(preset.deviceZoomFactor, device: device), withRate: 5)
    }

    func displayZoomFactor(for deviceZoomFactor: CGFloat) -> CGFloat {
        guard let device = currentDevice else { return deviceZoomFactor }
        return Self.displayZoomFactor(from: deviceZoomFactor, device: device)
    }

    func selectedZoomPreset(for deviceZoomFactor: CGFloat) -> CameraZoomPreset? {
        let presets = availableZoomPresets
        guard let device = currentDevice else { return presets.first }
        let displayZoom = Self.displayZoomFactor(from: deviceZoomFactor, device: device)
        return presets.reversed().first { displayZoom >= $0.displayZoomFactor - 0.05 }
    }

    func logAvailableZoomPresets() {
        guard let device = currentDevice else { return }
        let presets = makeZoomPresets(for: device)
        SparkLogger.log(
            level: .info,
            module: .camera,
            message: "SecondCamera ZoomPresets position=\(attributes.cameraPosition) device=\(device.deviceType) min=\(device.minAvailableVideoZoomFactor) max=\(device.maxAvailableVideoZoomFactor) presets=\(presets.map(\.displayZoomFactor))"
        )
    }

    func applyDefaultWideZoomPreset() throws {
        guard let device = currentDevice else { return }
        let wideDeviceFactor = clampDeviceZoom(
            deviceZoomFactor(for: 1, device: device),
            device: device
        )
        try setDeviceZoomFactor(wideDeviceFactor, device)
        attributes.zoomFactor = device.videoZoomFactor
    }

    func setDeviceZoomFactor(_ zoomFactor: CGFloat, _ device: any CaptureDevice) throws {
        try device.lockForConfiguration()
        if let camera = device as? AVCaptureDevice, camera.isRampingVideoZoom { camera.cancelVideoZoomRamp() }
        device.videoZoomFactor = clampDeviceZoom(zoomFactor, device: device)
        device.unlockForConfiguration()
    }
}

private extension CustomCameraManager {
    func makeZoomPresets(for device: any CaptureDevice) -> [CameraZoomPreset] {
        let multiplier = zoomFactorMultiplier(for: device)
        let switches = device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat($0.doubleValue) }
        let native = (device as? AVCaptureDevice)?.activeFormat.secondaryNativeResolutionZoomFactors ?? []
        let factors = [device.minAvailableVideoZoomFactor, 1 / multiplier] + switches + native
        var presets: [CameraZoomPreset] = []
        for factor in factors.sorted() where factor >= device.minAvailableVideoZoomFactor && factor <= device.maxAvailableVideoZoomFactor {
            let display = factor * multiplier
            if let last = presets.last, display - last.displayZoomFactor < 0.05 { continue }
            let kind: CameraZoomPreset.Kind
            if display < 0.99 { kind = .ultraWide }
            else if display < 1.01 { kind = .wide }
            else { kind = switches.contains(factor) ? .telephoto : .custom }
            presets.append(.init(id: String(format: "%g", display), kind: kind,
                                 displayZoomFactor: display, deviceZoomFactor: factor))
        }
        return presets
    }

    func clampDeviceZoom(_ factor: CGFloat, device: any CaptureDevice) -> CGFloat {
        min(max(factor, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
    }

    func deviceZoomFactor(for displayZoomFactor: CGFloat, device: any CaptureDevice) -> CGFloat {
        displayZoomFactor / zoomFactorMultiplier(for: device)
    }

    static func multiplier(_ device: any CaptureDevice) -> CGFloat {
        if let camera = device as? AVCaptureDevice { return camera.displayVideoZoomFactorMultiplier }
        return [.builtInTripleCamera, .builtInDualWideCamera].contains(device.deviceType) ? 0.5 : 1
    }

    func zoomFactorMultiplier(for device: any CaptureDevice) -> CGFloat { Self.multiplier(device) }

    static func displayZoomFactor(from deviceZoomFactor: CGFloat, device: any CaptureDevice) -> CGFloat {
        deviceZoomFactor * multiplier(device)
    }
}
