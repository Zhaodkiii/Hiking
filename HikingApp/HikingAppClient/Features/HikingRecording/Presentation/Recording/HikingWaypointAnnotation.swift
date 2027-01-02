import MapKit

nonisolated final class HikingWaypointAnnotation: MKPointAnnotation {
    static let clusterIdentifier = "hiking-waypoints"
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
            photo.load(url, count: waypoint.photoURLs.count)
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
        view.clusteringIdentifier = Self.clusterIdentifier
        view.accessibilityLabel = waypoint.title
        let details = UIButton(type: .detailDisclosure)
        details.accessibilityLabel = L10n.ui("查看{1}详情", "\(waypoint.title)")
        view.rightCalloutAccessoryView = details
        return view
    }

    @MainActor static func members(of cluster: MKClusterAnnotation) -> [HikingWaypoint] {
        cluster.memberAnnotations.flatMap { annotation -> [HikingWaypoint] in
            if let pin = annotation as? HikingWaypointAnnotation { return [pin.waypoint] }
            if let group = annotation as? NearbyWaypointPin { return group.members.map(\.waypoint) }
            return []
        }.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    @MainActor static func clusterView(_ cluster: MKClusterAnnotation, in map: MKMapView) -> MKAnnotationView? {
        let members = members(of: cluster)
        guard !members.isEmpty else { return nil }
        let cover = members.last { $0.photoURL != nil }?.photoURL
        let isPhotoGroup = members.allSatisfy { $0.photoURL != nil }
        cluster.title = isPhotoGroup ? L10n.ui("{1} 张沿途照片", "\(members.count)") : L10n.ui("{1} 个沿途标记", "\(members.count)")
        if let cover, !isPhotoGroup {
            let id = "waypoint-mixed-group"
            let pin = map.dequeueReusableAnnotationView(withIdentifier: id) as? WaypointPhotoPin
                ?? WaypointPhotoPin(annotation: cluster, reuseIdentifier: id)
            pin.annotation = cluster
            pin.displayPriority = .required
            pin.canShowCallout = false
            pin.accessibilityLabel = cluster.title
            pin.load(cover, count: members.count, mixedCluster: true)
            return pin
        }
        let marker = map.dequeueReusableAnnotationView(withIdentifier: "waypoint-group") as? MKMarkerAnnotationView
            ?? MKMarkerAnnotationView(annotation: cluster, reuseIdentifier: "waypoint-group")
        marker.annotation = cluster
        let colors = Dictionary(grouping: members, by: { tint(for: $0.symbol) })
        marker.markerTintColor = members.map { tint(for: $0.symbol) }
            .max { colors[$0, default: []].count < colors[$1, default: []].count }
        if isPhotoGroup { marker.markerTintColor = .systemBlue }
        marker.accessibilityLabel = cluster.title
        marker.displayPriority = .required
        marker.glyphText = String(members.count)
        marker.canShowCallout = false
        return marker
    }
}

