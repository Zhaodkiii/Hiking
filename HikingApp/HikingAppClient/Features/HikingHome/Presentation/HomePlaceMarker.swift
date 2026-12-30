import MapKit

/// A marker always resolves to one destination. Only independent routes with
/// coincident starts share a chooser in the route layer.
struct HomeMapPin: Identifiable {
    enum Style: Equatable {
        case route
        case label(width: CGFloat, left: Bool)
        case dot
    }

    let coordinate: CLLocationCoordinate2D
    var groups: [HomeExploreGroup]
    var style: Style
    var id: String { groups[0].id }

    static let titleFont = UIFont.systemFont(ofSize: 15, weight: .semibold)
    static let countFont = UIFont.systemFont(ofSize: 12)
    static func subtitle(_ place: HikingDestination) -> String {
        L10n.ui("{1} 条线路", "\(place.publishedRouteCount)")
    }

    static func make(_ groups: [HomeExploreGroup], on map: MKMapView, bottom: CGFloat = 0,
                     preferredID: String? = nil) -> [Self] {
        let scale = map.visibleMapRect.width / map.bounds.width
        var pins: [Self] = []
        var occupied: [CGRect] = []
        for group in groups where group.place == nil {
            guard let coordinate = group.coordinate else { continue }
            let point = MKMapPoint(coordinate)
            if let index = pins.firstIndex(where: {
                let other = MKMapPoint($0.coordinate)
                return abs(point.x - other.x) < 80 * scale && abs(point.y - other.y) < 44 * scale
            }) {
                pins[index].groups.append(group)
            } else {
                pins.append(Self(coordinate: coordinate, groups: [group], style: .route))
                let anchor = map.convert(coordinate, toPointTo: map)
                occupied.append(CGRect(x: anchor.x - 45, y: anchor.y - 44, width: 90, height: 44))
            }
        }

        let places = groups.compactMap { $0.place == nil ? nil : $0 }.sorted {
            // A tapped dot gets first choice of label space even in a dense area.
            if ($0.id == preferredID) != ($1.id == preferredID) { return $0.id == preferredID }
            let a = $0.place?.publishedRouteCount ?? 0, b = $1.place?.publishedRouteCount ?? 0
            return a == b ? $0.id < $1.id : a > b
        }
        var bounds = map.bounds.insetBy(dx: 5, dy: 4)
        bounds.size.height -= max(0, bottom)
        // Greedy spatial selection in route-count order. Translation preserves
        // distances between places, unlike dividing the screen into fixed tiles.
        let regional = map.region.span.longitudeDelta >= 1
        let spacing: CGFloat = regional ? 110 : 62
        var labels: [CGPoint] = []
        var dots: [(pin: Self, point: CGPoint)] = []
        for group in places {
            guard let place = group.place, let coordinate = group.coordinate else { continue }
            let point = map.convert(coordinate, toPointTo: map)
            guard bounds.contains(point) else { continue }
            let name = (place.name as NSString).size(withAttributes: [.font: titleFont]).width
            let count = (subtitle(place) as NSString).size(withAttributes: [.font: countFont]).width
            let width = min(148, ceil(max(name, count)) + 16)
            var pin = Self(coordinate: coordinate, groups: [group], style: .dot)
            let nearby = labels.contains { hypot($0.x - point.x, $0.y - point.y) < spacing }
            for left in [false, true] where !nearby {
                let candidate = CGRect(x: point.x - (left ? width + 15 : 12), y: point.y - 35,
                                       width: width + 27, height: 44)
                if bounds.contains(candidate), !occupied.contains(where: { $0.intersects(candidate) }) {
                    pin.style = .label(width: width, left: left)
                    occupied.append(candidate.insetBy(dx: -5, dy: -5))
                    labels.append(point)
                    break
                }
            }
            if pin.style == .dot { dots.append((pin, point)) }
            else { pins.append(pin) }
        }

        // Reserve only the visible dot, not its 44pt touch target. Dots never
        // displace labels or hide a whole neighborhood behind a numeric cluster.
        for (pin, point) in dots {
            let frame = CGRect(x: point.x - 7, y: point.y - 7, width: 14, height: 14)
            guard !occupied.contains(where: { $0.intersects(frame) }) else { continue }
            occupied.append(frame)
            pins.append(pin)
        }
        return pins
    }
}

