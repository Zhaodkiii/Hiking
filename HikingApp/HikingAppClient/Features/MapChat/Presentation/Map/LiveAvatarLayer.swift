import Combine
import MapKit
import SceneKit
import SwiftUI

private let fallbackMarker = UIImage(systemName: "person.crop.circle.fill")?
    .withTintColor(UIColor(Color.trailPrimary), renderingMode: .alwaysOriginal)

struct LivePerson: Identifiable {
    let id: String // 本次共享会话 ID，非跨房间用户 ID
    let author: ChatAuthor
    var name: String { isMine ? L10n.ui("我") : author.name }
    let area: String
    var coordinate: CLLocationCoordinate2D
    let sampledAt: Date
    let expiresAt: Date
    var sourceRoomID: String? = nil
    var isMine = false
    var outing: OutingPerson? = nil
    var look: TrailLook? = nil
    var team: PersonTeam? = nil
    var teamOnly = false

    var outfit: TrailLook {
        if let look = look ?? author.avatarLook { return look }
        // Stable across reuse, independent of whether a photo is configured.
        let index = author.id.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) % TrailLook.presets.count }
        return TrailLook.presets[index]
    }

    @MainActor var hiker: UIImage? { PlazaScene.mapMarker(for: outfit) ?? fallbackMarker }
}

final class LivePersonPin: NSObject, MKAnnotation {
    let id: String
    var showsHiker = false
    @objc dynamic var coordinate: CLLocationCoordinate2D
    init(_ person: LivePerson) {
        id = person.id
        coordinate = person.coordinate
    }
}

@MainActor
final class LiveAvatarView: MKAnnotationView {
    private var look: TrailLook?
    private let ring = CAShapeLayer()
    private var animatedLook: TrailLook?
    private(set) var characterView: SCNView?
    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        displayPriority = .required
        collisionMode = .rectangle
        isAccessibilityElement = true
        accessibilityTraits = .button
        isOpaque = false
        layer.insertSublayer(ring, at: 0)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic marker") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        NotificationCenter.default.removeObserver(self, name:UIAccessibility.reduceMotionStatusDidChangeNotification, object:nil)
        if window != nil {
            NotificationCenter.default.addObserver(self, selector:#selector(refreshAppearance),
                name:UIAccessibility.reduceMotionStatusDidChangeNotification, object:nil)
        }
        refreshAppearance()
    }

    private func retireCharacter() {
        characterView?.isPlaying = false
        characterView?.scene = nil
        characterView?.removeFromSuperview()
        characterView = nil
        animatedLook = nil
    }

    @objc func refreshAppearance() {
        let selected = (annotation as? LivePersonPin)?.showsHiker == true
        clusteringIdentifier = selected ? nil : "im.live.people"
        zPriority = selected ? .max : .defaultUnselected
        guard let look else { return }
        // Reserve a fixed hit area, using a cached still except for the selection.
        let animated = selected && window != nil && !UIAccessibility.isReduceMotionEnabled
        let side: CGFloat = selected ? 74 : 52
        image = animated ? nil : (PlazaScene.mapMarker(for: look) ?? fallbackMarker)
        bounds.size = CGSize(width: side, height: side)
        centerOffset = CGPoint(x: 0, y: -side * 0.415)
        let width: CGFloat = selected ? 54 : 26
        let height: CGFloat = selected ? 13 : 5
        let ground = CGRect(x: (side - width) / 2, y: side * 0.915 - height / 2, width: width, height: height)
        ring.path = UIBezierPath(ovalIn: ground).cgPath
        ring.fillColor = UIColor.black.withAlphaComponent(0.12).cgColor
        ring.strokeColor = selected ? UIColor(Color.outingGreen).cgColor : nil
        ring.lineWidth = 2
        if animated {
            if animatedLook != look {
                retireCharacter()
                let canvas = TrailCastStage.mapCanvas(for: look)
                canvas.frame = bounds
                canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                addSubview(canvas)
                characterView = canvas
                animatedLook = look
            }
        } else {
            retireCharacter()
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        retireCharacter()
        look = nil
        image = nil
        ring.path = nil
        accessibilityLabel = nil
        alpha = 1
    }

    func bind(_ person: LivePerson, now: Date) {
        let delayed = now.timeIntervalSince(person.sampledAt) > 75
        alpha = delayed ? 0.62 : 1
        accessibilityLabel = person.name + "，" + person.area + (delayed ? L10n.ui("，更新延迟") : "")
        guard look != person.outfit else { return }
        look = person.outfit
        refreshAppearance()
    }
}

