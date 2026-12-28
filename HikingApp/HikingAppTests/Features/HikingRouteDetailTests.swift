import CryptoKit
import CoreLocation
import XCTest
@testable import HikingApp

nonisolated final class HikingRouteDetailTests: XCTestCase {
    @MainActor func testTrailAlbumPreservesPinsAndElevationGaps() throws {
        typealias Point = HikingOfflineWaypoints.Waypoint
        let first = Point.Photo(fileId: UUID(), thumbnailFileId: UUID())
        let second = Point.Photo(fileId: UUID(), thumbnailFileId: UUID())
        let other = Point.Photo(fileId: UUID(), thumbnailFileId: UUID())
        var route = try JSONDecoder().decode(HikingPublishedRoute.self, from: Data("""
        {"id":"r","versionId":"v","versionNo":1,"title":"环湖线","difficulty":"easy","distanceM":800,"coverage":"complete"}
        """.utf8))
        route.waypoints = [
            Point(id: UUID(), name: "北岸", lon: 117, lat: 31, category: "other",
                  description: nil, photos: [second], distanceFromStartM: 400),
            Point(id: UUID(), name: "湖边", lon: 117, lat: 31.001, category: "other",
                  description: nil, photos: [first], distanceFromStartM: 50)
        ]
        route.photos = [other, first]
        route.elevationProfile = [
            [.init(distanceM: 0, altitudeM: 10), .init(distanceM: 100, altitudeM: 30)],
            [.init(distanceM: 600, altitudeM: 50), .init(distanceM: 800, altitudeM: 60)]
        ]
        let album = TrailPhotoStop.album(route)
        XCTAssertEqual(album.map { $0.id }, [first.fileId, second.fileId, other.fileId])
        XCTAssertEqual(album.map { $0.altitude }, [20, nil, nil])
        XCTAssertEqual(album.map { $0.coordinate != nil }, [true, true, false])
    }

    @MainActor func testRouteWeatherUsesFirstTrackPointAndSkipsDemo() throws {
        let start = CLLocationCoordinate2D(latitude: 31.84779, longitude: 117.17650)
        let path = HikingGeometry.preview([[start, CLLocationCoordinate2D(latitude: 31.85, longitude: 117.17)]])
        func route(_ demo: Bool) -> HikingPublishedRoute {
            HikingPublishedRoute(id: UUID().uuidString, versionId: UUID().uuidString, versionNo: 1,
                                 title: "2026-11-24 合肥大蜀山画马线", description: nil, difficulty: "moderate",
                                 distanceM: 11900, ascentM: nil, estimatedDurationS: nil, coverage: "complete",
                                 destinationId: nil, destinationName: "大蜀山", startDistanceM: nil,
                                 routeType: "loop", geometry: path, demo: demo, evidence: nil, assignmentOrigin: nil)
        }
        let actual = try XCTUnwrap(HikingRouteDetailContent.trailhead(for: route(false)))
        XCTAssertEqual(actual.latitude, start.latitude)
        XCTAssertEqual(actual.longitude, start.longitude)
        XCTAssertNil(HikingRouteDetailContent.trailhead(for: route(true)))
        XCTAssertEqual(route(false).detailTitle, "合肥大蜀山画马线")
    }

    @MainActor func testTimelineKeepsUnmeasuredPointsBeforeFinish() {
        typealias Point = HikingOfflineWaypoints.Waypoint
        func point(_ name: String, _ distance: Double? = nil) -> Point {
            Point(id: UUID(), name: name, lon: 117, lat: 31, category: "other",
                  description: nil, photos: [], distanceFromStartM: distance)
        }
        let input = [point("起点"), point("终点"), point("石阶", 7400), point("观景台"), point("林间", 3200)]
        XCTAssertEqual(HikingRoutePublicContent.ordered(input).map(\.name), ["起点", "林间", "石阶", "观景台", "终点"])
    }

    @MainActor func testAbsentWeatherLocationDoesNotStartRequest() async {
        let weather = HikingRouteWeather()
        await weather.load(nil)
        XCTAssertNil(weather.report)
        XCTAssertFalse(weather.failed)
    }
    @MainActor func testForecastUsesSevenLocalDaysAcrossClockChange() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let today = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 7)))
        let input = try (-1...9).map { try XCTUnwrap(cal.date(byAdding: .day, value: $0, to: today)) }
        let now = today.addingTimeInterval(23 * 3600)
        let week = HikingRouteWeather.forecastWeek(input, date: \.self, now: now, zone: zone)
        XCTAssertEqual(week, Array(input[1...7]))
    }
}

