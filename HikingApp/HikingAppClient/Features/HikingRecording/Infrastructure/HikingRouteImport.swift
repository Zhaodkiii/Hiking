import Foundation
import CoreLocation
import HealthKit
import CryptoKit

nonisolated struct ImportSummary: Codable, Sendable {
    struct Sample: Codable, Sendable {
        let lat: Double
        let lon: Double
        let altitude: Double?
        let meters: Double
    }
    var distance: Double
    var ascent: Double?
    var descent: Double?
    var workoutStart: Date?
    var workoutEnd: Date?
    var workoutDuration: Double?
    var gapCount: Int?
    var processingVersion: String?
    let count: Int
    let samples: [[Sample]]
    let origin: String

    init(distance: Double, ascent: Double?, lines: [[CLLocationCoordinate2D]]) {
        self.distance = distance
        self.ascent = ascent
        self.origin = "线路"
        self.count = lines.reduce(0) { $0 + $1.count }
        self.samples = lines.filter { $0.count > 1 }.map { line in
            line.map { Sample(lat: $0.latitude, lon: $0.longitude, altitude: nil, meters: 0) }
        }
    }

    init(_ doc: HikingGPXDocument, origin: String) {
        self.origin = origin
        gapCount = doc.tracks.filter(\.startsAfterGap).count
        processingVersion = HikingTrackHeader.currentStatsVersion
        let lines = doc.tracks.isEmpty ? doc.routes : doc.tracks
        count = (doc.tracks + doc.routes).reduce(doc.markers.count) { $0 + $1.points.count }
        let step = max(1, count / 180)
        var meters = 0.0, gain: Double?
        var loss = 0.0
        var preview = [[Sample]]()
        var elevation = HikingHeightAccumulator()
        for line in lines where line.points.count > 1 {
            var part = [Sample]()
            if !line.continuesElevation { elevation = HikingHeightAccumulator() }
            // Keep geometry-only routes unchanged. Recorded tracks benefit from
            // noise filtering, while tiny segments may contain only two endpoints.
            let recorded = line.points.count >= 5 && line.points.first?.date != nil && !doc.tracks.isEmpty
            for (index, point) in line.points.enumerated() {
                if index > 0 {
                    let previous = line.points[index-1]
                    let stepMeters = CLLocation(latitude: point.lat, longitude: point.lon)
                        .distance(from: CLLocation(latitude: previous.lat, longitude: previous.lon))
                    let seconds = point.date.flatMap { end in previous.date.map { end.timeIntervalSince($0) } } ?? 0
                    if !recorded || !elevation.isGap(seconds: seconds, meters: stepMeters) {
                        meters += stepMeters
                    }
                    if let a = previous.validElevation, let b = point.validElevation {
                        gain = (gain ?? 0) + (recorded ? 0 : max(0, b - a))
                        if !recorded { loss += max(0, a - b) }
                    }
                }
                if recorded {
                    let delta = elevation.add(point.validElevation, at: point.date)
                    if let current = gain { gain = current + delta.up }
                    loss += delta.down
                }
                if index % step == 0 || index == line.points.count - 1 {
                    part.append(Sample(lat: point.lat, lon: point.lon, altitude: point.validElevation, meters: meters))
                }
            }
            preview.append(part)
        }
        samples = preview
        distance = meters
        ascent = gain
        descent = gain == nil ? nil : loss
    }

    // The workout is authoritative for totals. Samples and gap information
    // always come from the geometry being displayed.
    mutating func retainTotals(from saved: ImportSummary) {
        if saved.distance.isFinite, saved.distance > 0 { distance = saved.distance }
        if let up = saved.ascent, up.isFinite, up >= 0 { ascent = up }
        if let down = saved.descent, down.isFinite, down >= 0 { descent = down }
        workoutStart = saved.workoutStart
        workoutEnd = saved.workoutEnd
        workoutDuration = saved.workoutDuration
    }

    var lines: [[CLLocationCoordinate2D]] {
        samples.map { $0.map { .init(latitude: $0.lat, longitude: $0.lon) } }
    }
    var km: String { String(format: "%.2f km", distance / 1000) }
    var climb: String { ascent.map { String(format: "%.0f m", $0) } ?? "无海拔数据" }
}

extension HikingGPXFiles {
    @concurrent static func imported(_ url: URL) async throws -> Source {
        let ext = url.pathExtension.lowercased()
        guard ext == "kmz" || ext == "kml" else { return try await open(url) }
        let data = try HikingGPXDocument.readBytes(url)
        let doc = try HikingKML.parse(ext == "kmz" ? HikingKMZ.mainDocument(data) : data)
        return try await converted(doc, name: url.deletingPathExtension().lastPathComponent, origin: ext.uppercased())
    }

    @concurrent static func converted(_ document: HikingGPXDocument, name: String, origin: String) async throws -> Source {
        let url = try await document.export(name: name, selected: Set(document.markers.indices))
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var source = try await open(url)
        source.entry.summary = ImportSummary(source.document, origin: origin)
        return source
    }

    @concurrent func storeImports(_ sources: [Source]) async throws -> [Entry] {
        var entries = [Entry]()
        for source in sources {
            try Task.checkCancellation()
            entries.append(try save(source, system: source.entry.system))
        }
        return entries
    }
}

