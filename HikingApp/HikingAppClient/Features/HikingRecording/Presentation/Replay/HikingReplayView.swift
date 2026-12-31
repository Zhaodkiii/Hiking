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
            let meters = point.distanceMeters ?? path.photoDistance(at: coordinate)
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
    struct Moment {
        let at: Double
        let photo: URL?
        let title: String
        let symbol: String
        var duration: Double { photo == nil ? 0 : HikingRecapTimeline.photoDuration }
    }
    let moments: [Moment]
    private let paceCues: [(at: Double, fast: Bool)]
    let displayStops: [HikingReplayStop]
    static let photoDuration = 2.65
    static let shutter = 0.92
    var highlights: [(at: Double, url: URL)] {
        moments.compactMap { moment in moment.photo.map { (moment.at, $0) } }
    }
    var arrival: Double { walk + moments.reduce(0) { $0 + $1.duration } }
    var duration: Double { arrival + 2.35 }

    struct Shot {
        var seconds = 0.0
        var follow = 0.0
        var closeUp = 0.0
        var finish = 0.0
        var badge: Moment?
        var visibility = 0.0
        var age = 0.0
        var pace = 0.0
    }

    private func ease(_ x: Double) -> Double {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }

    init(path: HikingReplayPath, stops: [HikingReplayStop], samples: [[HikingMapSample]] = []) {
        self.path = path
        let seconds = path.replayWalkDuration
        walk = seconds
        displayStops = stops.sorted { $0.distance < $1.distance }
        func cue(_ fraction: Double) -> Double {
            path.walkingFraction(at: fraction) * seconds
        }
        var photos = [Moment](), flags = [Moment]()
        var seen = Set<URL>()
        for stop in displayStops where (0...path.length).contains(stop.distance) {
            let at = cue(stop.distance / path.length)
            let urls = stop.group.isEmpty ? [stop.photo].compactMap { $0 } : stop.group
            for url in urls where seen.insert(url).inserted {
                photos.append(Moment(at: at, photo: url, title: "", symbol: "camera.fill"))
            }
            if urls.isEmpty {
                let title = stop.title.trimmingCharacters(in: .whitespacesAndNewlines)
                flags.append(Moment(at: at, photo: nil, title: title.isEmpty ? L10n.ui("沿途标记") : title,
                                    symbol: stop.symbol.isEmpty ? "flag.fill" : stop.symbol))
            }
        }
        // Favor distinct stops near the first and last thirds. Never move a photo to a fictitious location.
        func select(_ candidates: [Moment], avoiding others: [Moment]) -> [Moment] {
            guard candidates.count > 2 else { return candidates }
            var indices = [Int]()
            for target in [0.33, 0.67] {
                let occupied = others + indices.map { candidates[$0] }
                func score(_ i: Int) -> Double {
                    let at = candidates[i].at
                    let gap = occupied.map { abs($0.at - at) }.min() ?? seconds
                    return abs(at / seconds - target) + 2 * max(0, 1 - gap / 1.1)
                }
                if let index = candidates.indices.filter({ !indices.contains($0) }).min(by: { score($0) < score($1) }) {
                    indices.append(index)
                }
            }
            return indices.map { candidates[$0] }
        }
        var selected = select(photos, avoiding: [])
        func room(_ at: Double, gap: Double) -> Bool {
            selected.count < 6 && selected.allSatisfy { abs(at - $0.at) >= gap }
        }
        let candidates = flags.filter { room($0.at, gap: 0.9) }
        for flag in select(candidates, avoiding: selected) where room(flag.at, gap: 0.9) {
            selected.append(flag)
        }
        // Derive short interactions only in clear stretches between the user's own memories.
        let gap = selected.isEmpty ? 1.5 : 1.85
        func offer(_ at: Double, _ title: String, _ symbol: String) {
            guard at >= 1.25, at <= seconds - 1.1, room(at, gap: gap) else { return }
            selected.append(Moment(at: at, photo: nil, title: title, symbol: symbol))
        }
        let half = cue(0.5)
        var halfway = L10n.ui("行程过半")
        if let peak = path.peak, let fraction = path.summitFraction {
            let meters = String(Int(peak.altitude.rounded()))
            let at = cue(fraction)
            if abs(at - half) < 0.65 {
                halfway = L10n.ui("行程过半 · 最高点 {1} m", meters)
            } else {
                offer(at, L10n.ui("最高点 · {1} m", meters), "mountain.2.fill")
            }
        }
        offer(half, halfway, "flag.checkered")
        let speeds = Self.movingExtremes(path: path, samples: path.trimmed ? [] : samples)
        paceCues = speeds.map { (cue($0.fraction), $0.fast) }
        if selected.count < 6 && !path.trimmed {
            for speed in speeds {
                let value = String(format: "%.1f", speed.kmh)
                offer(cue(speed.fraction), speed.fast ? L10n.ui("健步如飞！{1} km/h", value) :
                      L10n.ui("慢慢走，看看景 · {1} km/h", value), speed.fast ? "hare.fill" : "tortoise.fill")
            }
            // Require a sustained uphill, not an isolated altitude spike.
            var climb: (at: Double, grade: Double)?
            for i in 2..<39 where path.length >= 120 {
                let fraction = Double(i) / 40
                let at = cue(fraction)
                guard at >= 1.25, at <= seconds - 1.1, room(at, gap: gap),
                      let grade = path.grade(at: fraction), grade >= 5, grade > (climb?.grade ?? 0),
                      let before = path.grade(at: fraction - 25 / path.length), before >= 3,
                      let after = path.grade(at: fraction + 25 / path.length), after >= 3 else { continue }
                climb = (at, grade)
            }
            if let climb {
                offer(climb.at, L10n.ui("这坡有点狠！坡度 {1}%", String(Int(climb.grade.rounded()))), "figure.hiking")
            }
        }
        moments = selected.sorted { $0.at < $1.at }
    }

    // Compare sustained moving sections, excluding breaks, stationary fixes and outliers.
    private static func movingExtremes(path: HikingReplayPath, samples: [[HikingMapSample]])
        -> [(fraction: Double, kmh: Double, fast: Bool)] {
        guard samples.count == path.parts.count else { return [] }
        var slow: (Double, Double)?, fast: (Double, Double)?
        for (line, fixes) in zip(path.parts, samples) where line.count == fixes.count {
            var first = 0
            for i in 1..<line.count {
                let meters = line[i].distance - line[i-1].distance
                guard let speed = fixes[i-1].speed(to: fixes[i], meters: meters),
                      (0.7...18).contains(speed), let start = fixes[first].timestamp, let end = fixes[i].timestamp else {
                    first = i
                    continue
                }
                guard end - start >= 25, i - first >= 3 else { continue }
                let kmh = (line[i].distance - line[first].distance) * 3.6 / (end - start)
                let fraction = (line[i].distance + line[first].distance) / (2 * path.length)
                if kmh > (fast?.1 ?? 0) { fast = (fraction, kmh) }
                if kmh < (slow?.1 ?? .infinity) { slow = (fraction, kmh) }
                first = i
            }
        }
        guard let fast, let slow, fast.1 - slow.1 >= 0.5 else { return [] }
        return [(fast.0, fast.1, true), (slow.0, slow.1, false)]
    }

    func frame(_ elapsed: Double) -> (progress: Double, resting: Bool, photo: URL?, poseTime: Double?, celebration: Double, shot: Shot) {
        var time = elapsed
        var poseTime: Double?
        var photo: URL?
        var shot = Shot()
        for event in moments where event.photo != nil {
            if time < event.at { break }
            let age = time - event.at
            if age < event.duration {
                time = event.at
                poseTime = age
                if age >= Self.shutter && age < event.duration - 0.26 { photo = event.photo }
                break
            }
            time -= event.duration
        }
        let end = elapsed - arrival
        // Only a camera stop brakes the hiker. Thoughts float by on the moving clock.
        let pictures = highlights
        for (index, event) in pictures.enumerated() {
            let delta = time - event.at
            shot.closeUp = max(shot.closeUp, ease(1 - abs(delta) / 0.8))
            let neighbor = index + (delta < 0 ? -1 : 1)
            let boundary = delta < 0 ? 0 : walk
            let next = pictures.indices.contains(neighbor) ? pictures[neighbor].at : boundary
            let brake = min(0.40, abs(next - event.at) * 0.5)
            if abs(delta) < brake {
                let u = abs(delta) / brake
                time += delta * (u * (2 - u) - 1)
                break
            }
        }
        if poseTime == nil {
            for (i, event) in moments.enumerated() where event.photo == nil {
                let prev = i > 0 ? moments[i-1].at : -2
                let next = i+1 < moments.count ? moments[i+1].at : walk + 1
                let start = event.at - min(0.46, (event.at - prev) * 0.36)
                let finish = min(walk + 0.25, event.at + min(1.10, (next - event.at) * 0.58))
                guard time >= start, time < finish else { continue }
                shot.badge = event
                shot.age = time - start
                shot.visibility = ease(shot.age / 0.22) * ease((finish - time) / 0.25)
                break
            }
            for speed in paceCues {
                let weight = ease(1 - abs(time - speed.at) / 1.1)
                shot.pace += speed.fast ? weight : -weight
            }
        }
        shot.seconds = min(walk, time)
        shot.follow = ease((elapsed - 0.18) / 1.45) * (1 - ease((end - 0.82) / 1.48))
        shot.finish = ease((end + 0.78) / 1.02)
        let progress = path.walkingProgress(at: shot.seconds / walk)
        return (elapsed >= arrival ? 1 : progress, poseTime != nil,
                photo, poseTime, min(1, max(0, end / 1.35)), shot)
    }
}