extension HikingRouteDetailTests {
    @MainActor func testDirectGeometryVerifiesFileRefreshesOnceAndCaches() async throws {
        let version = UUID()
        let bytes = Data(#"{"type":"MultiLineString","coordinates":[[[117,31],[117.005,31],[117.01,31]]]}"#.utf8)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let json = """
        {"id":"\(UUID())","version_id":"\(version)","version_no":1,"title":"路线","difficulty":"easy",
         "distance_m":1000,"coverage":"complete","geometry":{"type":"MultiLineString","coordinates":[[[117,31],[117.01,31]]]},
         "geometry_object":{"size":\(bytes.count),"sha256":"\(digest)"}}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let preview = try decoder.decode(HikingPublishedRoute.self, from: Data(json.utf8))
        XCTAssertEqual(preview.geometryObject?.sha256, digest)
        let server = try XCTUnwrap(URL(string: "https://api.example.org"))
        let url = try XCTUnwrap(URL(string: "https://unit.oss-cn-beijing.aliyuncs.com/test.geojson"))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = HikingCache(root: root)
        let api = DestinationAPI(baseURL: server, accountID: nil,
            tokens: AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: server, keychainService: "Test.\(UUID())"))
        func grant(_ id: UUID) -> GeometryGrant {
            GeometryGrant(versionId: id, destinationId: nil, size: bytes.count, sha256: digest,
                          url: url, expiresAt: Date.now.addingTimeInterval(600).ISO8601Format())
        }
        let wrong = HikingGeometryResources(cache: cache, grants: .init { _, _ in [grant(UUID())] },
                                            download: { _ in XCTFail(); return bytes })
        do {
            _ = try await wrong.route(preview, api: api)
            XCTFail("Accepted a different version")
        } catch HikingOSSFileError.badResponse {}
        let corrupt = HikingGeometryResources(cache: cache, grants: .init { _, _ in [grant(version)] },
                                              download: { _ in Data(repeating: 0, count: bytes.count) })
        do {
            _ = try await corrupt.route(preview, api: api)
            XCTFail("Accepted wrong checksum")
        } catch HikingOSSFileError.corruptFile {}
        var requests = 0
        var downloads = 0
        let loader = HikingGeometryResources(cache: cache, grants: .init { _, request in
            XCTAssertEqual(request.versionIds, [version])
            requests += 1
            return [grant(version)]
        }, download: { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            downloads += 1
            if downloads == 1 { throw HikingOSSFileError.ossStatus(403) }
            return bytes
        })
        async let first = loader.route(preview, api: api)
        async let second = loader.route(preview, api: api)
        let (full, duplicate) = try await (first, second)
        XCTAssertEqual(full.geometry, duplicate.geometry)
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(downloads, 2)
        XCTAssertNil(full.geometryObject)
        XCTAssertEqual(full.geometry?.lines.first?.count, 3)
        let otherID = UUID()
        let other = try decoder.decode(HikingPublishedRoute.self, from: Data(json.replacingOccurrences(
            of: version.uuidString, with: otherID.uuidString).utf8))
        let cold = HikingGeometryResources(cache: cache, grants: .init { _, _ in XCTFail(); return [] },
                                           download: { _ in XCTFail(); return bytes })
        for item in [preview, full, other] {
            let local = try await HikingDiscoveryReader.$intent.withValue(.localOnly) {
                try await cold.route(item, api: api)
            }
            XCTAssertEqual(local.geometry, full.geometry)
            XCTAssertEqual(local.versionId, item.versionId)
        }
        let unrelated = try await cache.invalidate([UUID()], category: .resource)
        XCTAssertFalse(unrelated)
        let owner = try XCTUnwrap(UUID(uuidString: preview.id))
        let removed = try await cache.invalidate([owner], category: .resource)
        XCTAssertTrue(removed)
        cold.reset()
        do {
            _ = try await HikingDiscoveryReader.$intent.withValue(.localOnly) {
                try await cold.route(preview, api: api)
            }
            XCTFail("Withdrawn track persisted in local cache")
        } catch URLError.notConnectedToInternet {}
    }

