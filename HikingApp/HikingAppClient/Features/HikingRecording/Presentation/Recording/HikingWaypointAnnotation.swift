import MapKit

nonisolated final class HikingWaypointAnnotation: MKPointAnnotation {
    let waypoint: HikingWaypoint

    @MainActor init(_ waypoint: HikingWaypoint, useWGS84: Bool = false) {
        self.waypoint = waypoint
        super.init()
        coordinate = useWGS84 ? waypoint.coordinate : HikingCoordinates.mapPoint(waypoint.coordinate)
        title = waypoint.title
        subtitle = waypoint.note.isEmpty
            ? waypoint.createdAt.formatted(date: .omitted, time: .shortened)
            : waypoint.note
    }

    @MainActor static func tint(for symbol: String) -> UIColor {
        switch symbol {
        case "road.lanes", "exclamationmark.triangle": .systemOrange
        case "pawprint", "ant", "mountain.2": .systemBrown
        case "leaf", "allergens": .systemGreen
        case "leaf.fill": .systemOrange
        case "camera.macro": .systemPink
        case "water.waves", "snowflake", "thermometer.snowflake": .systemTeal
        case "drop": .systemBrown
        case "camera", "camera.fill": .systemBlue
        default: .systemIndigo
        }
    }

    @MainActor func view(in map: MKMapView) -> MKAnnotationView {
        let view: MKAnnotationView
        if let url = waypoint.photoURL {
            let photo = map.dequeueReusableAnnotationView(withIdentifier: "waypoint-photo") as? WaypointPhotoPin
                ?? WaypointPhotoPin(annotation: self, reuseIdentifier: "waypoint-photo")
            photo.annotation = self
            photo.load(url)
            view = photo
        } else {
            let marker = map.dequeueReusableAnnotationView(withIdentifier: "waypoint-mark") as? MKMarkerAnnotationView
                ?? MKMarkerAnnotationView(annotation: self, reuseIdentifier: "waypoint-mark")
            marker.annotation = self
            marker.markerTintColor = Self.tint(for: waypoint.symbol)
            marker.glyphImage = UIImage(systemName: waypoint.symbol)
            view = marker
        }
        view.displayPriority = .defaultHigh
        view.canShowCallout = true
        view.clusteringIdentifier = "hiking-waypoints"
        view.accessibilityLabel = waypoint.title
        let details = UIButton(type: .detailDisclosure)
        details.accessibilityLabel = "查看\(waypoint.title)详情"
        view.rightCalloutAccessoryView = details
        return view
    }

    @MainActor static func members(of cluster: MKClusterAnnotation) -> [HikingWaypoint] {
        cluster.memberAnnotations.compactMap { ($0 as? HikingWaypointAnnotation)?.waypoint }
            .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    @MainActor static func clusterView(_ cluster: MKClusterAnnotation, in map: MKMapView) -> MKAnnotationView {
        let marker = map.dequeueReusableAnnotationView(withIdentifier: "waypoint-group") as? MKMarkerAnnotationView
            ?? MKMarkerAnnotationView(annotation: cluster, reuseIdentifier: "waypoint-group")
        let members = members(of: cluster)
        marker.annotation = cluster
        let colors = Dictionary(grouping: members, by: { tint(for: $0.symbol) })
        marker.markerTintColor = members.map { tint(for: $0.symbol) }
            .max { colors[$0, default: []].count < colors[$1, default: []].count }
        cluster.title = "\(members.count) 个沿途标记"
        marker.accessibilityLabel = cluster.title
        marker.glyphText = String(members.count)
        marker.canShowCallout = false
        return marker
    }
}

private final class WaypointPhotoPin: MKAnnotationView {
    private let photo = UIImageView()
    private var task: Task<Void, Never>?

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        // Pin geometry follows DreamHua's framed photo with its tip exactly on the coordinate.
        let side: CGFloat = 54
        let tail: CGFloat = 8
        frame.size = CGSize(width: side, height: side + tail)
        centerOffset = CGPoint(x: 0, y: -bounds.height / 2)
        let pointer = UIView(frame: CGRect(x: 0, y: 0, width: 16, height: 16))
        pointer.isUserInteractionEnabled = false
        pointer.backgroundColor = .white
        pointer.layer.cornerRadius = 2
        pointer.transform = CGAffineTransform(rotationAngle: .pi / 4)
        pointer.center = CGPoint(x: side / 2, y: side + tail - 8 * sqrt(2))
        addSubview(pointer)
        let frameView = UIView(frame: CGRect(x: 0, y: 0, width: side, height: side))
        frameView.isUserInteractionEnabled = false
        frameView.layer.cornerRadius = 11
        frameView.backgroundColor = .white
        addSubview(frameView)
        photo.frame = frameView.bounds.insetBy(dx: 3, dy: 3)
        photo.layer.cornerRadius = 8
        photo.backgroundColor = .secondarySystemBackground
        photo.clipsToBounds = true
        frameView.addSubview(photo)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 2, height: 2)
        layer.shadowOpacity = 0.4
    }

    required init?(coder: NSCoder) { nil }

    func load(_ url: URL) {
        task?.cancel()
        photo.contentMode = .scaleAspectFit
        photo.image = UIImage(systemName: "photo")
        task = Task { [weak self] in
            guard let image = await HikingWaypointThumbnail.mapImage(at: url), !Task.isCancelled, let self else { return }
            photo.contentMode = .scaleAspectFill
            photo.image = image
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        task?.cancel()
        photo.image = nil
    }
}

@MainActor
final class HikingMapWaypoints {
    var onSelect: ((HikingWaypoint) -> Void)?
    var onCluster: (([HikingWaypoint]) -> Void)?
    private var pins: [String: HikingWaypointAnnotation] = [:]

    func draw(_ points: [HikingWaypoint], on map: MKMapView, useWGS84: Bool = false) {
        let ids = Set(points.map(\.id))
        for id in Set(pins.keys).subtracting(ids) {
            if let pin = pins.removeValue(forKey: id) { map.removeAnnotation(pin) }
        }
        for point in points {
            if let old = pins[point.id] {
                let previous = old.waypoint
                if previous.coordinate.latitude == point.coordinate.latitude,
                   previous.coordinate.longitude == point.coordinate.longitude,
                   previous.title == point.title, previous.note == point.note, previous.createdAt == point.createdAt,
                   previous.symbol == point.symbol, previous.photoURL == point.photoURL { continue }
                map.removeAnnotation(old)
            }
            let pin = HikingWaypointAnnotation(point, useWGS84: useWGS84)
            pins[point.id] = pin
            map.addAnnotation(pin)
        }
    }

    func view(for annotation: MKAnnotation, on map: MKMapView) -> MKAnnotationView? {
        if let pin = annotation as? HikingWaypointAnnotation { return pin.view(in: map) }
        if let cluster = annotation as? MKClusterAnnotation {
            return HikingWaypointAnnotation.clusterView(cluster, in: map)
        }
        return nil
    }

    func selectCluster(_ annotation: MKAnnotation?, on map: MKMapView) {
        guard let cluster = annotation as? MKClusterAnnotation, let onCluster else { return }
        let members = HikingWaypointAnnotation.members(of: cluster)
        guard !members.isEmpty else { return }
        map.deselectAnnotation(cluster, animated: false)
        onCluster(members)
    }

    func open(_ annotation: MKAnnotation?) {
        if let pin = annotation as? HikingWaypointAnnotation { onSelect?(pin.waypoint) }
    }
}