/// Align the playhead to display refreshes. Drop stale ticks when MapKit is busy.
@MainActor final class ReplayClock: NSObject {
    private let channel = AsyncStream<CFTimeInterval>.makeStream(bufferingPolicy: .bufferingNewest(1))
    var ticks: AsyncStream<CFTimeInterval> { channel.stream }

    func start() -> CADisplayLink {
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        return link
    }

    @objc private func tick(_ link: CADisplayLink) {
        channel.continuation.yield(link.timestamp)
    }
}

struct HikingReplayView: View {
    let path: HikingReplayPath
    let record: HikingSavedRecord
    var stops: [HikingReplayStop] = []
    var samples: [[HikingMapSample]] = []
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
        let timeline = preparedTimeline ?? HikingRecapTimeline(path: path, stops: stops, samples: samples)
        let frame = timeline.frame(playhead)
        let progress = overview ? 1 : frame.progress
        HikingReplayMap(path: path, progress: progress, overview: overview,
                        look: look ?? TrailLook.local(api), celebration: overview ? 1 : frame.celebration, cheerTime: cheerTime,
                        sound: sound && scene == .active, resting: overview || frame.resting,
                        poseTime: overview ? nil : frame.poseTime, photo: overview ? nil : frame.photo,
                        stops: timeline.displayStops, highlights: timeline.highlights.map(\.url), shot: overview ? .init() : frame.shot)
        .ignoresSafeArea(.container, edges: detailReady ? [] : .all)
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
            let clock = ReplayClock()
            let link = clock.start()
            defer { link.invalidate() }
            let start = CACurrentMediaTime()
            let offset = playhead
            for await tick in clock.ticks {
                guard !overview, !Task.isCancelled else { return }
                playhead = offset + max(0, tick - start)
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
        .onChange(of: frame.shot.badge?.at) { _, cue in
            if sound && !overview && cue != nil { RecapSounds.play("ping") }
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
            ReplayElevationBar(path: path, distanceMeters: record.distanceMeters, progress: progress)
        }
        .padding(.horizontal, 14)
        .padding(.top, max(12, safeInsets.top + 6))
        .padding(.bottom, max(32, safeInsets.bottom + 12))
    }

}

struct ReplayElevationBar: View {
    let path: HikingReplayPath
    let distanceMeters: Double
    let progress: Double
    private let green = Color(red: 0.01, green: 0.32, blue: 0.22)

    var body: some View {
        HStack(spacing: 16) {
            Text(String(format: "%.2f km", distanceMeters * progress / 1000))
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
            if x > 0 {
                context.drawLayer { layer in
                    layer.clip(to: Path(CGRect(x: 0, y: -2, width: x, height: size.height + 4)))
                    layer.stroke(line, with: .color(green), lineWidth: 2.5)
                }
            }
            if let cursor {
                context.fill(Path(ellipseIn: CGRect(x: x - 5, y: cursor.y - 5, width: 10, height: 10)), with: .color(.orange))
            }
        }
        .accessibilityHidden(true)
    }
}
