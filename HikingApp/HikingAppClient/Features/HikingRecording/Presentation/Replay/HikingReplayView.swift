import SwiftUI
import MapKit
import AudioToolbox

// Short cuts of the project's own V8 foley. System sounds respect the silent switch
// and do not reconfigure the audio session used by recording or navigation.
@MainActor enum RecapSounds {
    private static let ids: [String: SystemSoundID] = {
        var sounds: [String: SystemSoundID] = [:]
        for name in ["step", "snap", "ping"] {
            guard let url = Bundle.main.url(forResource: "Recap-" + name, withExtension: "wav") else { continue }
            var id: SystemSoundID = 0
            if AudioServicesCreateSystemSoundID(url as CFURL, &id) == noErr { sounds[name] = id }
        }
        return sounds
    }()

    static func play(_ name: String) {
        if let id = ids[name] { AudioServicesPlaySystemSound(id) }
    }
}


/// Local-only presentation data. A photo without an anchor stays in the album.
struct HikingReplayStop {
    let coordinate: CLLocationCoordinate2D
    var distance: Double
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

/// Use route time for the walk, wall time for stills. Only the foreground clock advances.
struct HikingRecapTimeline {
    let path: HikingReplayPath
    let walk: Double
    let highlights: [(at: Double, url: URL)]
    let displayStops: [HikingReplayStop]
    static let photoDuration = 2.65
    var hold: Double { Self.photoDuration }
    static let shutter = 0.92
    var arrival: Double { walk + Double(highlights.count) * hold }
    var duration: Double { arrival + 1.35 }

    init(path: HikingReplayPath, stops: [HikingReplayStop]) {
        self.path = path
        let seconds = min(10.5, max(8, path.duration * 0.51))
        walk = seconds
        // Keep the opening and finish uninterrupted. Prefer real mid-route stops.
        let candidates = stops.indices.filter {
            stops[$0].photo != nil && (0...path.length).contains(stops[$0].distance)
        }
        let halfway = path.length * 0.5
        let middle = candidates.filter { abs(stops[$0].distance - halfway) <= path.length * 0.20 }
        var presentation = stops
        var picks: [(at: Double, url: URL)] = []
        if let primary = candidates.min(by: {
            abs(stops[$0].distance - halfway) < abs(stops[$1].distance - halfway)
        }), let url = stops[primary].photo {
            func cue(_ distance: Double) -> Double {
                path.seconds(at: distance / path.length) / (path.duration - path.closingDuration) * seconds
            }
            if middle.isEmpty {
                // Adjust only the reveal cue. Keep the original coordinate and stored mileage.
                picks.append((cue(halfway), url))
                if stops[primary].distance < halfway {
                    presentation[primary].distance = halfway
                    presentation.sort { $0.distance < $1.distance }
                }
            } else {
                let first = cue(stops[primary].distance)
                picks.append((first, url))
                for index in middle {
                    guard let other = stops[index].photo, other != url else { continue }
                    let next = cue(stops[index].distance)
                    guard abs(next - first) >= seconds * 0.3 else { continue }
                    picks.append((next, other))
                    break
                }
            }
        }
        highlights = picks.sorted { $0.at < $1.at }
        displayStops = presentation
    }

