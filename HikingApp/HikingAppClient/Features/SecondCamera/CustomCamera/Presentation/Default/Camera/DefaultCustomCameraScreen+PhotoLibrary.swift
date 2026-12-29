import PhotosUI
import SwiftUI

extension DefaultCustomCameraScreen {
    func handlePickedMedia(_ mediaItems: [SecondCameraPickedMedia]) {
        guard !mediaItems.isEmpty else {
            handlePhotoPickerFailure(SecondCameraPhotoLibraryError.mediaBuildFailed)
            return
        }

        SparkLogger.log(
            level: .info,
            module: .camera,
            message: "SecondCamera photo library entering preview count=\(mediaItems.count) remainingCapacity=\(cameraManager.attributes.multiCaptureStore.remainingCapacity)"
        )

        cameraManager.presentPickedMedia(mediaItems)
    }

    func handlePhotoPickerCancel() {
        SparkLogger.log(
            level: .info,
            module: .camera,
            message: "SecondCamera photo library picker cancelled"
        )
    }

    func handlePhotoPickerFailure(_ error: Error) {
        feedback.error(error.localizedDescription, title: L10n.ui("相册选择失败"), source: "camera.picker")
        SparkLogger.log(
            level: .error,
            module: .camera,
            message: "SecondCamera photo library picker failed error=\(error.localizedDescription)"
        )
    }
}
