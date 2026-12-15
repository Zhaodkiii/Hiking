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
    let distance: Double
    let ascent: Double?
    let count: Int
    let samples: [[Sample]]
    let origin: String

    init(_ doc: HikingGPXDocument, origin: String) {
        self.origin = origin
        let lines = doc.tracks.isEmpty ? doc.routes : doc.tracks
        count = (doc.tracks + doc.routes).reduce(doc.markers.count) { $0 + $1.points.count }
        let step = max(1, count / 180)
        var meters = 0.0, gain: Double?
        var preview = [[Sample]]()
        for line in lines where line.points.count > 1 {
            var part = [Sample]()
            for (index, point) in line.points.enumerated() {
                if index > 0 {
                    let previous = line.points[index-1]
                    meters += CLLocation(latitude: point.lat, longitude: point.lon)
                        .distance(from: CLLocation(latitude: previous.lat, longitude: previous.lon))
                    if let a = previous.elevation, let b = point.elevation {
                        gain = (gain ?? 0) + max(0, b - a)
                    }
                }
                if index % step == 0 || index == line.points.count - 1 {
                    part.append(Sample(lat: point.lat, lon: point.lon, altitude: point.elevation, meters: meters))
                }
            }
            preview.append(part)
        }
        samples = preview
        distance = meters
        ascent = gain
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
                guard count <= 200_000 else { throw HikingImportError.full }
                segment.points.append(.init(lat: fix.coordinate.latitude, lon: fix.coordinate.longitude,
                    date: fix.timestamp, elevation: fix.verticalAccuracy >= 0 ? fix.altitude : nil))
            }
            if segment.points.count > 1 { doc.tracks.append(segment) }
        }
        guard !doc.tracks.isEmpty else { throw HikingImportError.empty }
        var source = try await HikingGPXFiles.converted(doc, name: workout.name, origin: "健康")
        source.entry.workoutID = workout.id
        return source
    }
}
