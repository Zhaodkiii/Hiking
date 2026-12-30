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
    let markers: [CrewMarker]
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
            guard CLLocationCoordinate2DIsValid(point), time > (stamps.last?.time ?? 0) else { continue }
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
        for track in tracks {
            for (a,b) in zip(track.fixes, track.fixes.dropFirst()) where a.part == b.part && b.distance > a.distance {
                ranges.append((a.time, b.time))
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
            guard events.count < 6, marker.time >= person.start, marker.time <= person.end + 60,
                  let range = merged.last(where: { $0.0 <= marker.time }) else { continue }
            let at = (range.2 + min(range.1, marker.time) - range.0) / max(total, 0.001) * seconds
            if events.allSatisfy({ abs($0.at - at) >= 1.8 }) {
                events.append(Beat(owner: person.id, marker: marker, at: at))
            }
        }
        beats = events.sorted { $0.at < $1.at }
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
