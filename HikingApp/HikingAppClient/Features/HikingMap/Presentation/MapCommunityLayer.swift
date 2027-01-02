import MapKit
import SwiftUI

extension LiveAvatarLayer {
    /// Both maps share these pins, their selection and the inspector. The user
    /// is represented by the map's own GPS indicator, never by a second person.
    func updatePeople(_ people: [LivePerson], on map: MKMapView, now: Date, offline: Bool = false) {
        hike.map = map
        hike.offline = offline
        let pins = people.compactMap { person -> LivePerson? in
            guard !person.isMine else { return nil }
            var pin = person
            pin.coordinate = HikingCoordinates.display(person.coordinate, mapInput: offline ? .wgs84 : .gcj02)
            return pin
        }
        apply(pins, on: map, now: now)
    }

    static func isBackground(_ touch: UITouch) -> Bool {
        var view = touch.view
        while let current = view {
            if current is MKAnnotationView || current is UIControl { return false }
            view = current.superview
        }
        return true
    }
}

struct MapPresenceHost: ViewModifier {
    let live: RecordingLiveSession
    var enabled = true
    var receive: (([LivePerson], Date) -> Void)?
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.scenePhase) private var scene
    @Environment(\.recordingMapPresented) private var covered

    func body(content: Content) -> some View {
        let suspended = covered || runtime.realtimeSuspended
        content
            .onChange(of: live.sharing.warning) { _, warning in
                if let warning, !live.showingChat { live.notice = warning; live.sharing.warning = nil }
            }
            .onChange(of: live.room?.revision) { live.sharing.stop() }
            .onChange(of: scene) { if scene == .background { live.sharing.stop() } }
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
