import Photos
import UIKit

enum CameraMediaSaver {
    /// One Photos transaction keeps retries from duplicating successful parts of a batch.
    static func saveBatch(_ items: [CustomCameraMedia]) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw CameraMediaSaverError.photoLibraryDenied }
        try await PHPhotoLibrary.shared().performChanges {
            for item in items {
                if let original = item.original, let data = original.data {
                    let asset = PHAssetCreationRequest.forAsset()
                    asset.location = original.location
                    asset.addResource(with: original.deferred ? .photoProxy : .photo, data: data, options: nil)
                    if let raw = original.raw { asset.addResource(with: .alternatePhoto, data: raw, options: nil) }
                    if let motion = original.motion { asset.addResource(with: .pairedVideo, data: motion, options: nil) }
                    if !item.saveRenderedCopy { continue }
                }
                if let image = item.image {
                    let asset = PHAssetChangeRequest.creationRequestForAsset(from: image)
                    asset.location = item.original?.location
                } else if let video = item.video {
                    PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: video, options: nil)
                }
            }
        }
    }

    static func saveImage(_ image: UIImage, completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        saveMedia(completion: completion) {
            _ = PHAssetChangeRequest.creationRequestForAsset(from: image)
        }
    }

    static func saveVideo(_ url: URL, completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            DispatchQueue.main.async {
                completion(.failure(CameraMediaSaverError.missingVideoFile))
            }
            return
        }

        saveMedia(completion: completion) {
            _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }

    private static func saveMedia(
        completion: @escaping @Sendable (Result<Void, Error>) -> Void,
        performChange: @escaping @Sendable () -> Void
    ) {
        requestAddOnlyAuthorization { authorizationResult in
            switch authorizationResult {
            case .failure(let error):
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            case .success:
                PHPhotoLibrary.shared().performChanges(performChange) { success, error in
                    DispatchQueue.main.async {
                        if let error {
                            print("SecondCamera save failed: \(error.localizedDescription)")
                            completion(.failure(error))
                        } else if success {
                            completion(.success(()))
                        } else {
                            completion(.failure(CameraMediaSaverError.saveFailed))
                        }
                    }
                }
            }
        }
    }

    private static func requestAddOnlyAuthorization(
        completion: @escaping @Sendable (Result<Void, Error>) -> Void
    ) {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        switch status {
        case .authorized, .limited:
            completion(.success(()))
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { newStatus in
                switch newStatus {
                case .authorized, .limited:
                    completion(.success(()))
                default:
                    completion(.failure(CameraMediaSaverError.photoLibraryDenied))
                }
            }
        default:
            completion(.failure(CameraMediaSaverError.photoLibraryDenied))
        }
    }
}

enum CameraMediaSaverError: LocalizedError, Sendable {
    case photoLibraryDenied
    case missingVideoFile
    case saveFailed

    var errorDescription: String? {
        switch self {
        case .photoLibraryDenied:
            return "Photo library add permission was denied."
        case .missingVideoFile:
            return "Captured video file is missing."
        case .saveFailed:
            return "Saving media to the photo library failed."
        }
    }
}
