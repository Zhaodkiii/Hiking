import MapKit
import SwiftUI

@MainActor final class MapCommunityLayer {
    let avatars: LiveAvatarLayer
    private var source: [LivePerson] = []
    private var onLive: (([LivePerson]) -> Void)?
    private var clockOffset: TimeInterval = 0

    init(avatars: LiveAvatarLayer) { self.avatars = avatars }

    func updatePeople(_ people: [LivePerson], on map: MKMapView, now: Date,
                      offline: Bool = false, inspector: LiveHikeInspector? = nil,
                      select: (([LivePerson]) -> Void)? = nil) {
        let detail = inspector ?? avatars.hike
        detail.map = map
        detail.offline = offline
        onLive = select
        clockOffset = now.timeIntervalSinceNow
        guard !people.isEmpty || !source.isEmpty else { return }
        source = people
        let pins = people.map { person in
            LivePerson(id: person.id, author: person.author, area: person.area,
                coordinate: HikingCoordinates.display(person.coordinate, mapInput: offline ? .wgs84 : .gcj02),
                avatarRevision: person.avatarRevision, sampledAt: person.sampledAt, expiresAt: person.expiresAt,
                isMine: person.isMine, outing: person.outing, look: person.look)
        }
        avatars.apply(pins, on: map, now: now, inspector: detail)
    }

    func select(_ annotation: MKAnnotation, on map: MKMapView) -> Bool {
        if let pin = annotation as? NearbyTeamPin {
            map.deselectAnnotation(pin, animated: false)
            let current = pin.teams.filter { $0.valid(at: Date()) }
            if !current.isEmpty { onNearby?(current) }
            return true
        }
        guard avatars.select(annotation, on: map) else { return false }
        if let onLive {
            let ids = Set(avatars.selection.map(\.id))
            avatars.dismiss()
            let now = Date().addingTimeInterval(clockOffset)
            let members = source.filter { ids.contains($0.id) && $0.expiresAt > now }
            if !members.isEmpty { onLive(members) }
        }
        return true
    }

    static func discoveryCenter(_ map: MKMapView, offline: Bool = false) -> CLLocationCoordinate2D? {
        let point = map.centerCoordinate
        guard !map.bounds.isEmpty, map.region.span.latitudeDelta > 0,
              map.region.span.latitudeDelta < 1, CLLocationCoordinate2DIsValid(point) else { return nil }
        return offline ? point : HikingCoordinates.fromMap(point)
    }

    func view(for annotation: MKAnnotation, on map: MKMapView) -> MKAnnotationView? {
        if let pin = annotation as? NearbyTeamPin {
            let key = "nearby-team"
            let marker = (map.dequeueReusableAnnotationView(withIdentifier: key) as? NearbyTeamMarker)
                ?? NearbyTeamMarker(annotation: pin, reuseIdentifier: key)
            marker.annotation = pin
            let first = pin.teams.count == 1 ? pin.teams.first : nil
            let detail = first?.locationAge(at: Date()) ?? (first?.locationSource == "member" ? L10n.ui("队员位置") : nil)
            marker.configure(title: pin.title, detail: detail)
            return marker
        }
        return avatars.view(for: annotation, on: map)
    }

    private var teamPins: [String: NearbyTeamPin] = [:]
    private var onNearby: (([NearbyTeam]) -> Void)?

