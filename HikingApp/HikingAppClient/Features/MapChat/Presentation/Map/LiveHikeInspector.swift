import MapKit
import SwiftUI

nonisolated struct LiveHikeResponse: Decodable {
    struct Stats: Decodable {
        let status: String
        let distance, ascent: Double
        let altitude: Double?
        let seconds, count, photos: Int
        let route: String
        let reference: UUID?
    }
    struct File: Decodable {
        let url: URL
        let sha: String
        let size: Int
    }
    let available: Bool
    let activity: UUID?
    let updated: Double?
    let summary: Stats?
    let track, markers: File?
}

nonisolated final class LiveHikePin: MKPointAnnotation {
    var markerID: String?
    var hasPhotos = false
}

@MainActor @Observable
final class LiveHikeInspector {
    @ObservationIgnored private var savedCamera: MKMapCamera?
    @ObservationIgnored weak var map: MKMapView? {
        didSet {
            guard let map, oldValue !== map, let savedCamera else { return }
            map.addOverlays(reference, level: .aboveRoads)
            map.addOverlays(paths, level: .aboveLabels)
            map.addAnnotations(pins)
            map.setCamera(savedCamera, animated: false)
            self.savedCamera = nil
        }
    }

    // The shared GPS fix is independent of the optional public track.
    @ObservationIgnored private(set) var avatarID: String?
    @ObservationIgnored private var avatarLocation: CLLocationCoordinate2D?

    func selectAvatar(_ id: String?) {
        guard avatarID != id else { return }
        avatarID = id
        avatarLocation = nil
        guard let map else { return }
        for case let pin as LivePersonPin in map.annotations {
            let active = pin.id == id
            if active { avatarLocation = pin.coordinate }
            guard pin.showsHiker != active else { continue }
            pin.showsHiker = active
            // Re-register to take the selected member out of any existing cluster.
            map.removeAnnotation(pin)
            map.addAnnotation(pin)
        }
    }

    func updateLocation(_ point: CLLocationCoordinate2D?) {
        let previous = avatarLocation
        avatarLocation = point
        if following, let point, previous?.latitude != point.latitude || previous?.longitude != point.longitude {
            center(point)
        }
    }

    func detach(from map: MKMapView) {
        guard self.map === map else { return }
        if original != nil { savedCamera = map.camera.copy() as? MKMapCamera }
        self.map = nil
    }

    private(set) var sessionID: UUID?
    @ObservationIgnored private var viewerID: Int64?
    @ObservationIgnored private var trackHash: String?
    @ObservationIgnored private var markerHash: String?
    @ObservationIgnored private var refID: UUID?
    @ObservationIgnored var offline = false
    @ObservationIgnored var cardHeight: CGFloat = 210
    @ObservationIgnored private var original: MKMapCamera?
    @ObservationIgnored private var tracking = MKUserTrackingMode.none
    @ObservationIgnored private var paths: [MKPolyline] = []
    @ObservationIgnored private var pins: [LiveHikePin] = []
    @ObservationIgnored private var reference: [MKPolyline] = []
    @ObservationIgnored private var last: CLLocationCoordinate2D?
    @ObservationIgnored private var transfer = HikingOSSFiles.makeTransferSession()
    private(set) var result: LiveHikeResponse?
    private(set) var markers: [LiveMarker] = []
    private(set) var following = false
    private(set) var failed = false
    var selected: String?

    func watch(_ person: LivePerson?, api: DestinationAPI) async {
        guard !Task.isCancelled else { return }
        guard let person, !person.isMine, let sid = person.hikeSessions.first,
              let owner = api.accountID, api.cloudAllowed() else { clear(); return }
        let team = person.teamOnly || person.teamSessionID != nil
        if sessionID != sid || viewerID != owner { clear() }
        let client = HikingOSSBackend(baseURL: api.baseURL, accountID: owner, tokens: api.tokens)
        while !Task.isCancelled && api.cloudAllowed() {
            do {
                var source = sid
                var response: LiveHikeResponse = try await client.liveGet(source)
                try Task.checkCancellation()
                if !response.available, let fallback = person.hikeSessions.dropFirst().first {
                    source = fallback
                    response = try await client.liveGet(source)
                    try Task.checkCancellation()
                }
                guard response.available, let id = response.activity else {
                    clear()
                    guard team else { return }
                    try await Task.sleep(for: .seconds(10))
                    continue
                }
                if result?.activity != id || sessionID != source {
                    clear()
                }
                sessionID = source
                viewerID = owner
                result = response
                failed = false
                // Track, annotations and reference have independent lifetimes. Render
                // each as soon as it arrives, without blocking on the largest file.
                let files = response
                async let marks = refreshLegacyMarkers(files)
                async let trace = refreshTrack(files.track, activity: id, bundled: files.markers == nil)
                async let guide: Void = refreshReference(files.summary?.reference, api: api)
                let (marksReady, trackReady, _) = await (marks, trace, guide)
                try Task.checkCancellation()
                failed = !marksReady || !trackReady
            } catch {
                guard !Task.isCancelled else { return }
                if case HikingOSSFileError.apiStatus(let status) = error, (400...499).contains(status) {
                    clear()
                    return
                }
                failed = true
                if team || Date().timeIntervalSince1970 - (result?.updated ?? 0) > 180 {
                    clear()
                    failed = true
                }
            }
            try? await Task.sleep(for: .seconds(team ? 10 : (failed ? 15 : 60)))
        }
    }

