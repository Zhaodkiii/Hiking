import SwiftUI
import MapKit

/// Local-only presentation data. A photo without an anchor stays in the album.
struct HikingReplayStop {
    let coordinate: CLLocationCoordinate2D
    let distance: Double
    let photo: URL?
    var group: [URL] = []
    let symbol: String
    let title: String

    static func make(path: HikingReplayPath, points: [HikingWaypoint],
                     source: HikingLocalPublication?) -> [Self] {
        guard !path.trimmed else { return [] }
        let photos = source?.photos ?? []
        let attached = Dictionary(grouping: photos, by: \.waypointID)
        var result = points.map { point in
            let group = UUID(uuidString: point.id).flatMap { attached[$0]?.compactMap(\.localURL) } ?? []
            let urls = group.isEmpty ? point.photoURLs : group
            let photo = urls.first
            let coordinate = HikingCoordinates.mapPoint(point.coordinate)
            let meters = point.distanceMeters ?? (photo == nil ? nil : path.photoDistance(at: coordinate))
            return Self(coordinate: coordinate, distance: meters ?? -1,
                        photo: photo, group: urls, symbol: point.symbol, title: point.title)
        }
        if let source {
            for item in photos where item.waypointID == nil {
                guard let segment = item.segmentID, let offset = item.offsetMM, let url = item.localURL,
                      let meters = source.path.position(segment: segment, offsetMM: offset),
                      source.path.length > 0 else { continue }
                let fraction = meters / source.path.length
                result.append(Self(coordinate: path.frame(at: fraction).coordinate,
                                   distance: fraction * path.length, photo: url,
                                   symbol: "photo", title: item.title))
            }
        }
        return result.sorted { $0.distance < $1.distance }
    }
}

struct HikingReplayView: View {
    let path: HikingReplayPath
    let record: HikingSavedRecord
    let title: String
    var stops: [HikingReplayStop] = []
    var visibility: AnyView? = nil
    var onFinish: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scene
    @State private var playhead = 0.0
    @State private var ending = false
    @State private var completed = false

    var body: some View {
        let position = path.position(at: playhead)
        let progress = ending ? 1 : position.progress
        let overview = ending || reduced
        ZStack {
            HikingReplayMap(path: path, progress: progress, overview: overview,
                            reduceMotion: reduced, satellite: true, resting: overview || position.summit,
                            pullingBack: overview ? 1 : 0, scrubbing: false,
                            opening: min(1, playhead / 1.25), summit: position.summit, stops: stops)
            if !overview {
                VStack(alignment: .leading) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(L10n.ui("徒步已完成"), systemImage: "checkmark.circle.fill").font(.title3.bold())
                            visibility
                        }
                        Spacer()
                        Button(L10n.ui("跳过")) { ending = true }
                            .font(.headline).padding(.horizontal, 18).frame(minHeight: 44)
                            .background(.black.opacity(0.55), in: Capsule())
                            .accessibilityIdentifier("completed.skipReplay")
                    }
                    .padding(18).background(LinearGradient(colors: [.black.opacity(0.75), .clear],
                                                            startPoint: .top, endPoint: .bottom))
                    Spacer()
                    VStack(alignment: .leading) {
                        Text(title).font(.headline).lineLimit(1)
                        HStack(alignment: .firstTextBaseline) {
                            Text(String(format: "%.2f", path.length * progress / 1000))
                                .font(.system(size: 36, weight: .bold, design: .rounded))
                            Text("km").font(.headline)
                            Spacer()
                            if let altitude = path.frame(at: progress).altitude {
                                Label("\(Int(altitude.rounded())) m", systemImage: "mountain.2.fill")
                            }
                        }.monospacedDigit()
                    }
                    .padding(22).padding(.top, 24)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.86)], startPoint: .top, endPoint: .bottom))
                }.foregroundStyle(.white)
            }
        }
        .background(.black)
        .task(id: scene) {
            guard scene == .active, !completed else { return }
            let clock = ContinuousClock()
            var last = clock.now
            while !ending && !reduced {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                let now = clock.now
                let delta = last.duration(to: now).components
                last = now
                let dt = Double(delta.seconds) + Double(delta.attoseconds) * 1e-18
                let duration = min(25, max(15, path.duration))
                // The scene task restarts after backgrounding. Count actual foreground
                // time so a slow tile load cannot stretch a short recap indefinitely.
                playhead += dt * (path.duration - path.closingDuration) / duration
                if playhead >= path.duration - path.closingDuration { ending = true }
            }
            if !reduced {
                do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            }
            guard !Task.isCancelled, !completed else { return }
            completed = true
            onFinish()
        }
    }
}
