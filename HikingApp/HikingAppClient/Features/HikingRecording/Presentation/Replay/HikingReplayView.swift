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

/// Use route time for the walk, wall time for stills. Only the foreground clock advances.
struct HikingRecapTimeline {
    let path: HikingReplayPath
    let walk: Double
    let highlights: [(at: Double, url: URL)]
    let hold = 1.65
    var arrival: Double { walk + Double(highlights.count) * hold }
    var duration: Double { arrival + 1.35 }

    init(path: HikingReplayPath, stops: [HikingReplayStop]) {
        self.path = path
        let seconds = min(10.5, max(8, path.duration * 0.51))
        walk = seconds
        var picks: [(Double, URL)] = []
        for stop in stops {
            guard let url = stop.photo, (0...path.length).contains(stop.distance) else { continue }
            let time = path.seconds(at: stop.distance / path.length) / (path.duration - path.closingDuration) * seconds
            if let last = picks.last, time - last.0 < seconds * 0.3 || url == last.1 { continue }
            picks.append((time, url))
            if picks.count == 2 { break }
        }
        highlights = picks
    }

    func frame(_ elapsed: Double) -> (progress: Double, resting: Bool, photo: URL?, celebration: Double) {
        var time = elapsed
        var photo: URL?
        for highlight in highlights {
            if time < highlight.at { break }
            if time < highlight.at + hold {
                time = highlight.at
                photo = highlight.url
                break
            }
            time -= hold
        }
        let position = path.position(at: min(1, time / walk) * (path.duration - path.closingDuration))
        return (elapsed >= arrival ? 1 : position.progress, position.summit || photo != nil,
                photo, min(1, max(0, (elapsed - arrival) / 1.35)))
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
    @Environment(\.destinationAPI) private var api
    @State private var playhead = 0.0
    @State private var preparedTimeline: HikingRecapTimeline?
    @State private var completed = false
    @State private var dismissed = false
    @AppStorage("hike.recap.sound") private var sound = true
    @State private var look: TrailLook?
    private let green = Color(red: 0.01, green: 0.32, blue: 0.22)
    private var overview: Bool { completed || dismissed || reduced }
    private var time: String { Duration.seconds(record.seconds).formatted(.time(pattern: .hourMinuteSecond)) }
    private var distance: String { String(format: "%.2f km", record.distanceMeters / 1000) }

    var body: some View {
        let timeline = preparedTimeline ?? HikingRecapTimeline(path: path, stops: stops)
        let frame = timeline.frame(playhead)
        let progress = overview ? 1 : frame.progress
        VStack(spacing: 0) {
            HikingReplayMap(path: path, progress: progress, overview: overview,
                            reduceMotion: reduced, look: look ?? TrailLook.local(api), celebration: frame.celebration,
                            sound: sound && scene == .active, resting: overview || frame.resting, pullingBack: overview ? 1 : frame.celebration,
                            scrubbing: false, opening: min(1, playhead / 1.25), summit: frame.resting, stops: stops)
                .overlay {
                    if !overview { playback(progress: progress, photo: frame.photo) }
                }
                .overlay(alignment: .top) {
                    if completed && !dismissed && !reduced {
                        Button {
                            playhead = 0
                            completed = false
                        } label: {
                            Label(L10n.ui("重播"), systemImage: "arrow.counterclockwise")
                                .padding(.horizontal, 18).frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("completed.replay")
                        .background(.regularMaterial, in: Capsule()).padding(.top, 12)
                    }
                }
            if completed && !dismissed && !reduced {
                summary.transition(.move(edge: .bottom).combined(with: .opacity))
            }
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
                    withAnimation(.easeInOut(duration: 0.65)) { completed = true }
                }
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

    private func playback(progress: Double, photo: URL?) -> some View {
        GeometryReader { geo in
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
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 32)
            if let photo, geo.size.height > 330 {
                HikingWaypointThumbnail(url: photo, pixels: 900)
                    .frame(width: min(geo.size.width * 0.7, geo.size.height * 0.46),
                           height: min(geo.size.width * 0.46, geo.size.height * 0.28))
                    .clipShape(.rect(cornerRadius: 8)).padding(5)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.2), radius: 10, y: 5)
                    .rotationEffect(.degrees(-3))
                    .position(x: geo.size.width / 2, y: geo.size.height * 0.32)
                    .transition(.scale(scale: 0.14, anchor: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: photo)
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

    private func metric(_ value: String, _ caption: String) -> some View {
        VStack(spacing: 5) {
            Text(value).font(.title3.bold()).monospacedDigit()
            Text(caption).font(.caption).foregroundStyle(.secondary)
        }.lineLimit(1).minimumScaleFactor(0.55).frame(maxWidth: .infinity)
    }

    private var summary: some View {
        ViewThatFits(in: .vertical) {
            actions
            ScrollView { actions }.frame(maxHeight: 190)
        }
    }

    private var actions: some View {
        VStack(spacing: 16) {
            Text(title).font(.title2.bold()).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 4) {
                metric(distance, L10n.ui("距离"))
                metric(time, L10n.ui("有效用时"))
                metric(record.ascentText, L10n.ui("累计爬升"))
            }
            visibility
            HStack {
                Button(action: finish) {
                    Text(L10n.ui("查看记录")).font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                        .foregroundStyle(.white).background(green, in: Capsule())
                }.accessibilityIdentifier("completed.viewActivity")
                ShareLink(item: [distance, time, record.ascentText].joined(separator: " · ")) {
                    Image(systemName: "square.and.arrow.up").frame(width: 50, height: 50)
                        .background(green.opacity(0.1), in: Circle())
                }.accessibilityLabel(L10n.ui("分享数据"))
            }
        }.padding(18)
    }
}
