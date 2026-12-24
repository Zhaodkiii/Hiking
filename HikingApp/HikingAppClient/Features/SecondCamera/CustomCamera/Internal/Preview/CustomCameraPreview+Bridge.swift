//
//  CameraView+Bridge.swift of MijickCamera
//
//  Created by Tomasz Kurylik. Sending ❤️ from Kraków!
//    - Mail: tomasz.kurylik@mijick.com
//    - GitHub: https://github.com/FulcrumOne
//    - Medium: https://medium.com/@mijick
//
//  Copyright ©2024 Mijick. All rights reserved.




import AVFoundation
import MetalKit
import SwiftUI

struct CameraBridgeView: UIViewRepresentable {
    let cameraManager: CustomCameraManager
    let inputView: CameraBridgeContainerView = .init()
}
extension CameraBridgeView {
    func makeUIView(context: Context) -> some UIView {
        // Layout callbacks must only update UIKit frames — never `@Published` state.
        inputView.onLayoutSubviews = { [cameraManager] view in
            cameraManager.updatePreviewLayout(in: view)
        }
        // `initialize(in:)` binds the container and may schedule deferred `@Published` updates.
        cameraManager.initialize(in: inputView)
        cameraManager.updatePreviewLayout(in: inputView)
        setupTapGesture(context)
        setupPinchGesture(context)
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.hold))
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.expose))
        pan.maximumNumberOfTouches = 1
        inputView.addGestureRecognizer(hold)
        inputView.addGestureRecognizer(pan)
        return inputView
    }
    func updateUIView(_ uiView: UIViewType, context: Context) {
        // UIKit layout only — must not mutate `@Published` attributes here.
        cameraManager.updatePreviewLayout(in: uiView)
    }
    func makeCoordinator() -> Coordinator { .init(self) }
}
private extension CameraBridgeView {
    func setupTapGesture(_ context: Context) {
        let tapRecognizer = UITapGestureRecognizer(target: context.coordinator, action: #selector(context.coordinator.onTapGesture))
        inputView.addGestureRecognizer(tapRecognizer)
    }
    func setupPinchGesture(_ context: Context) {
        let pinchRecognizer = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(context.coordinator.onPinchGesture))
        inputView.addGestureRecognizer(pinchRecognizer)
    }
}

// MARK: Equatable
extension CameraBridgeView: Equatable {
    nonisolated static func ==(lhs: Self, rhs: Self) -> Bool { true }
}

final class CameraBridgeContainerView: UIView {
    var onLayoutSubviews: ((UIView) -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayoutSubviews?(self)
    }
}


// MARK: - GESTURES
extension CameraBridgeView { class Coordinator: NSObject { init(_ parent: CameraBridgeView) { self.parent = parent }
    let parent: CameraBridgeView
    var initialBias: Float = 0
    var initialZoom: CGFloat = 1

    @MainActor @objc func hold(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began { parent.cameraManager.lockFocus(at: gesture.location(in: parent.inputView)) }
    }

    @MainActor @objc func expose(_ gesture: UIPanGestureRecognizer) {
        let manager = parent.cameraManager
        if gesture.state == .began {
            initialBias = manager.activeCamera?.exposureTargetBias ?? 0
            if manager.tools.focus == nil { manager.tools.focus = gesture.location(in: parent.inputView) }
        }
        let delta = Float(gesture.translation(in: parent.inputView).y / 65)
        try? manager.setExposureTargetBias(initialBias - delta)
    }
}}

// MARK: On Tap
extension CameraBridgeView.Coordinator {
    @MainActor @objc func onTapGesture(_ tap: UITapGestureRecognizer) {
        do {
            let touchPoint = tap.location(in: parent.inputView)
            try parent.cameraManager.setCameraFocus(at: touchPoint)
        } catch {}
    }
}

// MARK: On Pinch
extension CameraBridgeView.Coordinator {
    @MainActor @objc func onPinchGesture(_ pinch: UIPinchGestureRecognizer) {
        if pinch.state == .began { initialZoom = parent.cameraManager.attributes.zoomFactor }
        if pinch.state == .changed {
        do {
            let desiredZoomFactor = initialZoom * pinch.scale
            try parent.cameraManager.setCameraZoomFactor(desiredZoomFactor)
            SparkLogger.log(
                level: .debug,
                module: .camera,
                message: "SecondCamera pinch zoom=\(parent.cameraManager.attributes.zoomFactor)"
            )
        } catch {}
    }}
}