    private func refreshLegacyMarkers(_ files: LiveHikeResponse) async -> Bool {
        if files.track != nil && files.markers == nil { return true }
        return await refreshMarkers(files.markers)
    }

    private func refreshTrack(_ file: LiveHikeResponse.File?, activity: UUID, bundled: Bool) async -> Bool {
        guard let file, trackHash != file.sha || (bundled && markerHash != file.sha) else { return true }
        if bundled { markers = []; markerHash = nil; updatePins() }
        do {
            let temp = try await download(file)
            defer { try? FileManager.default.removeItem(at: temp) }
            let track = try await HikingRestoredTrack.open(temp, activityID: activity)
            let lines = await Self.lines(track, offline: offline)
            try Task.checkCancellation()
            if bundled {
                markers = try Self.validate(track.markers ?? [])
                markerHash = file.sha
                if !markers.contains(where: { $0.id == selected }) { selected = nil }
                updatePins()
            }
            draw(lines)
            trackHash = file.sha
            return true
        } catch { return false }
    }

    private func refreshMarkers(_ file: LiveHikeResponse.File?) async -> Bool {
        guard !Task.isCancelled, markerHash != file?.sha else { return true }
        // A changed manifest may have removed a photo. Drop stale content
        // before the new download, even if the network is interrupted.
        markers = []
        updatePins()
        markerHash = nil
        guard let file else { selected = nil; return true }
        do {
            let temp = try await download(file)
            defer { try? FileManager.default.removeItem(at: temp) }
            let items = try await Self.readMarkers(temp)
            try Task.checkCancellation()
            markers = items
            if !items.contains(where: { $0.id == selected }) { selected = nil }
            updatePins()
            markerHash = file.sha
            return true
        } catch { return false }
    }

    private func refreshReference(_ target: UUID?, api: DestinationAPI) async {
        guard refID != target, !Task.isCancelled else { return }
        map?.removeOverlays(reference)
        reference = []
        refID = nil
        guard let target, let route = try? await api.routeForFollowing(versionID: target.uuidString.lowercased()),
              let lines = route.geometry?.lines, !Task.isCancelled else { return }
        reference = polylines(offline ? lines : HikingCoordinates.project(lines))
        map?.addOverlays(reference, level: .aboveRoads)
        refID = target
    }