    func updateTeams(_ teams: [NearbyTeam], on map: MKMapView, offline: Bool = false, select: (([NearbyTeam]) -> Void)?) {
        onNearby = select
        guard !teams.isEmpty || !teamPins.isEmpty else { return }
        // Several leaders can share one public grid cell. Keep one tappable marker for all of them.
        let groups = Dictionary(grouping: teams) { "\($0.lat),\($0.lon)" }
        for key in Array(teamPins.keys) where groups[key] == nil {
            if let pin = teamPins.removeValue(forKey: key) { map.removeAnnotation(pin) }
        }
        for (key, group) in groups {
            guard let first = group.first else { continue }
            let pin = teamPins[key] ?? NearbyTeamPin()
            pin.teams = group
            let suffix = first.locationAge(at: Date()) ?? (first.locationSource == "member" ? L10n.ui("队员位置") : nil)
            let title = group.count > 1 ? L10n.ui("{1} 支队伍", "\(group.count)") : first.title
            if pin.title != title {
                pin.title = title
            }
            (map.view(for: pin) as? NearbyTeamMarker)?.configure(title: title, detail: group.count == 1 ? suffix : nil)
            if teamPins[key] == nil {
                pin.coordinate = HikingCoordinates.display(.init(latitude: first.lat, longitude: first.lon), mapInput: offline ? .wgs84 : .gcj02)
                teamPins[key] = pin
                map.addAnnotation(pin)
            }
        }
    }

}

nonisolated final class NearbyTeamPin: MKPointAnnotation {
    var teams: [NearbyTeam] = []
}

private final class NearbyTeamMarker: MKAnnotationView {
    private let label = UILabel()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        displayPriority = .required
        collisionMode = .rectangle
        canShowCallout = false
        isAccessibilityElement = true
        accessibilityTraits = .button
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 2)
        let symbol = UIImageView(image: UIImage(systemName: "person.2.fill"))
        symbol.tintColor = .white
        symbol.contentMode = .scaleAspectFit
        symbol.frame = CGRect(x: 10, y: 8, width: 20, height: 18)
        label.font = .preferredFont(forTextStyle: .subheadline).withSize(14)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        bounds.size = CGSize(width: 100, height: 44)
        let pill = UIView()
        pill.backgroundColor = .systemIndigo
        pill.layer.cornerRadius = 17
        pill.layer.borderColor = UIColor.white.cgColor
        pill.layer.borderWidth = 1.5
        pill.isUserInteractionEnabled = false
        pill.addSubview(symbol)
        pill.addSubview(label)
        addSubview(pill)
        pill.frame = CGRect(x: 0, y: 5, width: 100, height: 34)
        pill.autoresizingMask = [.flexibleWidth]
    }

    required init?(coder: NSCoder) { fatalError("Programmatic annotation only") }

    func configure(title: String?, detail: String?) {
        label.numberOfLines = detail == nil ? 1 : 2
        label.text = [title, detail].compactMap { $0 }.joined(separator: "\n")
        accessibilityLabel = [L10n.ui("附近队伍"), title, detail].compactMap { $0 }.joined(separator: "，")
        let width = min(114, ceil(label.intrinsicContentSize.width))
        bounds.size = CGSize(width: width + 47, height: 44)
        label.frame = CGRect(x: 35, y: 0, width: width, height: 34)
    }
}

/// Both place maps and recording maps observe the same live room and expiry clock.
struct MapPresenceHost: ViewModifier {
    let live: RecordingLiveSession
    var enabled = true
    var receive: (([LivePerson], Date) -> Void)?
    @Environment(\.scenePhase) private var scene
    @Environment(\.recordingMapPresented) private var covered

    func body(content: Content) -> some View {
        let suspended = covered || scene == .background
        content
            .onChange(of: live.sharing.warning) { _, warning in
                if let warning, !live.showingChat { live.notice = warning; live.sharing.warning = nil }
            }
            .onChange(of: live.room?.revision) { live.sharing.stop() }
            .onChange(of: suspended) { if suspended { live.suspend() } }
            .task(id: "\(live.room?.id ?? "")-\(live.room?.revision ?? -1)-\(suspended)-\(enabled)") {
                guard !suspended, enabled, live.inPlace, live.room != nil else { return }
                guard live.canShareInPlace else {
                    live.suspend()
                    receive?([], live.locationTime)
                    return
                }
                await live.monitor(onPositions: receive)
            }
    }
}