    @MainActor func testBatchGrantsShareWindowExpireAndIsolateIdentifiers() async throws {
        let server = try XCTUnwrap(URL(string: "https://api.example.org"))
        let api = DestinationAPI(baseURL: server, accountID: nil,
            tokens: AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: server, keychainService: "Test.\(UUID())"))
        let url = try XCTUnwrap(URL(string: "https://unit.oss-cn-beijing.aliyuncs.com/a"))
        let hash = String(repeating: "a", count: 64)
        let file = HikingRouteGeometryObject(size: 5, sha256: hash)
        var calls = 0
        let route = UUID(), boundary = UUID()
        let grants = HikingGeometryGrants { _, request in
            calls += 1
            let expiry = Date.now.addingTimeInterval(calls == 2 ? 10 : 600).ISO8601Format()
            return request.versionIds.map { GeometryGrant(versionId: $0, destinationId: nil, size: 5, sha256: hash, url: url, expiresAt: expiry) }
                + request.destinationIds.map { GeometryGrant(versionId: nil, destinationId: $0, size: 5, sha256: hash, url: url, expiresAt: expiry) }
        }
        async let a = grants.grant(.route(route), expected: file, api: api, refresh: false)
        async let b = grants.grant(.boundary(boundary), expected: file, api: api, refresh: false)
        let values = try await (a,b)
        XCTAssertEqual(values.0.versionId, route)
        XCTAssertEqual(values.1.destinationId, boundary)
        _ = try await grants.grant(.route(route), expected: file, api: api, refresh: false)
        XCTAssertEqual(calls, 1)
        _ = try await grants.grant(.route(route), expected: file, api: api, refresh: true)
        XCTAssertEqual(calls, 2)
        _ = try await grants.grant(.route(route), expected: file, api: api, refresh: false)
        XCTAssertEqual(calls, 3, "A link about to expire must be renewed before download")
    }

    @MainActor func testGrantLimitAndWireFormat() async throws {
        let server = try XCTUnwrap(URL(string: "https://api.example.org"))
        let api = DestinationAPI(baseURL: server, accountID: nil,
            tokens: AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: server, keychainService: "Test.\(UUID())"))
        let url = try XCTUnwrap(URL(string: "https://unit.oss-cn-beijing.aliyuncs.com/a"))
        let file = HikingRouteGeometryObject(size: 5, sha256: String(repeating: "a", count: 64))
        let ids = (1...23).map { _ in UUID() }
        var sizes: [Int] = []
        let grants = HikingGeometryGrants { _, request in
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            let body = try JSONDecoder().decode([String:[UUID]].self, from: encoder.encode(request))
            XCTAssertEqual(body["destination_ids"], [])
            XCTAssertEqual(body["version_ids"], request.versionIds)
            sizes.append(request.versionIds.count)
            return request.versionIds.map {
                GeometryGrant(versionId: $0, destinationId: nil, size: file.size, sha256: file.sha256,
                              url: url, expiresAt: Date.now.addingTimeInterval(600).ISO8601Format())
            }
        }
        let tasks = ids.map { id in
            Task { @MainActor in try await grants.grant(.route(id), expected: file, api: api, refresh: false) }
        }
        for (id, task) in zip(ids, tasks) {
            let grant = try await task.value
            XCTAssertEqual(grant.versionId, id)
        }
        XCTAssertTrue(sizes.allSatisfy { (1...20).contains($0) })
        XCTAssertEqual(sizes.reduce(0, +), ids.count)
        XCTAssertGreaterThanOrEqual(sizes.count, 2)
    }
}