    private func download(_ file: LiveHikeResponse.File) async throws -> URL {
        let request = try HikingOSSFiles.signedRequest(file.url, method: "GET")
        let (url, response) = try await transfer.download(for: request)
        do {
            try HikingOSSFiles.check(response)
            try await Self.verify(url, file)
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    @concurrent private static func verify(_ url: URL, _ file: LiveHikeResponse.File) async throws {
        let (size, hash, _) = try HikingOSSFiles.inspect(url, withMD5: false)
        guard size == file.size, hash == file.sha else { throw HikingOSSFileError.corruptFile }
    }

    @concurrent static func readMarkers(_ url: URL) async throws -> [LiveMarker] {
        let items = try JSONDecoder().decode([LiveMarker].self, from: Data(contentsOf: url))
        return try validate(items)
    }

    nonisolated static func validate(_ items: [LiveMarker]) throws -> [LiveMarker] {
        guard items.count <= 10000, Set(items.map(\.id)).count == items.count,
              items.allSatisfy({ $0.photos.count <= 9 && CLLocationCoordinate2DIsValid(.init(latitude: $0.lat, longitude: $0.lon)) })
        else { throw HikingOSSFileError.corruptFile }
        return items
    }

    @concurrent private static func lines(_ track: HikingRestoredTrack, offline: Bool) async -> [[CLLocationCoordinate2D]] {
        let raw = track.segments.map { segment in
            segment.points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        }.filter { !$0.isEmpty }
        return offline ? raw : HikingCoordinates.project(raw)
    }

    func clear() {
        map?.removeOverlays(paths + reference)
        map?.removeAnnotations(pins)
        if let original {
            map?.setCamera(original, animated: false)
            if tracking != .none { map?.setUserTrackingMode(tracking, animated: false) }
        }
        savedCamera = nil
        sessionID = nil
        viewerID = nil
        trackHash = nil
        markerHash = nil
        refID = nil
        original = nil
        paths = []
        pins = []
        reference = []
        last = nil
        result = nil
        selected = nil
        markers = []
        following = false
        failed = false
    }

    private func polylines(_ lines: [[CLLocationCoordinate2D]]) -> [MKPolyline] {
        lines.filter { $0.count > 1 }.map { MKPolyline(coordinates: $0, count: $0.count) }
    }

    func draw(_ lines: [[CLLocationCoordinate2D]]) {
        guard let map, let end = lines.last?.last else { return }
        map.removeOverlays(paths)
        paths = polylines(lines)
        map.addOverlays(paths, level: .aboveLabels)
        last = end
        if avatarID == nil { updatePins() }
        if original == nil {
            original = map.camera.copy() as? MKMapCamera
            tracking = map.userTrackingMode
            if tracking != .none { map.setUserTrackingMode(.none, animated: false) }
            let rect = paths.reduce(MKMapRect(origin: MKMapPoint(avatarLocation ?? end), size: .init(width: 1, height: 1))) {
                $0.union($1.boundingMapRect)
            }
            let inset = MKMapPointsPerMeterAtLatitude(end.latitude) * 55
            map.setVisibleMapRect(rect.insetBy(dx: -inset, dy: -inset),
                edgePadding: .init(top: 105, left: 42, bottom: min(map.bounds.height * 0.49, cardHeight + map.safeAreaInsets.bottom + 28), right: 68),
                animated: !UIAccessibility.isReduceMotionEnabled)
        } else if following { center(avatarLocation ?? end) }
    }

    private func center(_ point: CLLocationCoordinate2D) {
        guard let map else { return }
        let pixel = map.convert(point, toPointTo: map)
        let center = CGPoint(x: pixel.x, y: pixel.y + min(map.bounds.height * 0.22, cardHeight / 2))
        map.setCenter(map.convert(center, toCoordinateFrom: map), animated: !UIAccessibility.isReduceMotionEnabled)
    }

    func toggleFollow() {
        following.toggle()
        if following, let location = avatarLocation ?? last { center(location) }
    }

    func panned() { following = false }

    private func updatePins() {
        guard let map else { return }
        map.removeAnnotations(pins)
        pins = markers.map { item in
            let pin = LiveHikePin()
            let raw = CLLocationCoordinate2D(latitude: item.lat, longitude: item.lon)
            pin.coordinate = offline ? raw : HikingCoordinates.display(raw)
            pin.title = item.title
            pin.markerID = item.id
            pin.hasPhotos = !item.photos.isEmpty
            return pin
        }
        if avatarID == nil, let last {
            let end = LiveHikePin()
            end.coordinate = last
            end.title = L10n.ui("最新位置")
            pins.append(end)
        }
        map.addAnnotations(pins)
    }

    func renderer(_ overlay: MKOverlay) -> MKOverlayRenderer? {
        guard let line = overlay as? MKPolyline else { return nil }
        let guide = reference.contains { $0 === line }
        guard guide || paths.contains(where: { $0 === line }) else { return nil }
        let renderer = MKPolylineRenderer(polyline: line)
        renderer.strokeColor = guide ? .systemOrange : UIColor(Color.outingGreen)
        renderer.lineWidth = guide ? 4 : 6
        if guide { renderer.lineDashPattern = [7, 5] }
        renderer.lineCap = .round
        renderer.lineJoin = .round
        return renderer
    }

    static func view(_ pin: LiveHikePin, on map: MKMapView) -> MKAnnotationView {
        let key = "live.hike.pin"
        let view = map.dequeueReusableAnnotationView(withIdentifier: key) as? MKMarkerAnnotationView
            ?? MKMarkerAnnotationView(annotation: pin, reuseIdentifier: key)
        view.annotation = pin
        view.markerTintColor = pin.markerID == nil ? UIColor(Color.outingGreen) : .systemOrange
        view.glyphImage = UIImage(systemName: pin.markerID == nil ? "figure.hiking" : (pin.hasPhotos ? "camera.fill" : "flag.fill"))
        view.displayPriority = .required
        return view
    }
}
