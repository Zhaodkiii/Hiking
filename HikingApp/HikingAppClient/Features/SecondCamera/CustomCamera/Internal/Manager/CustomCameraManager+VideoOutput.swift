//
//  CustomCameraManager+VideoOutput.swift of MijickCamera
//
//  Created by Tomasz Kurylik. Sending ❤️ from Kraków!
//    - Mail: tomasz.kurylik@mijick.com
//    - GitHub: https://github.com/FulcrumOne
//    - Medium: https://medium.com/@mijick
//
//  Copyright ©2024 Mijick. All rights reserved.



import AVFoundation
import Combine
import MetalKit
import SwiftUI

@preconcurrency import AVKit

@MainActor class CustomCameraManagerVideoOutput: NSObject {
    private(set) var parent: CustomCameraManager!
    private(set) var output: AVCaptureMovieFileOutput = .init()
    private(set) var timer: CustomCameraTimer = .init(.camera)
    private(set) var recordingTime: CustomCameraTime = .zero
    private var recordingMode: CaptureMode = .movie
}

// MARK: Setup
extension CustomCameraManagerVideoOutput {
    func setup(parent: CustomCameraManager) throws(CustomCameraError) {
        self.parent = parent
        try parent.captureSession.add(output: output)
    }
}

// MARK: Reset
extension CustomCameraManagerVideoOutput {
    func reset() {
        timer.reset()
    }
}


// MARK: - CAPTURE VIDEO



// MARK: Toggle
extension CustomCameraManagerVideoOutput {
    func toggleRecording() { switch output.isRecording {
        case true: stopRecording()
        case false: startRecording()
    }}
}

// MARK: Start Recording
private extension CustomCameraManagerVideoOutput {
    func startRecording() {
        guard let url = prepareUrlForVideoRecording() else {
            parent.tools.message = L10n.ui("无法创建视频文件，请检查存储空间")
            return
        }

        configureOutput()
        guard output.connection(with: .video)?.isActive == true else { return }
        recordingMode = parent.tools.mode
        output.startRecording(to: url, recordingDelegate: self)
        startRecordingTimer()
        parent.objectWillChange.send()
    }
}
private extension CustomCameraManagerVideoOutput {
    func prepareUrlForVideoRecording() -> URL? {
        FileManager.prepareURLForVideoOutput()
    }
    func configureOutput() {
        guard let connection = output.connection(with: .video), connection.isVideoMirroringSupported else { return }

        connection.isVideoMirrored = parent.attributes.mirrorOutput ? parent.attributes.cameraPosition != .front : parent.attributes.cameraPosition == .front
        connection.videoOrientation = parent.attributes.deviceOrientation
    }
    func startRecordingTimer() { try? timer
        .publish(every: 1) { [self] in
            recordingTime = $0
            parent.objectWillChange.send()
        }
        .start()
    }
}

// MARK: Stop Recording
private extension CustomCameraManagerVideoOutput {
    func stopRecording() {
        parent.tools.finishing = true
        output.stopRecording()
        timer.reset()
    }
}
extension CustomCameraManagerVideoOutput: @preconcurrency AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo url: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        timer.reset()
        guard let parent, parent.videoOutput === self, parent.attributes.sessionState != .idle else { return }
        parent.tools.finishing = true
        Task {
            defer { parent.tools.finishing = false }
            do {
                if let error, (error as NSError).userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool != true { throw error }
                let prepared = try await prepareVideo(outputFileURL: url, cameraFilters: parent.attributes.cameraFilters)
                let result = try await retime(prepared)
                guard parent.videoOutput === self, parent.attributes.sessionState != .idle,
                      let media = CustomCameraMedia(data: result) else { return }
                parent.presentCapturedMedia(media)
            } catch {
                parent.tools.message = error.localizedDescription
            }
        }
    }

    private func retime(_ url: URL) async throws -> URL {
        guard recordingMode == .slow || recordingMode == .lapse else { return url }
        let source = AVURLAsset(url: url)
        let composition = AVMutableComposition()
        guard let track = try await source.loadTracks(withMediaType: .video).first,
              let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let destination = FileManager.prepareURLForVideoOutput() else { throw CustomCameraError.cannotSetupOutput }
        let range = try await track.load(.timeRange)
        try video.insertTimeRange(range, of: track, at: .zero)
        video.preferredTransform = try await track.load(.preferredTransform)
        let scale = recordingMode == .slow ? 4.0 : 0.1
        video.scaleTimeRange(CMTimeRange(start: .zero, duration: range.duration),
                             toDuration: CMTimeMultiplyByFloat64(range.duration, multiplier: scale))
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality)
        else { throw CustomCameraError.cannotSetupOutput }
        let render = AVMutableVideoComposition(propertiesOf: composition)
        render.frameDuration = CMTime(value: 1, timescale: 30)
        exporter.videoComposition = render
        try await exporter.export(to: destination, as: .mov)
        try? FileManager.default.removeItem(at: url)
        return destination
    }
}
private extension CustomCameraManagerVideoOutput {
    func prepareVideo(outputFileURL: URL, cameraFilters: [CIFilter]) async throws -> URL {
        if cameraFilters.isEmpty { return outputFileURL }

        let asset = AVAsset(url: outputFileURL)
        let videoComposition = try await AVVideoComposition.applyFilters(to: asset) { self.applyFiltersToVideo($0, cameraFilters) }
        let fileUrl = FileManager.prepareURLForVideoOutput()
        let exportSession = prepareAssetExportSession(asset, fileUrl, videoComposition)

        try await exportVideo(exportSession, fileUrl)
        return fileUrl ?? outputFileURL
    }
}
private extension CustomCameraManagerVideoOutput {
    nonisolated func applyFiltersToVideo(_ request: AVAsynchronousCIImageFilteringRequest, _ filters: [CIFilter]) {
        let videoFrame = prepareVideoFrame(request, filters)
        request.finish(with: videoFrame, context: nil)
    }
    nonisolated func exportVideo(_ exportSession: AVAssetExportSession?, _ fileUrl: URL?) async throws { if let fileUrl {
        if #available(iOS 18, *) { try await exportSession?.export(to: fileUrl, as: .mov) }
        else { await exportSession?.export() }
    }}
}
private extension CustomCameraManagerVideoOutput {
    nonisolated func prepareVideoFrame(_ request: AVAsynchronousCIImageFilteringRequest, _ filters: [CIFilter]) -> CIImage { request
        .sourceImage
        .clampedToExtent()
        .applyingFilters(filters)
    }
    nonisolated func prepareAssetExportSession(_ asset: AVAsset, _ fileUrl: URL?, _ composition: AVVideoComposition?) -> AVAssetExportSession? {
        let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality)
        export?.outputFileType = .mov
        export?.outputURL = fileUrl
        export?.videoComposition = composition
        return export
    }
}


// MARK: - HELPERS
fileprivate extension CustomCameraTimerID {
    static let camera: CustomCameraTimerID = .init(rawValue: "mijick-camera")
}