/// A count always denotes people. No team affiliation is encoded on the map.
final class PeopleClusterView: MKAnnotationView {
    private var count = 0

    func configure(count: Int) {
        guard count != self.count else { return }
        self.count = count
        let label = L10n.ui("{1}人", "\(count)") as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.boldSystemFont(ofSize: 12),
            .foregroundColor: UIColor(Color.outingGreen)
        ]
        let text = label.size(withAttributes: attributes)
        let width = max(65, ceil(text.width) + 18)
        let size = CGSize(width: width, height: 68)
        let left = PlazaScene.mapMarker(for: TrailLook.presets[0]) ?? fallbackMarker
        let right = PlazaScene.mapMarker(for: TrailLook.presets[1]) ?? fallbackMarker
        image = UIGraphicsImageRenderer(size: size).image { context in
            let mid = width / 2
            left?.draw(in: CGRect(x: mid - 34, y: 23, width: 44, height: 44))
            right?.draw(in: CGRect(x: mid - 10, y: 23, width: 44, height: 44))
            let rect = CGRect(x: mid - text.width / 2 - 6, y: 2, width: text.width + 12, height: 20)
            context.cgContext.setShadow(offset: CGSize(width: 0, height: 1), blur: 3,
                                        color: UIColor.black.withAlphaComponent(0.19).cgColor)
            UIColor.white.setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: 10).fill()
            context.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
            label.draw(at: CGPoint(x: mid - text.width / 2, y: rect.midY - text.height / 2),
                       withAttributes: attributes)
        }
        centerOffset = CGPoint(x: 0, y: -30)
        displayPriority = .required
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = L10n.ui("附近共 {1} 人，查看名单", "\(count)")
    }
}

@MainActor
final class LiveAvatarLayer: ObservableObject {
    let hike = LiveHikeInspector()
    private var pins: [String: LivePersonPin] = [:]
    private var people: [String: LivePerson] = [:]
    @Published private(set) var selection: [LivePerson] = [] {
        didSet {
            if selection.isEmpty && !oldValue.isEmpty { hike.selectAvatar(nil); hike.clear() }
        }
    }

    // 传完整可见快照，不能把单个增量事件当全量。倒序事件由上游先排除。
    func apply(_ snapshot: [LivePerson], on map: MKMapView, now: Date) {
        guard !snapshot.isEmpty || !pins.isEmpty || !selection.isEmpty else { return }
        people = Dictionary(snapshot.filter {
            $0.expiresAt > now
        }.map { ($0.id, $0) }, uniquingKeysWith: { $0.sampledAt >= $1.sampledAt ? $0 : $1 })
        if !selection.isEmpty {
            let refreshed = selection.compactMap { people[$0.id] }
            if refreshed.count != selection.count ||
                zip(refreshed, selection).contains(where: { $0.0.sampledAt != $0.1.sampledAt || $0.0.author != $0.1.author || $0.0.look != $0.1.look || $0.0.team != $0.1.team || $0.0.outing?.revision != $0.1.outing?.revision || $0.0.outing?.id != $0.1.outing?.id }) {
                let selected = selection.map(\.id)
                Task { @MainActor [weak self] in
                    guard let self, self.selection.map(\.id) == selected else { return }
                    self.selection = selected.compactMap { self.people[$0] }
                }
            }
        }
        let removed = Set(pins.keys).subtracting(people.keys).compactMap { pins.removeValue(forKey: $0) }
        if !removed.isEmpty { map.removeAnnotations(removed) }
        var added: [LivePersonPin] = []
        for person in people.values {
            if let pin = pins[person.id] {
                let point = person.coordinate
                if pin.coordinate.latitude != point.latitude || pin.coordinate.longitude != point.longitude {
                    pin.coordinate = point
                }
                (map.view(for: pin) as? LiveAvatarView)?.bind(person, now: now)
            } else {
                let pin = LivePersonPin(person)
                pin.showsHiker = hike.avatarID == person.id
                pins[person.id] = pin
                added.append(pin)
            }
        }
        if !added.isEmpty { map.addAnnotations(added) }
        if let id = hike.avatarID { hike.updateLocation(pins[id]?.coordinate) }
    }