final class HomePlaceMarkerView: MKAnnotationView {
    private let pin = UIImageView()
    private let plate = UIView()
    private let title = UILabel()
    private let subtitle = UILabel()
    private static let green = UIColor(red: 0.02, green: 0.38, blue: 0.26, alpha: 1)
    private static let glyph = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 28)).image { _ in
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 12, y: 27))
        path.addCurve(to: CGPoint(x: 1, y: 12), controlPoint1: CGPoint(x: 10, y: 23), controlPoint2: CGPoint(x: 1, y: 18))
        path.addArc(withCenter: CGPoint(x: 12, y: 12), radius: 11, startAngle: .pi, endAngle: 2 * .pi, clockwise: true)
        path.addCurve(to: CGPoint(x: 12, y: 27), controlPoint1: CGPoint(x: 23, y: 18), controlPoint2: CGPoint(x: 14, y: 23))
        path.close()
        path.lineJoinStyle = .round
        path.lineWidth = 2
        green.setFill()
        path.fill()
        UIColor.white.setStroke()
        path.stroke()
        UIColor.white.setFill()
        UIBezierPath(ovalIn: CGRect(x: 8, y: 8, width: 8, height: 8)).fill()
    }

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        displayPriority = .required
        isAccessibilityElement = true
        accessibilityTraits = .button
        plate.backgroundColor = .white.withAlphaComponent(0.91)
        plate.layer.cornerRadius = 8
        plate.layer.borderWidth = 0.8
        plate.layer.borderColor = UIColor.white.cgColor
        plate.layer.shadowOpacity = 0.14
        plate.layer.shadowOffset = CGSize(width: 0, height: 2)
        plate.layer.shadowRadius = 3
        plate.isUserInteractionEnabled = false
        title.font = HomeMapPin.titleFont
        title.textColor = Self.green
        subtitle.font = HomeMapPin.countFont
        subtitle.textColor = UIColor(red: 0.22, green: 0.34, blue: 0.28, alpha: 1)
        plate.addSubview(title)
        plate.addSubview(subtitle)
        addSubview(plate)
        addSubview(pin)
    }

    required init?(coder: NSCoder) { fatalError() }

    func bind(_ marker: HomeMarker) {
        annotation = marker
        let item = marker.pin
        guard let place = item.groups.first?.place else { return }
        accessibilityIdentifier = "home.marker." + item.id
        accessibilityLabel = item.groups.first?.label
        if case let .label(width, left) = item.style {
            zPriority = .max
            plate.isHidden = false
            title.text = place.name
            subtitle.text = HomeMapPin.subtitle(place)
            bounds.size = CGSize(width: width + 27, height: 44)
            let anchor = left ? width + 15 : 12
            centerOffset = CGPoint(x: bounds.midX - anchor, y: -13)
            pin.image = Self.glyph
            pin.frame = CGRect(x: anchor - 12, y: 7, width: 24, height: 28)
            plate.frame = CGRect(x: left ? 0 : 27, y: 0, width: width, height: 44)
            title.frame = CGRect(x: 8, y: 4, width: width - 16, height: 19)
            subtitle.frame = CGRect(x: 8, y: 24, width: width - 16, height: 16)
        } else {
            zPriority = .defaultUnselected
            plate.isHidden = true
            bounds.size = CGSize(width: 44, height: 44)
            centerOffset = .zero
            pin.image = nil
            pin.frame = CGRect(x: 15, y: 15, width: 14, height: 14)
            pin.backgroundColor = Self.green
            pin.layer.cornerRadius = 7
            pin.layer.borderWidth = 2
            pin.layer.borderColor = UIColor.white.cgColor
        }
        if !plate.isHidden {
            pin.backgroundColor = .clear
            pin.layer.borderWidth = 0
        }
    }
}
