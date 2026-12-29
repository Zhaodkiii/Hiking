import SwiftUI
import CoreLocation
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

extension HikingWaypointCameraTests {
    private struct SheetFixture: View {
        let point: HikingWaypoint
        let points: [HikingWaypoint]
        @State var height: CGFloat = 0
        var body: some View {
            Color.mint.opacity(0.18).ignoresSafeArea().sheet(isPresented: .constant(true)) {
                WaypointSheetContent(point: point, points: points, selection: .constant(point.id),
                                     sheetHeight: $height, edit: {}, delete: {})
            }
        }
    }

    @MainActor func testWaypointSummaries() {
        let point = HikingWaypoint(id: "1", coordinate: .init(latitude: 31, longitude: 117),
                                   title: "溪谷路口", note: "积水、危险\n请绕行", createdAt: .now,
                                   photoURL: nil, symbol: "water.waves")
        XCTAssertEqual(WaypointSummary(point).tags.map(\.emoji), ["💧", "⚠️"])
        XCTAssertEqual(WaypointSummary(point).note, "请绕行")
        var other = point
        other.title = "积水、障碍物"
        other.note = "危险、夜间请勿通行"
        XCTAssertEqual(WaypointSummary(other).tags.map(\.name), ["积水", "障碍物"])
        XCTAssertEqual(WaypointSummary(other).note, other.note)
        other.title = "河岸"
        XCTAssertTrue(WaypointSummary(other).tags.isEmpty)
        XCTAssertEqual(WaypointSummary(other).note, other.note)
        let others = [31.0001, 31.01].map {
            HikingWaypoint(id: String($0), coordinate: .init(latitude: $0, longitude: 117),
                           title: "营地", note: "", createdAt: .now, photoURL: nil, symbol: "tent.fill")
        }
        XCTAssertEqual(WaypointSummary.nearby(point, in: [point] + others).map(\.id), ["1", others[0].id])
    }

    @MainActor func testWaypointSheetLayouts() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = try ["HikingHomeHero", "TrailMeadow", "LoginDawn"].map { name in
            let image = try XCTUnwrap(UIImage(named: name))
            let file = directory.appendingPathComponent(name + ".jpg")
            try XCTUnwrap(image.jpegData(compressionQuality: 0.85)).write(to: file)
            return file
        }
        let coordinate = CLLocationCoordinate2D(latitude: 31.72195, longitude: 117.2846)
        func marker(_ title: String, _ symbol: String, _ note: String = "", photos: Int = 0) -> HikingWaypoint {
            HikingWaypoint(id: title, coordinate: coordinate, title: title, note: note, createdAt: .now,
                           photoURL: photos == 0 ? nil : files[0],
                           additionalPhotoURLs: (1..<max(1, photos)).map { files[$0 % files.count] },
                           symbol: symbol, distanceMeters: 2400, altitudeMeters: 586)
        }
        let hazard = marker("危险", "exclamationmark.triangle", "前方碎石较多，靠右通行。")
        let single = marker("山脊日落", "camera.fill", photos: 1)
        let pair = marker("溪边", "water.waves", photos: 2)
        let group = marker("溪谷路口", "water.waves", "积水、障碍物、危险\n水位上涨，可从右侧绕行。", photos: 6)
        var heights: [CGFloat] = []
        for point in [hazard, single, pair, group] {
            let window = UIWindow(windowScene: scene)
            defer { window.rootViewController?.dismiss(animated: false); window.isHidden = true }
            let points = point.id == group.id ? [group, marker("营地", "tent.fill"), marker("风景", "mountain.2.fill")] : [point]
            let host = UIHostingController(rootView: SheetFixture(point: point, points: points))
            window.rootViewController = host
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(960))
            let screenshot = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let attachment = XCTAttachment(image: screenshot)
            attachment.name = "Waypoint-\(point.photoURLs.count)"
            attachment.lifetime = .keepAlways
            add(attachment)
            heights.append(try XCTUnwrap(host.presentedViewController).view.bounds.height)
        }
        XCTAssertLessThan(heights[0], heights[1])
        XCTAssertLessThan(heights[1], heights[3])
    }
}
