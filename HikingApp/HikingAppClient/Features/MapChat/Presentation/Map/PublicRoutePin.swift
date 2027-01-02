import MapKit
import SwiftUI

/// Published metadata only. Never mix these with a recorder's private waypoints.
struct PublicRouteStops: Identifiable {
    let id = UUID()
    let route: HikingPublishedRoute
    let points: [HikingOfflineWaypoints.Waypoint]
}

nonisolated final class PublicRoutePin: MKPointAnnotation {
    let point: HikingOfflineWaypoints.Waypoint

    @MainActor init?(_ point: HikingOfflineWaypoints.Waypoint) {
        guard let location = point.location else { return nil }
        self.point = point
        super.init()
        coordinate = HikingCoordinates.mapPoint(location)
        title = point.name
    }

    static func group(_ annotation: MKAnnotation) -> [PublicRoutePin]? {
        if let pin = annotation as? PublicRoutePin { return [pin] }
        guard let cluster = annotation as? MKClusterAnnotation,
              let pins = cluster.memberAnnotations as? [PublicRoutePin], !pins.isEmpty else { return nil }
        return pins
    }

    @MainActor static func view(_ annotation: MKAnnotation, pins: [PublicRoutePin], map: MKMapView) -> MKAnnotationView {
        let many = pins.count > 1
        let key = many ? "route.stops" : "route.stop"
        let view = map.dequeueReusableAnnotationView(withIdentifier: key) as? MKMarkerAnnotationView
            ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: key)
        view.annotation = annotation
        view.clusteringIdentifier = many ? nil : "route.published"
        view.markerTintColor = UIColor(Color.outingGreen)
        view.titleVisibility = .hidden
        view.subtitleVisibility = .hidden
        view.glyphText = many ? String(pins.count) : nil
        view.glyphImage = many ? nil : UIImage(systemName: pins[0].point.photos.isEmpty ? "flag.fill" : "camera.fill")
        view.accessibilityLabel = many ? L10n.ui("沿途标记（{1}）", "\(pins.count)") : pins[0].point.name
        view.displayPriority = .defaultHigh
        return view
    }
}
