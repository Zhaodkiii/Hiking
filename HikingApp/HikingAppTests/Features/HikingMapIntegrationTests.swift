import CoreLocation
import MapKit
import SwiftUI
import SQLite3
import UIKit
import XCTest
@testable import HikingApp

nonisolated final class HikingMapIntegrationTests: XCTestCase {
    // Simulate only the permission-dependent MapKit location service. Exercise the real
    // SwiftUI view, delegate and annotation without changing system location permission.
    @MainActor private final class TrackingMap: TrailMapCanvas {
        var frameSizes: [CGSize] = []
        override var frame: CGRect {
            willSet { if newValue.size != bounds.size { frameSizes.append(newValue.size) } }
        }
        var requests: [(MKUserTrackingMode, Bool)] = []
        private var tracking = MKUserTrackingMode.none
        private var visible = false
        override var showsUserLocation: Bool {
            get { visible }
            set { visible = newValue }
        }
        override var userTrackingMode: MKUserTrackingMode {
            get { tracking }
            set { report(newValue) }
        }
        override func setUserTrackingMode(_ mode: MKUserTrackingMode, animated: Bool) {
            requests.append((mode, animated))
            report(mode)
        }
        func report(_ mode: MKUserTrackingMode) {
            tracking = mode
            delegate?.mapView?(self, didChange: mode, animated: true)
        }
    }

    #if targetEnvironment(simulator)
    // Run on a simulator pre-authorized for Hiking with simctl location set 32.39,119.374.
    @MainActor func testNativeMapKitWithSimulatedYangzhouFix() async throws {
        let manager = CLLocationManager()
        try XCTSkipUnless(HikingMapTracking.allowed(manager.authorizationStatus),
                          "Requires a pre-authorized simulator with a Yangzhou fixture")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let raw = CLLocation(latitude: 32.39, longitude: 119.374)
        let canvas = TrailMapCanvas()
        var following = false
        let points = (0..<4).map { index in
            HikingWaypoint(id: String(index), coordinate: raw.coordinate, title: "标记", note: "",
                           createdAt: Date(timeIntervalSince1970: Double(index)), photoURL: nil, symbol: "leaf")
        }
        let surface = HikingMapSurface(isActive: true, isPaused: false, bottomInset: 220, location: raw,
                                      segments: [[raw.coordinate, .init(latitude: 32.391, longitude: 119.374)]],
                                      reference: [], waypoints: points, authorization: manager.authorizationStatus,
                                      makeCanvas: { canvas }, heading: 90, onHeadingFollow: { following = $0 },
                                      onRequestLocation: {}, onClose: {})
        let host = UIHostingController(rootView: surface)
        window.rootViewController = host
        window.isHidden = false
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(100))
            if canvas.userLocation.location != nil && canvas.camera.centerCoordinateDistance < 10_000 { break }
        }
        let native = try XCTUnwrap(canvas.userLocation.location)
        try XCTSkipUnless(native.distance(from: raw) < 1000, "Set the simulator location to the Yangzhou fixture")
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(canvas.userTrackingMode, .follow)
        XCTAssertTrue(following)
        let pin = try XCTUnwrap(canvas.view(for: canvas.userLocation))
        let line = try XCTUnwrap(canvas.overlays.compactMap { $0 as? MKPolyline }.first)
        let track = canvas.convert(line.points()[0].coordinate, toPointTo: canvas)
        let marker = pin.convert(CGPoint(x: pin.bounds.midX, y: pin.bounds.midY), to: canvas)
        XCTAssertLessThan(hypot(track.x - marker.x, track.y - marker.y), 6)
        XCTAssertTrue(canvas.bounds.contains(marker))
        let nearby = try XCTUnwrap(canvas.annotations.first { ($0.title ?? nil) == (L10n.usesChinese ? "附近 4 个沿途标记" : "Nearby markers: 4") })
        let badge = try XCTUnwrap(canvas.view(for: nearby) as? MKMarkerAnnotationView)
        XCTAssertEqual(badge.glyphText, "4")
        XCTAssertFalse(badge.isHidden)
        XCTAssertGreaterThan(badge.alpha, 0.5)
        XCTAssertEqual(badge.centerOffset, MKMarkerAnnotationView(annotation: nearby, reuseIdentifier: nil).centerOffset)
        canvas.setUserTrackingMode(.none, animated: false)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(following)
        XCTAssertEqual(canvas.userTrackingMode, .none)
    }
    #endif

    @MainActor func testRecordingCanvasIgnoresKeyboardAndTransientPixelChanges() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let canvas = TrackingMap()
        let host = FullScreenMapHost(map: canvas, surface: "test")
        window.addSubview(host)
        let full = window.bounds.size
        for delta: CGFloat in [0, 1.0 / 3, 2.0 / 3, -320, -1.0 / 3, 0] {
            host.frame = CGRect(x: 0, y: 0, width: full.width, height: full.height + delta)
            host.layoutIfNeeded()
            XCTAssertEqual(canvas.bounds.size, full)
        }
        XCTAssertEqual(canvas.frameSizes, [full], "mask=\(canvas.autoresizingMask.rawValue)")
    }

    @MainActor func testLiveAndTeamMapsKeepDrawableSizeWhenParentShrinksToKeyboard() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        func findMap(in view: UIView) -> MKMapView? {
            if let map = view as? MKMapView { return map }
            for child in view.subviews {
                if let map = findMap(in: child) { return map }
            }
            return nil
        }
        func check<Content: View>(_ content: Content) throws {
            let controller = UIHostingController(rootView: content)
            parent.addChild(controller)
            controller.view.frame = window.bounds
            parent.view.addSubview(controller.view)
            controller.didMove(toParent: parent)
            defer {
                controller.willMove(toParent: nil)
                controller.view.removeFromSuperview()
                controller.removeFromParent()
            }
            controller.view.layoutIfNeeded()
            let map = try XCTUnwrap(findMap(in: controller.view))
            for height in [544, 544.33, window.bounds.height] {
                controller.view.frame.size.height = height
                controller.view.layoutIfNeeded()
                XCTAssertTrue(map === findMap(in: controller.view))
                XCTAssertEqual(map.bounds.size, window.bounds.size)
            }
        }
        try check(HikingLiveMapSurface(layer: LiveAvatarLayer(), people: [],
            destination: nil, routes: [], places: [], now: .now, selectedID: .constant(nil),
            showTracks: false, mode: .standard, location: nil, recenter: 0, reduceMotion: true, home: .channel("fixture")))
        try check(HikingLiveMapSurface(layer: LiveAvatarLayer(), people: [],
            destination: nil, routes: [], places: [], now: .now, selectedID: .constant(nil),
            showTracks: true, mode: .standard, location: nil, recenter: 0, reduceMotion: true, home: .channel("team")))
    }

    @MainActor func testRecordingSheetsOnlyReframeMap() {
        var surface = HikingMapSurface(isActive: true, isPaused: false, bottomInset: 112,
                                       location: nil, segments: [], reference: [],
                                       authorization: .authorizedWhenInUse, onRequestLocation: {}, onClose: {})
        let original = surface.controlsInset
        XCTAssertEqual(original, 112)
        for inset: CGFloat in [HikingWaypointComposer.markerHeight, 440, RecordingRoutePicker.previewHeight] {
            surface.viewportInset = inset
            XCTAssertEqual(surface.controlsInset, original)
        }
    }

    @MainActor func testRecordingPhotoOpensOnceWithoutCallout() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let canvas = TrackingMap()
        let point = HikingWaypoint(id: "photo", coordinate: .init(latitude: 31, longitude: 117),
                                   title: "照片", note: "", createdAt: .now,
                                   photoURL: URL(fileURLWithPath: "/tmp/waypoint.jpg"), symbol: "camera.fill")
        var opened: [String] = []
        let surface = HikingMapSurface(isActive: true, isPaused: false, bottomInset: 120, location: nil,
                                       segments: [], reference: [], waypoints: [point],
                                       onWaypointSelect: { opened.append($0.id) },
                                       authorization: .authorizedWhenInUse, makeCanvas: { canvas },
                                       onRequestLocation: {}, onClose: {})
        window.rootViewController = UIHostingController(rootView: surface)
        window.isHidden = false
        try await Task.sleep(for: .milliseconds(350))
        let delegate = try XCTUnwrap(canvas.delegate)
        let pin = HikingWaypointAnnotation(point)
        let thumbnail = try XCTUnwrap(delegate.mapView?(canvas, viewFor: pin))
        XCTAssertFalse(thumbnail.canShowCallout)
        XCTAssertNil(thumbnail.rightCalloutAccessoryView)
        delegate.mapView?(canvas, didSelect: thumbnail)
        XCTAssertEqual(opened, [point.id])
        let highlighted = try XCTUnwrap(delegate.mapView?(canvas, viewFor: HikingWaypointHighlight(savedPoint: point)))
        delegate.mapView?(canvas, didSelect: highlighted)
        XCTAssertEqual(opened, [point.id])
        XCTAssertTrue(pin.view(in: canvas).canShowCallout)
    }

    @MainActor func testPhotoSelectionMovesOneHighlightAndRestoresTracking() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let canvas = TrackingMap()
        let points = [1.0, 1.01].map { longitude in
            HikingWaypoint(id: String(longitude), coordinate: .init(latitude: 1, longitude: longitude),
                           title: "障碍物", note: "", createdAt: .now,
                           photoURL: longitude == 1 ? nil : URL(fileURLWithPath: "/tmp/test-waypoint.jpg"), symbol: "road.lanes")
        }
        var surface = HikingMapSurface(isActive: true, isPaused: false, bottomInset: 300, location: nil,
                                       segments: [], reference: [], waypoints: points,
                                       authorization: .authorizedWhenInUse, makeCanvas: { canvas },
                                       onRequestLocation: {}, onClose: {})
        let host = UIHostingController(rootView: surface)
        window.rootViewController = host
        window.isHidden = false
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(canvas.userTrackingMode, .follow)
        for point in points {
            surface.highlightedWaypointID = point.id
            host.rootView = surface
            try await Task.sleep(for: .milliseconds(250))
            let pins = canvas.annotations.compactMap { $0 as? HikingWaypointHighlight }
            XCTAssertEqual(pins.count, 1)
            let pin = try XCTUnwrap(pins.first)
            XCTAssertEqual(pin.coordinate.longitude, point.coordinate.longitude, accuracy: 0.000001)
            XCTAssertTrue(canvas.selectedAnnotations.contains { $0 === pin })
            let view = try XCTUnwrap(canvas.delegate?.mapView?(canvas, viewFor: pin))
            if point.photoURL == nil {
                let marker = try XCTUnwrap(view as? MKMarkerAnnotationView)
                XCTAssertEqual(marker.markerTintColor, UIColor.systemOrange)
                let normal = try XCTUnwrap(HikingWaypointAnnotation(point).view(in: canvas) as? MKMarkerAnnotationView)
                XCTAssertNotNil(marker.glyphImage)
                XCTAssertEqual(marker.glyphImage, normal.glyphImage)
            } else {
                XCTAssertTrue(view is WaypointPhotoPin)
                XCTAssertGreaterThan(view.bounds.width, 54)
            }
            XCTAssertEqual(canvas.userTrackingMode, .none)
        }
        surface.highlightedWaypointID = nil
        host.rootView = surface
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(canvas.annotations.contains { $0 is HikingWaypointHighlight })
        XCTAssertEqual(canvas.userTrackingMode, .follow)
    }

    @MainActor func testCompassFollowsGuidanceHeightChanges() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let canvas = TrackingMap()
        func surface(_ height: CGFloat) -> HikingMapSurface {
            HikingMapSurface(isActive: true, isPaused: false, bottomInset: 180,
                             location: nil, segments: [], reference: [], referenceID: "route",
                             routeGuidance: AnyView(Color.clear.frame(height: height)),
                             authorization: .denied, makeCanvas: { canvas },
                             onRequestLocation: {}, onClose: {})
        }
        let host = UIHostingController(rootView: surface(48))
        window.rootViewController = host
        window.isHidden = false
        func compassTop() async throws -> CGFloat {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            let compass = try XCTUnwrap(canvas.subviews.first { $0.accessibilityIdentifier == "recording.compass" })
            let constraints = canvas.constraints.filter { ($0.firstItem as? UIView) === compass && $0.isActive }
            XCTAssertTrue(constraints.contains { $0.firstAttribute == .trailing })
            XCTAssertFalse(constraints.contains { $0.firstAttribute == .leading })
            return try XCTUnwrap(constraints.first { $0.firstAttribute == .top }).constant
        }
        let initial = try await compassTop()
        XCTAssertGreaterThan(initial, 90)
        host.rootView = surface(96)
        let expanded = try await compassTop()
        XCTAssertEqual(expanded - initial, 48, accuracy: 1)
        host.rootView = surface(48)
        let collapsed = try await compassTop()
        XCTAssertEqual(collapsed, initial, accuracy: 1)
    }

    @MainActor func testFirstEntryFollowsNorthWithDirectionalBeam() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let fix = CLLocation(latitude: 32.39, longitude: 119.374)
        let canvas = TrackingMap()
        var compassActive = false
        let surface = HikingMapSurface(isActive: true, isPaused: false, bottomInset: 220,
                                      location: fix, segments: [], reference: [], authorization: .authorizedWhenInUse,
                                      makeCanvas: { canvas }, heading: 90,
                                      onHeadingFollow: { compassActive = $0 },
                                      onRequestLocation: { XCTFail("Already authorized") }, onClose: {})
        let host = UIHostingController(rootView: surface)
        window.rootViewController = host
        window.isHidden = false
        func findMap(_ view: UIView) -> MKMapView? {
            if let map = view as? MKMapView { return map }
            for child in view.subviews {
                if let map = findMap(child) { return map }
            }
            return nil
        }
        for _ in 0..<50 where !compassActive {
            try await Task.sleep(for: .milliseconds(50))
        }
        let map = try XCTUnwrap(findMap(host.view))
        XCTAssertTrue(map === canvas)
        XCTAssertEqual(canvas.requests.map { $0.0 }, [.follow])
        XCTAssertTrue(canvas.showsUserLocation)
        XCTAssertTrue(compassActive)
        let view = try XCTUnwrap(map.delegate?.mapView?(map, viewFor: map.userLocation) ?? nil)
        let beam = try XCTUnwrap(view.layer.sublayers?.compactMap { $0 as? CAGradientLayer }.first)
        XCTAssertFalse(beam.isHidden)
        XCTAssertEqual(beam.affineTransform().b, 1, accuracy: 0.01)
        canvas.report(.none)
        for _ in 0..<50 where compassActive {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(compassActive)
        var refreshed = surface
        refreshed.heading = 140
        host.rootView = refreshed
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(canvas.requests.map { $0.0 }, [.follow])
        XCTAssertEqual(canvas.userTrackingMode, .none)
    }

    @MainActor func testTrackingButtonCycleAndPermission() async throws {
        let map = TrackingMap()
        let tracking = HikingMapTracking()
        let delegate = TestDelegate()
        map.delegate = delegate
        tracking.configure(map, authorization: .denied, animated: true)
        await Task.yield()
        tracking.select(.follow, animated: true)
        XCTAssertFalse(map.showsUserLocation)
        XCTAssertEqual(map.userTrackingMode, .none)
        for status in [CLAuthorizationStatus.denied, .notDetermined, .restricted] {
            XCTAssertEqual(HikingMapTracking.symbol(for: .follow, authorization: status), "location.slash")
        }
        tracking.configure(map, authorization: .authorizedAlways, animated: true)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(tracking.mode, .follow)
        XCTAssertEqual(map.requests.last?.1, true)
        for _ in 0..<2 {
            for (expected, symbol) in [(MKUserTrackingMode.followWithHeading, "location.north.line.fill"),
                                        (.none, "location"), (.follow, "location.fill")] {
                tracking.select(tracking.mode.hikingButton.next, animated: true)
                tracking.synchronize(map)
                XCTAssertEqual(map.userTrackingMode, expected)
                XCTAssertEqual(tracking.mode.hikingButton.symbol, symbol)
                XCTAssertNotNil(UIImage(systemName: symbol))
            }
        }
        map.report(.none)
        tracking.synchronize(map)
        XCTAssertEqual(tracking.mode.hikingButton.symbol, "location")
        XCTAssertEqual(tracking.mode.hikingButton.next, .follow)
        tracking.configure(map, authorization: .denied, animated: false)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(map.showsUserLocation)
    }

    @MainActor private final class TestDelegate: NSObject, MKMapViewDelegate {}

    @MainActor func testNearbyWaypointsStaySelectableAcrossZoomAndReturnToMap() throws {
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 402, height: 850))
        let center = CLLocationCoordinate2D(latitude: 32.39, longitude: 119.374)
        let layer = HikingMapWaypoints()
        var selected: [String] = []
        layer.onCluster = { selected = $0.map(\.id) }
        layer.onSelect = { selected = [$0.id] }
        let points = (0..<4).map { index in
            HikingWaypoint(id: String(index), coordinate: center, title: "标记", note: "",
                           createdAt: Date(timeIntervalSince1970: Double(index)), photoURL: nil, symbol: "leaf")
        }
        layer.draw(points, on: map, useWGS84: true)
        for meters in [180.0, 1800, 180] {
            map.setRegion(.init(center: center, latitudinalMeters: meters, longitudinalMeters: meters), animated: false)
            layer.separateFromLocation(center, on: map)
            layer.draw(points, on: map, useWGS84: true)
            let group = try XCTUnwrap(map.annotations.first { ($0.title ?? nil) == (L10n.usesChinese ? "附近 4 个沿途标记" : "Nearby markers: 4") })
            let marker = try XCTUnwrap(layer.view(for: group, on: map) as? MKMarkerAnnotationView)
            XCTAssertEqual(marker.displayPriority, .defaultHigh)
            XCTAssertEqual(marker.clusteringIdentifier, "hiking-waypoints")
            XCTAssertEqual(marker.glyphText, "4")
            XCTAssertEqual(marker.centerOffset, MKMarkerAnnotationView(annotation: group, reuseIdentifier: nil).centerOffset)
            selected = []
            layer.selectCluster(group, on: map)
            XCTAssertEqual(selected, ["0", "1", "2", "3"])

            let extra = HikingWaypoint(id: "4", coordinate: center, title: "标记", note: "",
                                       createdAt: Date(timeIntervalSince1970: 4), photoURL: nil, symbol: "leaf")
            let extraPin = HikingWaypointAnnotation(extra, useWGS84: true)
            XCTAssertEqual(layer.view(for: extraPin, on: map)?.clusteringIdentifier, marker.clusteringIdentifier)
            let merged = MKClusterAnnotation(memberAnnotations: [group, extraPin])
            let countPin = try XCTUnwrap(layer.view(for: merged, on: map) as? MKMarkerAnnotationView)
            XCTAssertEqual(countPin.glyphText, "5")
            layer.selectCluster(merged, on: map)
            XCTAssertEqual(selected, ["0", "1", "2", "3", "4"])
        }
        layer.separateFromLocation(nil, on: map)
        XCTAssertEqual(map.annotations.compactMap { $0 as? HikingWaypointAnnotation }.count, 4)
        layer.draw([points[0]], on: map, useWGS84: true)
        layer.separateFromLocation(center, on: map)
        let single = try XCTUnwrap(map.annotations.first { ($0.title ?? nil) == "标记" })
        layer.selectCluster(single, on: map)
        XCTAssertEqual(selected, ["0"])
        layer.draw([], on: map, useWGS84: true)
        layer.separateFromLocation(nil, on: map)
        XCTAssertFalse(map.annotations.contains { ($0.title ?? nil) == "标记" })

        let photos = (0..<3).map { index in
            HikingWaypoint(id: "photo-\(index)", coordinate: center, title: "照片", note: "",
                           createdAt: Date(timeIntervalSince1970: Double(index)),
                           photoURL: URL(fileURLWithPath: "/tmp/waypoint-\(index).jpg"), symbol: "camera")
        }
        layer.draw(points + photos, on: map, useWGS84: true)
        layer.separateFromLocation(center, on: map)
        let photoPins = map.annotations.compactMap { $0 as? HikingWaypointAnnotation }
        XCTAssertEqual(Set(photoPins.map(\.waypoint.id)), Set(photos.map(\.id)))
        for pin in photoPins {
            XCTAssertEqual(layer.view(for: pin, on: map)?.clusteringIdentifier, "hiking-waypoints")
        }
        let photoGroup = MKClusterAnnotation(memberAnnotations: photoPins)
        let photoMarker = try XCTUnwrap(layer.view(for: photoGroup, on: map) as? MKMarkerAnnotationView)
        XCTAssertEqual(photoGroup.title, L10n.usesChinese ? "3 张沿途照片" : "Trail photos: 3")
        XCTAssertEqual(photoMarker.glyphText, "3")
        XCTAssertTrue(map.annotations.contains { ($0.title ?? nil) == (L10n.usesChinese ? "附近 4 个沿途标记" : "Nearby markers: 4") })
        layer.selectCluster(photoGroup, on: map)
        XCTAssertEqual(selected, photos.map(\.id))

        let nearby = try XCTUnwrap(map.annotations.first { ($0.title ?? nil) == (L10n.usesChinese ? "附近 4 个沿途标记" : "Nearby markers: 4") })
        let mixed = MKClusterAnnotation(memberAnnotations: [nearby] + photoPins)
        let thumbnail = try XCTUnwrap(layer.view(for: mixed, on: map) as? WaypointPhotoPin)
        let badge = try XCTUnwrap(thumbnail.subviews.flatMap { $0.subviews }.compactMap { $0 as? UILabel }.first)
        XCTAssertEqual(badge.text, "7")
        XCTAssertLessThan(badge.frame.midY, thumbnail.bounds.midY)
        XCTAssertGreaterThan(badge.frame.midX, thumbnail.bounds.midX)
        layer.selectCluster(mixed, on: map)
        XCTAssertEqual(selected, ["0", "photo-0", "1", "photo-1", "2", "photo-2", "3"])
    }

    @MainActor func testResumeDoesNotRequestTwoTrackingAnimations() async throws {
        let map = TrackingMap()
        let delegate = TestDelegate()
        map.delegate = delegate
        let tracking = HikingMapTracking()
        tracking.configure(map, authorization: .authorizedWhenInUse, animated: true, paused: true)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(map.requests.map { $0.0 }, [.follow])
        tracking.configure(map, authorization: .authorizedWhenInUse, animated: true, paused: false)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(map.requests.map { $0.0 }, [.follow])
        tracking.configure(map, authorization: .authorizedWhenInUse, animated: true, paused: true, preview: true)
        try await Task.sleep(for: .milliseconds(100))
        tracking.configure(map, authorization: .authorizedWhenInUse, animated: true, paused: false)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(map.showsUserLocation)
        XCTAssertEqual(map.requests.map { $0.0 }, [.follow, .none])
    }

    @MainActor func testNativeAnnotationAndTrackDatumCompatibility() {
        let raw = CLLocationCoordinate2D(latitude: 32.39, longitude: 119.374)
        let projected = HikingCoordinates.mapPoint(raw)
        for native in [raw, projected] {
            for offline in [true, false] {
                let marker = HikingMapTracking.markerCoordinate(raw: raw, native: native, offline: offline)
                let track = offline ? raw : projected
                XCTAssertEqual(marker.latitude, track.latitude, accuracy: 1e-9)
                XCTAssertEqual(marker.longitude, track.longitude, accuracy: 1e-9)
            }
        }
        let tokyo = CLLocationCoordinate2D(latitude: 35.68, longitude: 139.76)
        XCTAssertEqual(HikingMapTracking.markerCoordinate(raw: tokyo, native: tokyo, offline: false).longitude,
                       tokyo.longitude)
    }

    func testDreamHuaBoundaryAndCoordinateRoundTrip() {
        let yangzhou = CLLocationCoordinate2D(latitude: 32.39, longitude: 119.374)
        let display = HikingCoordinates.display(yangzhou)
        XCTAssertEqual(display.latitude, 32.3881059503221, accuracy: 1e-9)
        XCTAssertEqual(display.longitude, 119.379474190182, accuracy: 1e-9)
        let raw = HikingCoordinates.wgs84(display, from: .gcj02)
        XCTAssertEqual(raw.latitude, yangzhou.latitude, accuracy: 1e-8)
        XCTAssertEqual(raw.longitude, yangzhou.longitude, accuracy: 1e-8)
        XCTAssertEqual(HikingCoordinates.display(yangzhou, mapInput: .wgs84).longitude, yangzhou.longitude)
        let tokyo = CLLocationCoordinate2D(latitude: 35.68, longitude: 139.76)
        XCTAssertEqual(HikingCoordinates.mapPoint(tokyo).longitude, tokyo.longitude)
        XCTAssertEqual(HikingCoordinates.project([[yangzhou, tokyo, yangzhou]]).map(\.count), [1, 1, 1])
    }

    @MainActor func testMapCacheReplacesEditedMiddleAndDatum() throws {
        let a = CLLocationCoordinate2D(latitude: 32.39, longitude: 119.374)
        var b = a
        b.longitude += 0.01
        var cache = HikingProjectedLines()
        XCTAssertTrue(cache.update([[a, b, a]]))
        XCTAssertFalse(cache.update([[a, b, a]]))
        b.longitude += 0.02
        XCTAssertTrue(cache.update([[a, b, a]]))
        XCTAssertEqual(cache.lines[0][1].longitude, HikingCoordinates.mapPoint(b).longitude)
        XCTAssertTrue(cache.update([[a, b, a]], useWGS84: true))
        XCTAssertEqual(cache.lines[0][1].longitude, b.longitude)
        XCTAssertTrue(cache.update([]))
        XCTAssertTrue(cache.lines.isEmpty)
    }

    @MainActor func testUnknownTimeDoesNotCreateExtremeSpeed() throws {
        let start = HikingMapSample(timestamp: 1, altitude: 100)
        XCTAssertEqual(try XCTUnwrap(start.speed(to: .init(timestamp: 11, altitude: 0), meters: 20)), 7.2, accuracy: 1e-8)
        for time in [nil, 0, 1, 1.0.nextUp, 113] {
            XCTAssertNil(start.speed(to: .init(timestamp: time, altitude: nil), meters: 10))
        }
        XCTAssertEqual(HikingMapMode.speed.band(nil), -1)
        XCTAssertEqual(HikingMapMode.speed.band(7.2), 2)
    }

    @MainActor func testRasterImportAndFailedReplacementPreservePreviousFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("input.mbtiles")
        let target = directory.appendingPathComponent("basemap.mbtiles")
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let bytes = UIGraphicsImageRenderer(size: .init(width: 256, height: 256), format: format).pngData { _ in }
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(source.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE tiles(zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB)", nil, nil, nil), SQLITE_OK)
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "INSERT INTO tiles VALUES (2,0,3,?)", -1, &stmt, nil), SQLITE_OK)
        bytes.withUnsafeBytes { buffer in
            XCTAssertEqual(sqlite3_bind_blob(stmt, 1, buffer.baseAddress, Int32(buffer.count), nil), SQLITE_OK)
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
            sqlite3_finalize(stmt)
        }
        sqlite3_close(db)
        let tiles = try await HikingRasterTiles.install(from: source, destination: target)
        XCTAssertEqual(tiles.minZoom, 2)
        XCTAssertEqual(tiles.tileSize, 256)
        let overlay = try HikingRasterOverlay(tiles: tiles)
        let tile: Data? = await withCheckedContinuation { continuation in
            overlay.loadTile(at: MKTileOverlayPath(x: 0, y: 0, z: 2, contentScaleFactor: 1)) { data, _ in
                continuation.resume(returning: data)
            }
        }
        XCTAssertEqual(tile, bytes)
        let inside = CLLocationCoordinate2D(latitude: 78, longitude: -150)
        let another = CLLocationCoordinate2D(latitude: 77, longitude: -151)
        let outside = CLLocationCoordinate2D(latitude: 77, longitude: -50)
        let full = await tiles.coverage(of: [[inside, another]])
        let partial = await tiles.coverage(of: [[inside, outside]])
        let missing = await tiles.coverage(of: [[outside, outside]])
        let unknown = await tiles.coverage(of: [])
        XCTAssertEqual(full, .full)
        XCTAssertEqual(partial, .partial)
        XCTAssertEqual(missing, .missing)
        XCTAssertEqual(unknown, .unknown)
        let saved = try Data(contentsOf: target)
        try Data("invalid".utf8).write(to: source)
        do {
            _ = try await HikingRasterTiles.install(from: source, destination: target)
            XCTFail("Invalid MBTiles replaced the working archive")
        } catch {
            XCTAssertEqual(try Data(contentsOf: target), saved)
        }
    }
}