nonisolated struct HikingWorkout: Identifiable, Sendable {
    let activity: HKWorkout
    let routes: [HKWorkoutRoute]
    var id: UUID { activity.uuid }
    var meters: Double { activity.totalDistance?.doubleValue(for: .meter()) ?? 0 }
    var kind: String {
        switch activity.workoutActivityType {
        case .walking: "步行"
        case .hiking: "徒步"
        case .cycling: "骑行"
        case .running: "跑步"
        default: "其他"
        }
    }
    var name: String { kind + " · " + activity.startDate.formatted(.dateTime.year().month().day().hour().minute()) }
}

nonisolated struct HikingHealthReader: Sendable {
    private let store = HKHealthStore()

    func authorize() async throws {
        guard HKHealthStore.isHealthDataAvailable() else { throw HikingImportError.health }
        try await store.requestAuthorization(toShare: [], read: [HKObjectType.workoutType(), HKSeriesType.workoutRoute()])
    }

    func page(before: Date?) async throws -> [HikingWorkout] {
        let predicate = before.map { NSPredicate(format: "%K < %@", HKSampleSortIdentifierStartDate, $0 as NSDate) }
        let query = HKSampleQueryDescriptor(predicates: [.workout(predicate)],
            sortDescriptors: [SortDescriptor(\HKWorkout.startDate, order: .reverse)], limit: 30)
        var result = [HikingWorkout]()
        for workout in try await query.result(for: store) {
            try Task.checkCancellation()
            let routes = try await HKSampleQueryDescriptor(
                predicates: [.workoutRoute(HKQuery.predicateForObjects(from: workout))],
                sortDescriptors: [SortDescriptor(\HKWorkoutRoute.startDate)]).result(for: store)
            result.append(.init(activity: workout, routes: routes))
        }
        return result
    }

    @concurrent func read(_ workout: HikingWorkout) async throws -> HikingGPXFiles.Source {
        var doc = HikingGPXDocument()
        var count = 0
        for route in workout.routes {
            var segment = HikingGPXSegment()
            for try await fix in HKWorkoutRouteQueryDescriptor(route).results(for: store) {
                try Task.checkCancellation()
                guard fix.horizontalAccuracy >= 0, CLLocationCoordinate2DIsValid(fix.coordinate) else { continue }
                count += 1
                guard count <= 500_000 else { throw HikingImportError.full }
                segment.points.append(.init(lat: fix.coordinate.latitude, lon: fix.coordinate.longitude,
                    date: fix.timestamp, elevation: fix.verticalAccuracy >= 0 ? fix.altitude : nil,
                    speed: fix.speed >= 0 ? fix.speed : nil, horizontalAccuracy: fix.horizontalAccuracy,
                    verticalAccuracy: fix.verticalAccuracy >= 0 ? fix.verticalAccuracy : nil))
            }
            if segment.points.count > 1 { doc.tracks.append(segment) }
        }
        guard !doc.tracks.isEmpty else { throw HikingImportError.empty }
        var source = try await HikingGPXFiles.converted(doc, name: workout.name, origin: "健康")
        source.entry.workoutID = workout.id
        let activity = workout.activity
        if workout.meters.isFinite, workout.meters > 0 { source.entry.summary?.distance = workout.meters }
        if let quantity = activity.metadata?[HKMetadataKeyElevationAscended] as? HKQuantity,
           quantity.is(compatibleWith: .meter()) {
            let meters = quantity.doubleValue(for: .meter())
            if meters.isFinite, meters >= 0 { source.entry.summary?.ascent = meters }
        }
        source.entry.summary?.workoutStart = activity.startDate
        source.entry.summary?.workoutEnd = activity.endDate
        source.entry.summary?.workoutDuration = activity.duration
        return source
    }
}

extension HikingGPXFiles {
    nonisolated struct ImportReceipt: Sendable {
        var saved: [Entry] = []
        var retry: [Source] = []
        var errors: [String] = []
    }

    static func validateImport(_ source: Source, pending: [Source], known: [Entry]) throws -> Bool {
        guard let summary = source.entry.summary, summary.distance.isFinite,
              summary.distance > 0 else { throw HikingImportError.empty }
        let entry = source.entry
        if (known + pending.map(\.entry)).contains(where: {
            $0.digest == entry.digest || (entry.workoutID != nil && $0.workoutID == entry.workoutID)
        }) { return false }
        guard pending.count < 20,
              pending.reduce(source.bytes.count, { $0 + $1.bytes.count }) <= HikingGPXDocument.privateLimit,
              pending.reduce(summary.count - source.document.markers.count, { $0 + ($1.entry.summary?.count ?? 0) - $1.document.markers.count }) <= 500_000 else {
            throw HikingImportError.limit
        }
        return true
    }

    @concurrent func commitImport(_ sources: [Source]) async -> ImportReceipt {
        var result = ImportReceipt()
        for source in sources {
            if Task.isCancelled { break }
            do {
                let entry = try save(source, system: source.entry.system)
                if entry.id == source.id {
                    result.saved.append(entry)
                } else {
                    result.errors.append("\(source.entry.name) 已存在，已跳过。")
                }
            } catch {
                result.retry.append(source)
                result.errors.append("\(source.entry.name) · \(error.localizedDescription)")
            }
        }
        return result
    }
}
