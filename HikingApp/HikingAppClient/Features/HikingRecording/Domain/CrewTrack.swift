import MapKit

/// Positions use the same wall clock for every teammate, never a common distance fraction.
nonisolated struct CrewTrack: Sendable {
    struct Fix: Sendable {
        let time, distance: Double
        let part: Int
    }
    struct State {
        let progress, speed: Double
        let visible: Bool
    }
    let id: UUID
    let name: String
    let look: TrailLook
    let version: Int
    let finished: Bool
    var markers: [CrewMarker]
    let path: HikingReplayPath
    let fixes: [Fix]
    var start: Double { fixes[0].time }
    var end: Double { fixes[fixes.count - 1].time }

    init?(item: CrewPage.Item) {
        guard let rows = item.points else { return nil }
        var lines = [[CLLocationCoordinate2D]](), heights = [[Double?]]()
        var stamps = [Fix]()
        var length = 0.0
        var segment = -1.0
        for row in rows where row.count == 5 && row.allSatisfy(\.isFinite) {
            let time = row[0]
            let point = CLLocationCoordinate2D(latitude: row[1], longitude: row[2])
            guard CLLocationCoordinate2DIsValid(point), time >= 0, time > (stamps.last?.time ?? -1) else { continue }
            let delta = time - (stamps.last?.time ?? time)
            let d = lines.last?.last.map { PublicationPath.meters($0, point) } ?? 0
            if lines.isEmpty || segment != row[4] || delta > 150 || d > max(100, delta * 16) {
                lines.append([])
                heights.append([])
                segment = row[4]
            } else { length += d }
            let i = lines.count - 1
            lines[i].append(point)
            heights[i].append(row[3] == -10000 ? nil : row[3])
            stamps.append(Fix(time: time, distance: length, part: i))
        }
        guard let route = HikingReplayPath(lines: lines, heights: heights), stamps.count >= 2 else { return nil }
        path = route
        fixes = stamps
        id = item.id
        name = item.name
        version = item.version
        look = item.look
        finished = item.finished
        markers = item.markers ?? []
    }

    func state(at t: Double) -> State {
        if t < start { return State(progress: 0, speed: 0, visible: false) }
        if t >= end { return State(progress: 1, speed: 0, visible: finished || t == end) }
        var lo = 0, hi = fixes.count - 1
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if fixes[mid].time <= t { lo = mid } else { hi = mid }
        }
        let a = fixes[lo], b = fixes[hi]
        let dt = b.time - a.time
        let speed = (b.distance - a.distance) / dt
        return State(progress: min(1, (a.distance + speed * (t - a.time)) / path.length),
                     speed: speed, visible: a.part == b.part)
    }
}

