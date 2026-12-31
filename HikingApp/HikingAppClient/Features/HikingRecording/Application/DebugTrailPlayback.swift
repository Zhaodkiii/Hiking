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
    var metres = 0.0
    var index = 1
    var speed: Int
    var progress: Double { metres / length }

    init?(lines: [[CLLocationCoordinate2D]], reference: String?, speed: Int) {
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
        vertices = selected
        distances = lengths
        starts = boundaries
        self.reference = reference
        self.speed = speed
    }

    mutating func advance(seconds: Double) -> [CLLocationCoordinate2D] {
        metres = min(length, metres + max(0, seconds) * Double(speed))
        breaks = []
        var path: [CLLocationCoordinate2D] = []
        while index < vertices.count && distances[index] <= metres {
            if starts.contains(index) { breaks.insert(path.count) }
            path.append(vertices[index])
            index += 1
        }
        if index < vertices.count && (path.isEmpty || metres > distances[index-1]) {
            let t = (metres - distances[index-1]) / (distances[index] - distances[index-1])
            let a = vertices[index-1], b = vertices[index]
            path.append(.init(latitude: a.latitude + (b.latitude-a.latitude)*t,
                              longitude: a.longitude + (b.longitude-a.longitude)*t))
        }
        return path
    }
}

struct DebugTrailMenu: View {
    @ObservedObject var session: HikingRecordingSession
    @Environment(ChatRuntime.self) private var runtime
    @State private var preparing = false
    @State private var failure: String?

    private func start(_ rate: Int) {
        guard !preparing, let version = session.liveInteraction.team.team?.routeVersionId else { return }
        preparing = true
        Task { @MainActor in
            defer { preparing = false }
            do {
                if !session.canPlayTeamTrail {
                    try await session.liveInteraction.followTeamRoute(version, recording: session, api: runtime.destinationAPI)
                }
                session.playDebugTrail(speed: rate)
            } catch { failure = error.localizedDescription }
        }
    }

    var body: some View {
        Menu {
            if let run = session.debugPlayback {
                Text("已走 \(Int(run.metres)) / \(Int(run.length)) m")
                Text(session.liveInteraction.team.sharing ? "队内位置共享中" : "开启队内位置共享后队员可跟随")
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
