import AppIntents
import SwiftUI

@MainActor @Observable
final class CameraLaunch {
    static let shared = CameraLaunch()
    var presented = false
}

struct HikingCameraIntent: CameraCaptureIntent {
    static let title: LocalizedStringResource = "打开徒步相机"
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        CameraLaunch.shared.presented = true
        return .result()
    }
}