    func detach(from map: MKMapView) {
        guard hike.map === map else { return }
        map.removeAnnotations(Array(pins.values))
        pins.removeAll()
        hike.detach(from: map)
    }

    private func members(_ cluster: MKClusterAnnotation) -> [LivePersonPin]? {
        guard let values = cluster.memberAnnotations as? [LivePersonPin], !values.isEmpty else { return nil }
        return values
    }

    func view(for annotation: MKAnnotation, on map: MKMapView) -> MKAnnotationView? {
        if let pin = annotation as? LivePersonPin, let person = people[pin.id] {
            let key = "im.live.avatar"
            let view = (map.dequeueReusableAnnotationView(withIdentifier: key) as? LiveAvatarView)
                ?? LiveAvatarView(annotation: pin, reuseIdentifier: key)
            view.annotation = pin
            view.bind(person, now: Date())
            return view
        }
        guard let cluster = annotation as? MKClusterAnnotation, let group = members(cluster) else { return nil }
        let key = "im.live.cluster"
        let marker = (map.dequeueReusableAnnotationView(withIdentifier: key) as? PeopleClusterView)
            ?? PeopleClusterView(annotation: cluster, reuseIdentifier: key)
        marker.annotation = cluster
        marker.configure(count: group.count)
        return marker
    }

    func select(_ annotation: MKAnnotation, on map: MKMapView) -> Bool {
        let ids: [String]
        if let pin = annotation as? LivePersonPin { ids = [pin.id] }
        else if let cluster = annotation as? MKClusterAnnotation, let group = members(cluster) {
            ids = group.map(\.id)
        } else { return false }
        selection = Set(ids).compactMap { people[$0] }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        map.deselectAnnotation(annotation, animated: false)
        return true
    }

    func show(_ snapshot: [LivePerson]) { selection = snapshot }
    func dismiss() { selection = [] }
}

// 由父级使用 .sheet(isPresented:) 呈现，关闭时调用 layer.dismiss()。
struct LivePeopleSheet: View {
    @ObservedObject var layer: LiveAvatarLayer
    let reply: (LivePerson) -> Void
    let openProfile: (LivePerson) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(layer.selection) { person in
                HStack {
                    if let image = person.hiker { Image(uiImage: image).resizable().frame(width: 48, height: 48) }
                    if person.isMine {
                        Label(L10n.ui("我 · 正在共享精确位置"), systemImage: "location.fill").foregroundStyle(.green)
                    } else {
                        Button { openProfile(person) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(person.name).font(.headline)
                                Text(person.area).font(.subheadline)
                                Text(person.sampledAt, style: .relative).font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button(L10n.ui("群内回复")) { reply(person) }
                    }
                }
                .buttonStyle(.borderless)
            }
            .navigationTitle(layer.selection.count == 1 ? L10n.ui("公开位置") : L10n.ui("附近 {1} 人", "\(layer.selection.count)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L10n.ui("关闭")) { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onChange(of: layer.selection.isEmpty) { _, empty in
            if empty { dismiss() }
        }
    }
}

extension LivePerson {
    init(avatar row: ChatAvatar) throws {
        self.init(id: row.id, author: row.author, area: row.label,
                  coordinate: .init(latitude: row.center.lat, longitude: row.center.lon),
                  sampledAt: try ChatWire.date(row.sampledAt), expiresAt: try ChatWire.date(row.expiresAt),
                  outing: row.outing, look: row.look, team: row.team)
    }
}
