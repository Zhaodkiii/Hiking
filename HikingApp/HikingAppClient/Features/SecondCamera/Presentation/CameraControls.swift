import SwiftUI
import AVFoundation
import AVKit

struct CameraIndicators: View {
    @ObservedObject var manager: CustomCameraManager

    var body: some View {
        GeometryReader { area in
            ZStack {
                if let angle = manager.tools.roll, abs(angle) < 15 {
                    Capsule().fill(.white.opacity(0.7)).frame(width: 78, height: 1)
                    Capsule().fill(abs(angle) < 1 ? Color.yellow : .white)
                        .frame(width: 44, height: 2).rotationEffect(.degrees(angle))
                }
                if let point = manager.tools.focus {
                    Image(systemName: "sun.max.fill")
                        .foregroundStyle(.yellow)
                        .offset(y: -CGFloat(manager.attributes.cameraExposure.targetBias) * 9)
                        .position(x: max(25, min(area.size.width - 25, point.x + 55)), y: point.y)
                }
                VStack(spacing: 6) {
                    if manager.tools.locked { Text(L10n.ui("AE/AF 已锁定")) }
                    if manager.tools.macro { Label(L10n.ui("微距"), systemImage: "camera.macro") }
                    if manager.tools.burstCount > 0 { Text(L10n.ui("连拍 {1}", "\(manager.tools.burstCount)")) }
                    if let message = manager.tools.message { Text(message) }
                }
                .font(.caption.bold()).foregroundStyle(.yellow).shadow(radius: 2)
                .frame(maxHeight: .infinity, alignment: .top).padding(.top, 145)
            }.frame(width: area.size.width, height: area.size.height)
        }.allowsHitTesting(false)
    }
}

struct CameraModeBar: View {
    @ObservedObject var manager: CustomCameraManager
    @State private var manual = false

    var body: some View {
        HStack(spacing: 16) {
            Menu {
                ForEach(manager.modes, id: \.self) { mode in
                    Button(L10n.ui(mode.rawValue)) { manager.selectMode(mode) }
                }
            } label: {
                Label(L10n.ui(manager.tools.mode.rawValue), systemImage: "chevron.up.chevron.down")
            }
            if [.photo, .raw, .professional].contains(manager.tools.mode) {
                Menu {
                    Button(L10n.ui("自动")) { select(nil) }
                    ForEach(manager.tools.dimensions, id: \.width) { size in
                        if manager.tools.mode == .photo || size.megapixels != 24 {
                            Button("\(size.megapixels) MP") { select(size) }
                        }
                    }
                } label: {
                    Text(manager.tools.size.map { "\($0.megapixels) MP" } ?? L10n.ui("自动"))
                }
            }
            if let device = manager.activeCamera, device.isExposureModeSupported(.custom), !manager.tools.mode.video {
                Button { manual = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel(L10n.ui("手动参数"))
                    .sheet(isPresented: $manual) {
                        ManualCameraPanel(manager: manager, device: device)
                            .presentationDetents([.medium, .large])
                    }
            }
        }
        .font(.subheadline.weight(.semibold)).foregroundStyle(.yellow)
        .padding(.horizontal, 16).frame(height: 40).background(.black.opacity(0.55), in: Capsule())
        .disabled(manager.isBusy || !manager.attributes.isSessionReady)
    }

    private func select(_ size: CMVideoDimensions?) {
        guard !manager.isBusy else { return }
        manager.tools.size = size
        manager.configureStillOutput()
    }
}

private struct ManualCameraPanel: View {
    @ObservedObject var manager: CustomCameraManager
    let device: AVCaptureDevice
    @Environment(\.dismiss) private var dismiss
    @State private var iso: Float = 100
    @State private var shutter = -6.0
    @State private var focus: Float = 0.5
    @State private var kelvin: Float = 5000

    init(manager: CustomCameraManager, device: AVCaptureDevice) {
        self.manager = manager
        self.device = device
        _iso = State(initialValue: device.iso)
        _shutter = State(initialValue: log2(max(device.minExposureDuration.seconds, device.exposureDuration.seconds)))
        _focus = State(initialValue: device.lensPosition)
        let white = device.temperatureAndTintValues(for: device.deviceWhiteBalanceGains)
        _kelvin = State(initialValue: min(9000, max(2500, white.temperature)))
    }

    var body: some View {
        NavigationStack {
            Form {
                let format = device.activeFormat
                Text("ISO \(Int(iso))")
                Slider(value: $iso, in: format.minISO...format.maxISO)
                    .onChange(of: iso) { updateExposure() }
                Text(L10n.ui("快门 {1} s", "\(String(format: "%.5g", exp2(shutter)))"))
                Slider(value: $shutter, in: log2(format.minExposureDuration.seconds)...log2(format.maxExposureDuration.seconds))
                    .onChange(of: shutter) { updateExposure() }
                if device.isLockingFocusWithCustomLensPositionSupported {
                    Text(L10n.ui("对焦位置 {1}%", "\(Int(focus * 100))"))
                    Slider(value: $focus, in: 0...1).onChange(of: focus) {
                        configure { device.setFocusModeLocked(lensPosition: focus, completionHandler: nil) }
                    }
                }
                if device.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
                    Text(L10n.ui("色温 {1} K", "\(Int(kelvin))"))
                    Slider(value: $kelvin, in: 2500...9000).onChange(of: kelvin) {
                        var gains = device.deviceWhiteBalanceGains(for: .init(temperature: kelvin, tint: 0))
                        let maximum = device.maxWhiteBalanceGain
                        func clamp(_ value: Float) -> Float { min(maximum, max(1, value)) }
                        gains.redGain = clamp(gains.redGain)
                        gains.greenGain = clamp(gains.greenGain)
                        gains.blueGain = clamp(gains.blueGain)
                        configure { device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil) }
                    }
                }
                Button(L10n.ui("恢复自动")) {
                    configure {
                        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
                        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
                        if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { device.whiteBalanceMode = .continuousAutoWhiteBalance }
                    }
                    manager.tools.locked = false
                    dismiss()
                }
            }.navigationTitle(L10n.ui("手动参数")).navigationBarTitleDisplayMode(.inline)
                .toolbar { Button(L10n.ui("完成")) { dismiss() } }
        }
    }

    private func configure(_ change: () -> Void) {
        guard manager.activeCamera === device, (try? device.lockForConfiguration()) != nil else { return }
        defer { device.unlockForConfiguration() }
        change()
    }

    private func updateExposure() {
        configure {
            let duration = CMTime(seconds: exp2(shutter), preferredTimescale: 1_000_000_000)
            device.setExposureModeCustom(duration: min(device.maxExposureDuration, max(device.minExposureDuration, duration)),
                                         iso: min(device.maxISO, max(device.minISO, iso)), completionHandler: nil)
        }
    }
}
