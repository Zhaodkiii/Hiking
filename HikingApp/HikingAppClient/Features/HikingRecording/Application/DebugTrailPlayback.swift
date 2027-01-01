#if DEBUG
import CoreLocation
import SwiftUI

/// A cursor across ordered route segments. Positions are measured in metres, not vertex indices.
struct DebugTrailPlayback {
    let vertices: [CLLocationCoordinate2D]
    let distances: [Double]
    let starts: Set<Int>
    var breaks: Set<Int> = []
    let reference: String?
    var length: Double { distances.last ?? 0 }
    typealias Sample = HikingPublishedRoute.ElevationSample
    struct Fix {
        let coordinate: CLLocationCoordinate2D
        let altitude: Double?
    }
    private let profile: [[Sample]]
    private let scale: Double
    private let stops: [Double]
    private var nextStop = 0
    var metres = 0.0
    var index = 1
    var speed: Int
    var progress: Double { metres / length }

    init?(lines: [[CLLocationCoordinate2D]], reference: String?, speed: Int, profile: [[Sample]] = []) {
        var lengths: [Double] = []
        var selected: [CLLocationCoordinate2D] = []
        var boundaries: Set<Int> = []
        for line in lines where line.count > 1 && line.allSatisfy({ CLLocationCoordinate2DIsValid($0) }) {
            if !selected.isEmpty { boundaries.insert(selected.count) }
            lengths.append(lengths.last ?? 0)
            for (a, b) in zip(line, line.dropFirst()) {
                let d = CLLocation(latitude: a.latitude, longitude: a.longitude)
                    .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
                lengths.append((lengths.last ?? 0) + d)
            }
            selected.append(contentsOf: line)
        }
        guard (lengths.last ?? 0) > 0 else { return nil }
        self.profile = profile
        // Align published distances with Core Location's geodesic length, allowing for rounding.
        let total = lengths.last ?? 0
        let end = profile.last?.last?.distanceM ?? 0
        let ratio = end > 0 && abs(total - end) < total * 0.01 ? total / end : 1
        scale = ratio
        stops = profile.flatMap { $0.map { $0.distanceM * ratio } }.sorted()
        vertices = selected
        distances = lengths
        starts = boundaries
        self.reference = reference
        self.speed = speed
    }

    private func altitude(at distance: Double, starting: Bool = false) -> Double? {
        let offset = distance / scale
        for i in profile.indices {
            let run = profile[starting ? profile.count - i - 1 : i]
            guard let first = run.first, let last = run.last,
                  offset >= first.distanceM - 0.001, offset <= last.distanceM + 0.001 else { continue }
            if offset <= first.distanceM { return first.altitudeM }
            guard let upper = run.firstIndex(where: { $0.distanceM >= offset }) else { return last.altitudeM }
            let a = run[upper - 1], b = run[upper]
            return a.altitudeM + (b.altitudeM - a.altitudeM) * (offset - a.distanceM) / (b.distanceM - a.distanceM)
        }
        return nil
    }

    mutating func advance(seconds: Double) -> [Fix] {
        let before = metres
        metres = min(length, metres + max(0, seconds) * Double(speed))
        breaks = []
        var path: [Fix] = []
        // Include profile peaks even when one accelerated tick crosses several of them.
        var cursor = before
        repeat {
            while nextStop < stops.count, stops[nextStop] <= cursor { nextStop += 1 }
            let stop = nextStop < stops.count ? stops[nextStop] : metres
            let step = profile.isEmpty ? metres : cursor + 5
            cursor = min(metres, stop, step)
            var landed = false
            while index < vertices.count && distances[index] <= cursor {
                let starting = starts.contains(index)
                if starting { breaks.insert(path.count) }
                path.append(Fix(coordinate: vertices[index], altitude: altitude(at: distances[index], starting: starting)))
                landed = distances[index] == cursor
                index += 1
            }
            if index < vertices.count && !landed {
                let t = (cursor - distances[index-1]) / (distances[index] - distances[index-1])
                let a = vertices[index-1], b = vertices[index]
                let point = CLLocationCoordinate2D(latitude: a.latitude + (b.latitude-a.latitude)*t,
                                                   longitude: a.longitude + (b.longitude-a.longitude)*t)
                path.append(Fix(coordinate: point, altitude: altitude(at: cursor)))
            }
        } while cursor < metres
        return path
    }
}

struct DebugTrailMenu: View {
    @ObservedObject var session: HikingRecordingSession
    @Environment(ChatRuntime.self) private var runtime
    @State private var preparing = false
    @State private var failure: String?

    private func start(_ rate: Int) {
        guard !preparing, let version = session.debugTeamRouteVersion else { return }
        preparing = true
        Task { @MainActor in
            defer { preparing = false }
            do {
                if !session.canPlayTeamTrail {
                    try await session.liveInteraction.followTeamRoute(version, recording: session, api: runtime.destinationAPI)
                }
                // References saved before elevation support only contain the geometry.
                var profile = session.publishedReference?.elevationProfile
                if profile == nil, session.debugPlayback == nil, session.liveInteraction.team.team?.teamOnly != true {
                    profile = await runtime.destinationAPI.routePreview(versionID: version)?.elevationProfile
                }
                guard session.debugTeamRouteVersion == version else { throw ChatFailure.stale }
                session.playDebugTrail(speed: rate, profile: profile)
            } catch { failure = error.localizedDescription }
        }
    }

    var body: some View {
        Menu {
            if let run = session.debugPlayback {
                Text("已走 \(Int(run.metres)) / \(Int(run.length)) m")
                Text(session.liveInteraction.team.sharing ? "队内位置共享中" : "开启队内共享后队友可看到你的位置")
            }
            ForEach([1, 5, 10, 30, 60], id: \.self) { rate in
                Button("沿线路模拟 · \(rate)×") { start(rate) }
            }
            if session.debugPlayback != nil {
                Button("暂停模拟") { session.pause() }
                Button("结束模拟并暂停记录", role: .destructive) { session.stopDebugTrail() }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "figure.hiking")
                if let run = session.debugPlayback {
                    Text(verbatim: "\(run.speed)× \(Int(run.progress * 100))%").monospacedDigit()
                } else if preparing { ProgressView() } else { Text("模拟") }
            }.font(.caption.bold()).padding(.horizontal, 9).frame(height: 44)
                .glassEffect(.regular.interactive(), in: .capsule)
        }
        .disabled(preparing)
        .alert("队伍线路不可用", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好") { failure = nil }
        } message: { Text(verbatim: failure ?? "") }
        .accessibilityIdentifier("recording.debugPlayback")
    }
}
#endif