final class WaypointPhotoPin: MKAnnotationView {
    private let photo = UIImageView()
    private let badge = UILabel()
    private var task: Task<Void, Never>?

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        // Pin geometry follows DreamHua's framed photo with its tip exactly on the coordinate.
        let side: CGFloat = annotation is HikingWaypointHighlight ? 80 : 54
        let tail: CGFloat = 8
        frame.size = CGSize(width: side, height: side + tail)
        centerOffset = CGPoint(x: 0, y: -bounds.height / 2)
        collisionMode = .rectangle
        let pointer = UIView(frame: CGRect(x: 0, y: 0, width: 16, height: 16))
        pointer.isUserInteractionEnabled = false
        pointer.backgroundColor = .white
        let cornerRadius: CGFloat = 2
        pointer.layer.cornerRadius = cornerRadius
        pointer.transform = CGAffineTransform(rotationAngle: .pi / 4)
        let tipDistance = (pointer.bounds.width / 2 - cornerRadius) * sqrt(2) + cornerRadius
        pointer.center = CGPoint(x: side / 2, y: bounds.height - tipDistance)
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
        badge.textAlignment = .center
        badge.font = .monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        badge.backgroundColor = .black.withAlphaComponent(0.72)
        badge.textColor = .white
        badge.layer.cornerRadius = 6
        badge.clipsToBounds = true
        frameView.addSubview(badge)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 2, height: 2)
        layer.shadowOpacity = 0.4
    }

    required init?(coder: NSCoder) { nil }

    func load(_ url: URL, count: Int, mixedCluster: Bool = false) {
        badge.text = String(count)
        let width = max(20, ceil(badge.intrinsicContentSize.width) + 8)
        badge.frame = CGRect(x: bounds.width - width - 3, y: mixedCluster ? 3 : bounds.width - 23,
                             width: width, height: 18)
        badge.isHidden = count < 2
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

// Use a compact marker near the user location, anchored to the first waypoint.
nonisolated private final class NearbyWaypointPin: MKPointAnnotation {
    let members: [HikingWaypointAnnotation]

    @MainActor init(_ members: [HikingWaypointAnnotation]) {
        self.members = members
        super.init()
        coordinate = members[0].coordinate
        title = members.count == 1 ? members[0].title : L10n.ui("附近 {1} 个沿途标记", "\(members.count)")
    }
}

@MainActor
final class HikingMapWaypoints {
    var onSelect: ((HikingWaypoint) -> Void)?
    var onCluster: (([HikingWaypoint]) -> Void)?
    private var pins: [String: HikingWaypointAnnotation] = [:]
    private var nearby: NearbyWaypointPin?
    private var selectedGroup: MKAnnotation?

    func separateFromLocation(_ coordinate: CLLocationCoordinate2D?, on map: MKMapView) {
        guard !pins.isEmpty || nearby != nil else { return }
        let previous = nearby?.members ?? []
        let oldIDs = Set(previous.map { $0.waypoint.id })
        var close: [HikingWaypointAnnotation] = []
        if let coordinate, !map.bounds.isEmpty {
            let center = map.convert(coordinate, toPointTo: map)
            if map.bounds.contains(center) {
                let area = map.convert(CGRect(x: center.x - 40, y: center.y - 40, width: 80, height: 80),
                                       toRegionFrom: map)
                close = pins.values.filter { pin in
                    // MapKit merges photos with the compact nearby marker using their shared identifier.
                    guard pin.waypoint.photoURL == nil else { return false }
                    guard abs(pin.coordinate.latitude - area.center.latitude) <= area.span.latitudeDelta / 2 else { return false }
                    let point = map.convert(pin.coordinate, toPointTo: map)
                    let radius: CGFloat = oldIDs.contains(pin.waypoint.id) ? 40 : 32
                    return hypot(point.x - center.x, point.y - center.y) <= radius
                }.sorted { ($0.waypoint.createdAt, $0.waypoint.id) < ($1.waypoint.createdAt, $1.waypoint.id) }
            }
        }
        guard !previous.elementsEqual(close, by: { $0 === $1 }) else { return }
        let nextIDs = Set(close.map { $0.waypoint.id })
        if let nearby { map.removeAnnotation(nearby) }
        map.addAnnotations(oldIDs.subtracting(nextIDs).compactMap { pins[$0] })
        map.removeAnnotations(close.filter { !oldIDs.contains($0.waypoint.id) })
        nearby = close.isEmpty ? nil : NearbyWaypointPin(close)
        if let nearby { map.addAnnotation(nearby) }
    }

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
                   previous.symbol == point.symbol, previous.photoURLs == point.photoURLs { continue }
                map.removeAnnotation(old)
            }
            let pin = HikingWaypointAnnotation(point, useWGS84: useWGS84)
            pins[point.id] = pin
            if nearby?.members.contains(where: { $0.waypoint.id == point.id }) != true {
                map.addAnnotation(pin)
            }
        }
    }

    func view(for annotation: MKAnnotation, on map: MKMapView) -> MKAnnotationView? {
        if let group = annotation as? NearbyWaypointPin {
            let marker = map.dequeueReusableAnnotationView(withIdentifier: "nearby-waypoints") as? MKMarkerAnnotationView
                ?? MKMarkerAnnotationView(annotation: group, reuseIdentifier: "nearby-waypoints")
            marker.annotation = group
            marker.displayPriority = .defaultHigh
            marker.clusteringIdentifier = HikingWaypointAnnotation.clusterIdentifier
            marker.titleVisibility = .hidden
            marker.accessibilityLabel = group.title
            let first = group.members[0].waypoint
            marker.markerTintColor = HikingWaypointAnnotation.tint(for: first.symbol)
            marker.glyphImage = group.members.count == 1 ? UIImage(systemName: first.symbol) : nil
            marker.glyphText = group.members.count > 1 ? String(group.members.count) : nil
            return marker
        }
        if let pin = annotation as? HikingWaypointAnnotation { return pin.view(in: map) }
        if let cluster = annotation as? MKClusterAnnotation {
            return HikingWaypointAnnotation.clusterView(cluster, in: map)
        }
        return nil
    }

    func selectCluster(_ annotation: MKAnnotation?, on map: MKMapView, keepSelected: Bool = false) {
        if let pin = annotation as? NearbyWaypointPin {
            if pin.members.count == 1 {
                map.deselectAnnotation(pin, animated: false)
                onSelect?(pin.members[0].waypoint)
            } else if let onCluster {
                finishGroupSelection(pin, on: map, keepSelected: keepSelected)
                onCluster(pin.members.map(\.waypoint))
            } else {
                map.deselectAnnotation(pin, animated: false)
            }
            return
        }
        guard let cluster = annotation as? MKClusterAnnotation, let onCluster else { return }
        let members = HikingWaypointAnnotation.members(of: cluster)
        guard !members.isEmpty else { return }
        finishGroupSelection(cluster, on: map, keepSelected: keepSelected)
        onCluster(members)
    }

    private func finishGroupSelection(_ annotation: MKAnnotation, on map: MKMapView, keepSelected: Bool) {
        if keepSelected { selectedGroup = annotation }
        else { map.deselectAnnotation(annotation, animated: false) }
    }

    func clearGroupSelection(on map: MKMapView) {
        guard let selectedGroup else { return }
        self.selectedGroup = nil
        map.deselectAnnotation(selectedGroup, animated: true)
    }

    func open(_ annotation: MKAnnotation?) {
        if let pin = annotation as? HikingWaypointAnnotation { onSelect?(pin.waypoint) }
    }
}