extension HikingMapIntegrationTests {
    @MainActor func testExplicitXYZAndTMSRoundTripAfterMapCacheClear() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let cache = HikingCache(root: root.appendingPathComponent("cache"))
        let key = HikingCacheKey(.tile, scope: "public", parts: ["example", "2/0/0"])
        await cache.store(Data([1]), for: key, generation: 0)
        let inside = CLLocationCoordinate2D(latitude: 78, longitude: -150)
        let outside = CLLocationCoordinate2D(latitude: 77, longitude: -50)
        let target = root.appendingPathComponent("basemap.mbtiles")
        for scheme in ["tms", "xyz"] {
            let source = root.appendingPathComponent(scheme + ".mbtiles")
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let data = UIGraphicsImageRenderer(size: .init(width: 256, height: 256), format: format).pngData { ctx in
                (scheme == "xyz" ? UIColor.green : UIColor.blue).setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
            }
            var db: OpaquePointer?
            XCTAssertEqual(sqlite3_open(source.path, &db), SQLITE_OK)
            let sql = """
            CREATE TABLE tiles(zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB);
            CREATE TABLE metadata(name TEXT, value TEXT);
            INSERT INTO metadata VALUES ('scheme','\(scheme)');
            """
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
            for zoom in 1...2 {
                var stmt: OpaquePointer?
                let row = scheme == "xyz" ? 0 : (1 << zoom) - 1
                XCTAssertEqual(sqlite3_prepare_v2(db, "INSERT INTO tiles VALUES (\(zoom),0,\(row),?)", -1, &stmt, nil), SQLITE_OK)
                data.withUnsafeBytes { bytes in
                    XCTAssertEqual(sqlite3_bind_blob(stmt, 1, bytes.baseAddress, Int32(bytes.count), nil), SQLITE_OK)
                    XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
                    sqlite3_finalize(stmt)
                }
            }
            sqlite3_close(db)
            _ = try await HikingRasterTiles.install(from: source, destination: target)
            try await cache.clear(.tile)
            let restored = try HikingRasterTiles.inspect(target)
            XCTAssertEqual(restored.scheme.rawValue, scheme)
            let overlay = try HikingRasterOverlay(tiles: restored)
            for zoom in 1...2 {
                let tile: Data? = await withCheckedContinuation { continuation in
                    overlay.loadTile(at: MKTileOverlayPath(x: 0, y: 0, z: zoom, contentScaleFactor: 1)) { bytes, _ in
                        continuation.resume(returning: bytes)
                    }
                }
                XCTAssertEqual(tile, data)
            }
            let coverage = await restored.coverage(of: [[inside, outside]])
            XCTAssertEqual(coverage, .partial)
        }
    }
}