nonisolated struct CrewTimeline {
    struct Beat {
        let owner: UUID
        let marker: CrewMarker
        let at: Double
        var symbol = "flag.fill"
        var hold: Double { marker.photos.isEmpty ? 0 : 2.4 }
    }
    let tracks: [CrewTrack]
    let beats: [Beat]
    let walk: Double
    let intervals: [(start: Double, end: Double, offset: Double)]
    let span: Double
    var arrival: Double { walk + beats.reduce(0) { $0 + $1.hold } }
    var duration: Double { arrival + 3.2 }

    init(tracks: [CrewTrack]) {
        self.tracks = tracks
        let seconds = min(26.0, 14 + Double(tracks.count))
        walk = seconds
        var ranges = [(Double, Double)]()
        // The first track belongs to the recording owner. Teammates share its time window.
        let start = tracks.first?.start ?? 0
        let end = tracks.first?.end ?? 0
        for track in tracks {
            for (a,b) in zip(track.fixes, track.fixes.dropFirst()) where a.part == b.part && b.distance > a.distance {
                let from = max(start, a.time), to = min(end, b.time)
                if from < to { ranges.append((from, to)) }
            }
        }
        var merged = [(Double, Double, Double)]()
        var total = 0.0
        for (a,b) in ranges.sorted(by: { $0.0 < $1.0 }) {
            if let last = merged.last, a <= last.1 + 15 {
                total += max(0, b - last.1)
                merged[merged.count-1].1 = max(last.1, b)
            } else {
                merged.append((a,b,total))
                total += b - a
            }
        }
        intervals = merged
        span = total
        var events = [Beat]()
        let options = tracks.flatMap { person in person.markers.map { (person, $0) } }
        for (person, marker) in options.sorted(by: {
            if $0.1.photos.isEmpty != $1.1.photos.isEmpty { return !$0.1.photos.isEmpty }
            return $0.1.time < $1.1.time
        }) {
            guard events.count < 6, marker.time >= start, marker.time <= end,
                  marker.time >= person.start, marker.time <= person.end + 60,
                  let range = merged.last(where: { $0.0 <= marker.time }) else { continue }
            let at = (range.2 + min(range.1, marker.time) - range.0) / max(total, 0.001) * seconds
            if events.allSatisfy({ abs($0.at - at) >= 1.8 }) {
                events.append(Beat(owner: person.id, marker: marker, at: at))
            }
        }
        // Use sustained separation, not a single drifting GPS sample. Do not infer
        // an arrival from a missing teammate or turn a stop into a fictional detour.
        if events.count < 6, tracks.count > 1, total > 0 {
            var separated = 0
            var split = false
            var paused = Set<UUID>()
            for step in 1..<100 where events.count < 6 {
                let offset = total * Double(step) / 100
                guard let slice = merged.last(where: { $0.2 <= offset }) else { continue }
                let time = slice.0 + (offset - slice.2)
                let at = seconds * Double(step) / 100
                let active = tracks.filter { $0.state(at: time).visible }
                guard active.count > 1 else { separated = 0; continue }
                let positions = active.map { $0.path.frame(at: $0.state(at: time).progress).coordinate }
                let spread = positions.map { PublicationPath.meters(positions[0], $0) }.max() ?? 0
                separated = spread > 120 ? separated + 1 : 0
                let room = events.allSatisfy { abs($0.at - at) >= 2.1 }
                func cue(_ i: Int, _ title: String, _ symbol: String) -> Beat {
                    let mark = CrewMarker(title: title, time: time, lat: positions[i].latitude,
                                          lon: positions[i].longitude, photos: [], group: false)
                    return Beat(owner: active[i].id, marker: mark, at: at, symbol: symbol)
                }
                if !split && separated >= 4 {
                    split = true
                    if room { events.append(cue(0, L10n.ui("队伍拉开了距离"), "arrow.left.and.right")) }
                } else if split && spread < 35 && active.count == tracks.count && room {
                    events.append(cue(0, L10n.ui("又走到一起了！"), "person.2.fill"))
                    split = false
                } else if room && spread > 40 && active.contains(where: { $0.state(at: time).speed > 0.5 }) {
                    for (i,person) in active.enumerated() where !paused.contains(person.id) {
                        let before = person.state(at: time - 60)
                        let here = person.state(at: time)
                        if before.visible && time < person.end && (here.progress-before.progress)*person.path.length < 3 {
                            events.append(cue(i, L10n.ui("驻足休息"), "pause.fill"))
                            paused.insert(person.id)
                            break
                        }
                    }
                }
            }
        }
        beats = events.sorted { $0.at < $1.at }
    }

    struct Photo: Hashable {
        let owner: UUID
        let id: UUID
    }

    // Event times are walking seconds. Convert to the playback clock including earlier stops.
    func photoToLoad(at elapsed: Double) -> Photo? {
        var pause = 0.0
        for beat in beats {
            let start = beat.at + pause
            if elapsed < start - 1.5 { break }
            if elapsed < start + beat.hold, let id = beat.marker.photos.first {
                return Photo(owner: beat.owner, id: id)
            }
            pause += beat.hold
        }
        return elapsed >= arrival - 1.5 && elapsed < duration ? finalePhoto : nil
    }

    var finalePhoto: Photo? {
        guard let mine = tracks.first else { return nil }
        for person in tracks {
            for marker in person.markers where marker.group && marker.time >= mine.start && marker.time <= mine.end {
                if let id = marker.photos.first { return Photo(owner: person.id, id: id) }
            }
        }
        return nil
    }

    func frame(_ elapsed: Double) -> (time: Double, event: Beat?, age: Double) {
        var moving = elapsed
        var event: Beat?
        var age = 0.0
        for beat in beats where moving >= beat.at {
            let delta = moving - beat.at
            if delta < max(1.55, beat.hold) { event = beat; age = delta }
            moving -= min(beat.hold, delta)
        }
        let offset = max(0, min(1, moving / walk)) * span
        guard let slice = intervals.last(where: { $0.offset <= offset }) else { return (0,nil,0) }
        return (min(slice.end, slice.start + (offset - slice.offset)), event, age)
    }
}
