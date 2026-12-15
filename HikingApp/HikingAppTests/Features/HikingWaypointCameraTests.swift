import UIKit
import XCTest
@testable import HikingApp

nonisolated final class HikingWaypointCameraTests: XCTestCase {
    @MainActor func testPhotoOnlyCaptureBypassesEditorAndClearsQueueBetweenShots() throws {
        let manager = HikingWaypointCamera.makeManager()
        var received: [UIImage] = []
        let camera = HikingWaypointCamera(busy: false, beginCapture: { true },
                                          onPhoto: { received.append($0) },
                                          onFailure: { XCTFail($0) })
            .configuredCamera(manager)
        XCTAssertEqual(manager.attributes.outputType, .photo)
        XCTAssertFalse(manager.attributes.isAudioSourceAvailable)
        XCTAssertFalse(manager.attributes.isGridVisible)
        XCTAssertNil(camera.config.capturedMediaScreen)

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 12))
        for color in [UIColor.red, UIColor.blue] {
            let image = renderer.image { context in
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 8, height: 12))
            }
            manager.presentCapturedMedia(try XCTUnwrap(CustomCameraMedia(data: image)))
            XCTAssertEqual(manager.attributes.multiCaptureStore.count, 1)
            camera.config.imageCapturedAction(image, .init(customCameraView: camera))
            XCTAssertTrue(received.last === image)
            XCTAssertNil(manager.attributes.capturedMedia)
            XCTAssertTrue(manager.attributes.multiCaptureStore.isEmpty)
        }
        XCTAssertEqual(received.count, 2)
    }
}
