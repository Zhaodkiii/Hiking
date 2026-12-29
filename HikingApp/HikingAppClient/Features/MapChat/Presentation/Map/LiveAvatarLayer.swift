import Combine
import MapKit
import SceneKit
import SwiftUI

struct LivePerson: Identifiable {
    let id: String // 本次共享会话 ID，非跨房间用户 ID
    let author: ChatAuthor
    var name: String { isMine ? L10n.ui("我") : author.name }
    let area: String
    let coordinate: CLLocationCoordinate2D
    let avatarRevision: String
    let sampledAt: Date
    let expiresAt: Date
    var isMine = false
    var outing: OutingPerson? = nil
    var look: TrailLook? = nil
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
    typealias Loader = @MainActor (LivePerson) async -> UIImage?
    private var request: Task<Void, Never>?
    private var boundID: String?
    private var revision: String?
    private var portrait: UIImage?
    private var look: TrailLook?
    // KayKit Adventurers, Rogue by Kay Lousberg (CC0), adapted and rendered in Blender.
    private static let hiker = UIImage(named: "LiveHiker")

    private var animatedLook: TrailLook?
    private(set) var characterView: SCNView?
    private static let pinSize = CGSize(width: 74, height: 74)
    private static let footprint = UIGraphicsImageRenderer(size: pinSize).image { context in
        let cg = context.cgContext
        cg.setShadow(offset: .zero, blur: 4, color: UIColor.black.withAlphaComponent(0.28).cgColor)
        cg.setFillColor(UIColor.black.withAlphaComponent(0.17).cgColor)
        cg.fillEllipse(in: CGRect(x: 18, y: 64, width: 38, height: 5))
    }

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
        // Only the selected, visible annotation owns a running SceneKit surface.
        if selected, window != nil, !UIAccessibility.isReduceMotionEnabled {
            let model = look ?? TrailLook(hair: 2, hat: 1, coat: 3, gear: 2)
            if model != animatedLook {
                retireCharacter()
                image = Self.footprint
                let canvas = TrailCastStage.mapCanvas(for: model)
                canvas.frame = bounds
                canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                addSubview(canvas)
                characterView = canvas
                animatedLook = model
            }
            centerOffset = CGPoint(x: 0, y: -30)
        } else {
            retireCharacter()
            image = selected ? (look.flatMap { PlazaScene.mapMarker(for: $0) } ?? Self.hiker) : portrait
            centerOffset = CGPoint(x: 0, y: selected ? -30 : -26)
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        retireCharacter()
        request?.cancel()
        request = nil
        portrait = nil
        look = nil
        image = nil
        boundID = nil
        revision = nil
        accessibilityLabel = nil
        alpha = 1
    }

    func bind(_ person: LivePerson, now: Date, load: @escaping Loader) {
        displayPriority = .required
        collisionMode = .rectangle
        canShowCallout = false
        isAccessibilityElement = true
        let delayed = now.timeIntervalSince(person.sampledAt) > 75
        alpha = delayed ? 0.62 : 1
        accessibilityLabel = person.name + "，" + person.area + (delayed ? L10n.ui("，更新延迟") : "")
        let resolved = person.look ?? person.author.avatarLook
        let changed = look != resolved
        look = resolved
        guard changed || boundID != person.id || revision != person.avatarRevision else {
            return
        }
        request?.cancel()
        boundID = person.id
        revision = person.avatarRevision
        let automatic = person.author.avatarUrl == nil ? person.author.avatarLook.flatMap(TrailCastStage.portraitImage) : nil
        portrait = Self.frameImage(automatic, person: person)
        refreshAppearance()
        request = Task { [weak self] in
            let avatar = await load(person)
            guard !Task.isCancelled, let self,
                  self.boundID == person.id, self.revision == person.avatarRevision,
                  (self.annotation as? LivePersonPin)?.id == person.id else { return }
            if avatar == nil && person.author.avatarUrl != nil { self.revision = nil }
            self.portrait = Self.frameImage(avatar ?? automatic, person: person)
            self.refreshAppearance()
        }
    }