    func frame(_ elapsed: Double) -> (progress: Double, resting: Bool, photo: URL?, poseTime: Double?, celebration: Double) {
        var time = elapsed
        var poseTime: Double?
        var photo: URL?
        for highlight in highlights {
            if time < highlight.at { break }
            if time < highlight.at + hold {
                let age = time - highlight.at
                poseTime = age
                time = highlight.at
                if age >= Self.shutter && age < hold - 0.26 { photo = highlight.url }
                break
            }
            time -= hold
        }
        let position = path.position(at: min(1, time / walk) * (path.duration - path.closingDuration))
        return (elapsed >= arrival ? 1 : position.progress, position.summit || poseTime != nil,
                photo, poseTime, min(1, max(0, (elapsed - arrival) / 1.35)))
    }
}

struct HikingReplayView: View {
    let path: HikingReplayPath
    let record: HikingSavedRecord
    var stops: [HikingReplayStop] = []
    var detailReady = false
    var safeInsets = EdgeInsets()
    var onFinish: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scene
    @Environment(\.destinationAPI) private var api
    @State private var playhead = 0.0
    @State private var preparedTimeline: HikingRecapTimeline?
    @State private var completed = false
    @State private var dismissed = false
    @State private var cheerTime = 0.0
    @AppStorage("hike.recap.sound") private var sound = true
    @State private var look: TrailLook?
    private let green = Color(red: 0.01, green: 0.32, blue: 0.22)
    private var overview: Bool { completed || dismissed || reduced }
    var body: some View {
        let timeline = preparedTimeline ?? HikingRecapTimeline(path: path, stops: stops)
        let frame = timeline.frame(playhead)
        let progress = overview ? 1 : frame.progress
        HikingReplayMap(path: path, progress: progress, overview: overview,
                        look: look ?? TrailLook.local(api), celebration: overview ? 1 : frame.celebration, cheerTime: cheerTime,
                        sound: sound && scene == .active, resting: overview || frame.resting,
                        poseTime: overview ? nil : frame.poseTime, photo: overview ? nil : frame.photo,
                        stops: timeline.displayStops, highlights: timeline.highlights.map(\.url))
        .overlay {
            if !overview { playback(progress: progress) }
        }
        .background(.background)
        .foregroundStyle(green)
        .environment(\.colorScheme, .light)
        .task(id: scene == .active && !overview) {
            guard scene == .active, !overview else { return }
            preparedTimeline = timeline
            look = TrailLook.local(api)
            let clock = ContinuousClock()
            let start = clock.now
            let offset = playhead
            while !overview {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                guard !overview, !Task.isCancelled else { return }
                let delta = start.duration(to: clock.now).components
                playhead = offset + Double(delta.seconds) + Double(delta.attoseconds) / 1e18
                if playhead >= timeline.duration {
                    withAnimation(.easeOut(duration: 0.22)) { completed = true }
                }
            }
        }
        // Leave the complete route visible for one beat, only while in the foreground.
        .task(id: completed && !dismissed && scene == .active) {
            guard completed, !dismissed, scene == .active else { return }
            do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
            guard !Task.isCancelled else { return }
            finish()
        }
        // Start only once the parent has finished shrinking the map. Skipping stays instant.
        .task(id: detailReady && completed && !reduced && scene == .active) {
            guard detailReady, completed, !reduced, scene == .active else { return }
            let clock = ContinuousClock()
            let start = clock.now
            let offset = cheerTime
            while cheerTime < 1.65 {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                let delta = start.duration(to: clock.now).components
                cheerTime = min(1.65, offset + Double(delta.seconds) + Double(delta.attoseconds) / 1e18)
            }
        }
        .onChange(of: frame.photo) { _, photo in
            if sound && !overview && photo != nil { RecapSounds.play("snap") }
        }
        .onChange(of: completed) { _, arrived in
            if arrived && sound && !dismissed { RecapSounds.play("ping") }
        }
        .onChange(of: reduced, initial: true) { _, enabled in if enabled { finish() } }
    }

    private func finish() {
        guard !dismissed else { return }
        dismissed = true
        onFinish()
    }

    private func playback(progress: Double) -> some View {
        VStack {
            HStack {
                Label(L10n.ui("徒步已保存"), systemImage: "checkmark.circle.fill")
                Spacer()
                Button { sound.toggle() } label: {
                    Image(systemName: sound ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .frame(width: 44, height: 44)
                }.accessibilityLabel(L10n.ui("回放音效"))
                .accessibilityValue(sound ? L10n.ui("开启") : L10n.ui("关闭"))
                Button(action: finish) { Text(L10n.ui("跳过")).frame(minWidth: 44, minHeight: 44) }
                    .accessibilityIdentifier("completed.skipReplay")
            }
            .font(.headline)
            .padding(.horizontal, 18).frame(minHeight: 48)
            .background(.regularMaterial, in: Capsule())
            Spacer()
            HStack(spacing: 16) {
                Text(String(format: "%.2f km", record.distanceMeters * progress / 1000))
                    .font(.system(size: 25, weight: .bold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.65).layoutPriority(1)
                if path.profile.count > 1 {
                    elevation(progress).frame(height: 34)
                } else {
                    ProgressView(value: progress).tint(green)
                }
            }
            .padding(18).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
        }
        .padding(.horizontal, 14)
        .padding(.top, max(12, safeInsets.top + 6))
        .padding(.bottom, max(32, safeInsets.bottom + 12))
    }

    private func elevation(_ progress: Double) -> some View {
        Canvas { context, size in
            var line = Path()
            var cursor: CGPoint?
            let x = size.width * progress
            for sample in path.profile {
                let point = CGPoint(x: sample.fraction * size.width, y: (1 - sample.height) * size.height)
                if sample.startsLine { line.move(to: point) }
                else {
                    if let last = line.currentPoint, last.x <= x, point.x >= x, point.x > last.x {
                        cursor = CGPoint(x: x, y: last.y + (point.y - last.y) * (x - last.x) / (point.x - last.x))
                    }
                    line.addLine(to: point)
                }
            }
            context.stroke(line, with: .color(.gray.opacity(0.45)), lineWidth: 2)
            context.drawLayer { layer in
                layer.clip(to: Path(CGRect(x: 0, y: -2, width: x, height: size.height + 4)))
                layer.stroke(line, with: .color(green), lineWidth: 2.5)
            }
            if let cursor {
                context.fill(Path(ellipseIn: CGRect(x: x - 5, y: cursor.y - 5, width: 10, height: 10)), with: .color(.orange))
            }
        }
        .accessibilityHidden(true)
    }
}