    private static func frameImage(_ photo: UIImage?, person: LivePerson) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 46, height: 52)).image { _ in
            (person.isMine ? UIColor.systemGreen : UIColor.systemBackground).setFill()
            let body = UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: 46, height: 46), cornerRadius: 23)
            body.fill()
            let tip = UIBezierPath()
            tip.move(to: CGPoint(x: 16, y: 45))
            tip.addLine(to: CGPoint(x: 23, y: 52))
            tip.addLine(to: CGPoint(x: 30, y: 45))
            tip.fill()
            let rect = CGRect(x: 3, y: 3, width: 40, height: 40)
            UIBezierPath(roundedRect: rect, cornerRadius: 20).addClip()
            UIColor(red: 0.82, green: 0.95, blue: 0.88, alpha: 1).setFill()
            UIRectFill(rect)
            guard let photo, min(photo.size.width, photo.size.height) > 0 else {
                let text = String(person.name.prefix(2)) as NSString
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.boldSystemFont(ofSize: 14), .foregroundColor: UIColor(red: 0.01, green: 0.31, blue: 0.21, alpha: 1)
                ]
                let size = text.size(withAttributes: attributes)
                text.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2),
                          withAttributes: attributes)
                return
            }
            let scale = 40 / min(photo.size.width, photo.size.height)
            let w = photo.size.width * scale, h = photo.size.height * scale
            photo.draw(in: CGRect(x: 23 - w / 2, y: 23 - h / 2, width: w, height: h))
        }
    }
}

@MainActor
final class LiveAvatarLayer: ObservableObject {
    let hike = LiveHikeInspector()
    private var pins: [String: LivePersonPin] = [:]
    private var people: [String: LivePerson] = [:]
    private let load: LiveAvatarView.Loader
    @Published private(set) var selection: [LivePerson] = [] {
        didSet {
            if selection.isEmpty && !oldValue.isEmpty { hike.selectAvatar(nil); hike.clear() }
        }
    }
    init(load: @escaping LiveAvatarView.Loader) { self.load = load }

    // 传完整可见快照，不能把单个增量事件当全量。倒序事件由上游先排除。
    func apply(_ snapshot: [LivePerson], on map: MKMapView, now: Date, inspector: LiveHikeInspector? = nil) {
        let detail = inspector ?? hike
        people = Dictionary(snapshot.filter {
            $0.expiresAt > now
        }.map { ($0.id, $0) }, uniquingKeysWith: { $0.sampledAt >= $1.sampledAt ? $0 : $1 })
        if !selection.isEmpty {
            let refreshed = selection.compactMap { people[$0.id] }
            if refreshed.count != selection.count ||
                zip(refreshed, selection).contains(where: { $0.0.sampledAt != $0.1.sampledAt || $0.0.author != $0.1.author || $0.0.look != $0.1.look || $0.0.outing?.revision != $0.1.outing?.revision || $0.0.outing?.id != $0.1.outing?.id }) {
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
                (map.view(for: pin) as? LiveAvatarView)?.bind(person, now: now, load: load)
            } else {
                let pin = LivePersonPin(person)
                pin.showsHiker = detail.avatarID == person.id
                pins[person.id] = pin
                added.append(pin)
            }
        }
        if !added.isEmpty { map.addAnnotations(added) }
        if let id = detail.avatarID { detail.updateLocation(pins[id]?.coordinate) }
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
            view.bind(person, now: Date(), load: load)
            return view
        }
        guard let cluster = annotation as? MKClusterAnnotation, let group = members(cluster) else { return nil }
        let key = "im.live.cluster"
        let marker = (map.dequeueReusableAnnotationView(withIdentifier: key) as? MKMarkerAnnotationView)
            ?? MKMarkerAnnotationView(annotation: cluster, reuseIdentifier: key)
        marker.annotation = cluster
        marker.clusteringIdentifier = nil
        marker.canShowCallout = false
        marker.markerTintColor = .systemGreen
        marker.glyphText = String(group.count)
        marker.titleVisibility = .hidden
        marker.subtitleVisibility = .hidden
        marker.accessibilityLabel = L10n.ui("附近共 {1} 人，查看名单", "\(group.count)")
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
                    ChatPortrait(name: person.name, url: person.author.avatarUrl, look: person.author.avatarLook)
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
                  avatarRevision: row.author.avatarRevision ?? row.author.avatarUrl ?? "",
                  sampledAt: try ChatWire.date(row.sampledAt), expiresAt: try ChatWire.date(row.expiresAt),
                  outing: row.outing, look: row.look)
    }
}
