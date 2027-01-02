import CryptoKit
import CoreLocation
import XCTest
@testable import HikingApp

nonisolated final class HikingRouteDetailTests: XCTestCase {
    @MainActor func testTrailLinksShareFlightsAndRefreshOnlyOnMiss() async throws {
        let album = (0..<21).map { _ in
            TrailPhotoStop(photo: .init(fileId: UUID(), thumbnailFileId: UUID()), point: nil, altitude: nil)
        }
        let links = TrailPhotoLinks()
        let ids = TrailPhotoLinks.batch(album, at: 0)
        XCTAssertEqual(ids.count, 20)
        XCTAssertEqual(TrailPhotoLinks.batch(album, at: 19), ids)
        let tail = TrailPhotoLinks.batch(album, at: 20)
        XCTAssertEqual(tail.count, 1)
        var calls: [[UUID]] = []
        let fetch: @MainActor ([UUID]) async throws -> [HikingOfflineFileLink] = { batch in
            calls.append(batch)
            let n = calls.count
            try await Task.sleep(for: .milliseconds(10))
            return batch.reversed().map { id in
                HikingOfflineFileLink(fileId: id, url: URL(string: "https://example.test/\(n)/\(id)")!,
                    expiresAt: Date().addingTimeInterval(n == 3 ? -1 : 600).ISO8601Format(), size: 100, sha256: "")
            }
        }
        let first = Task { @MainActor in try await links.link(for: ids[0], batch: ids, fetch: fetch) }
        let second = try await links.link(for: ids[1], batch: ids, fetch: fetch)
        let initial = try await first.value
        XCTAssertEqual(initial.fileId, ids[0])
        XCTAssertEqual(second.fileId, ids[1])
        for id in ids { _ = try await links.link(for: id, batch: ids, fetch: fetch) }
        XCTAssertEqual(calls, [ids])
        _ = try await links.link(for: tail[0], batch: tail, fetch: fetch)
        XCTAssertEqual(calls, [ids, tail])
        _ = try await links.link(for: ids[0], batch: ids, rejecting: initial.url, fetch: fetch)
        _ = try await links.link(for: ids[1], batch: ids, fetch: fetch)
        XCTAssertEqual(calls, [ids, tail, ids, ids])
    }

    @MainActor func testArrowFollowsMileageWithoutConnectingTrackGaps() throws {
        let a = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        let b = CLLocationCoordinate2D(latitude: 0, longitude: 0.001)
        let c = CLLocationCoordinate2D(latitude: 0, longitude: 1)
        let d = CLLocationCoordinate2D(latitude: 0.003, longitude: 1)
        let path = RouteArrowPath([[a, a, b], [c, d]])
        let east = try XCTUnwrap(path.position(0.125))
        XCTAssertEqual(east.coordinate.longitude, 0.0005, accuracy: 0.00001)
        XCTAssertEqual(east.angle, 90, accuracy: 0.1)
        let north = try XCTUnwrap(path.position(0.625))
        XCTAssertEqual(north.coordinate.latitude, 0.0015, accuracy: 0.00002)
        XCTAssertEqual(north.coordinate.longitude, 1, accuracy: 0.00001)
        XCTAssertEqual(north.angle, 0, accuracy: 0.1)
        XCTAssertNil(RouteArrowPath([[a, a]]).position(0.5))
    }

    @MainActor func testRouteHeadingSeparatesOnlyNamedTraverses() throws {
        func heading(_ name: String, type: String) throws -> (title: String, endpoints: String?) {
            let data = Data("""
            {"id":"r","versionId":"v","versionNo":1,"title":"\(name)","routeType":"\(type)","difficulty":"easy","distanceM":800,"coverage":"complete"}
            """.utf8)
            return try JSONDecoder().decode(HikingPublishedRoute.self, from: data).heading
        }
        let parts = try heading("武功山正穿（沈子村-龙山村）", type: "point_to_point")
        XCTAssertEqual(parts.title, "武功山正穿")
        XCTAssertEqual(parts.endpoints, "沈子村 → 龙山村")
        XCTAssertNil(try heading("环线（冬季）", type: "loop").endpoints)
    }

    @MainActor func testElevationFeedbackScalesWithinRoute() {
        let levels = [10.0, 60, 110].map { RouteDetailCursor.intensity(altitude: $0, low: 10, high: 110) }
        XCTAssertLessThan(levels[0], levels[1])
        XCTAssertLessThan(levels[1], levels[2])
        XCTAssertTrue(levels.allSatisfy { (0...1).contains($0) })
        XCTAssertTrue(RouteDetailCursor.intensity(altitude: 50, low: 50, high: 50).isFinite)
    }

    @MainActor func testTrailDurationPrefersProvidedTime() {
        XCTAssertEqual(TrailDuration(provided: nil, distance: 24900, ascent: 1800)?.compact, "9h 30m")
        XCTAssertEqual(TrailDuration(provided: 3600, distance: 4000, ascent: nil)?.compact, "1h")
        XCTAssertEqual(TrailDuration(provided: 900, distance: 0, ascent: nil)?.compact, "15m")
        XCTAssertEqual(TrailDuration(provided: 6120, distance: 24900, ascent: 1800)?.seconds, 6120)
        XCTAssertEqual(TrailDuration(provided: nil, distance: 24900, ascent: 1800)?.seconds, 34200)
        XCTAssertEqual(TrailDuration(provided: 0, distance: 4000, ascent: nil)?.seconds, 3600)
        XCTAssertNil(TrailDuration(provided: nil, distance: 0, ascent: nil))
    }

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
        let summary = RouteElevationSummary(route.elevationProfile ?? [])
        XCTAssertEqual(summary.gain, 30)
        XCTAssertEqual(summary.loss, 0)
        XCTAssertEqual(summary.low, 10)
        XCTAssertEqual(summary.high, 60)
        XCTAssertNil(RouteElevationSummary([]).gain)
        let album = TrailPhotoStop.album(route)
        XCTAssertEqual(album.map { $0.id }, [first.fileId, second.fileId, other.fileId])
        XCTAssertEqual(album.map { $0.altitude }, [20, nil, nil])
        XCTAssertEqual(album.map { $0.coordinate != nil }, [true, true, false])
        let extra = Point.Photo(fileId: UUID(), thumbnailFileId: UUID())
        route.waypoints?.append(Point(id: UUID(), name: "标注点", lon: 117, lat: 31, category: "water",
                                      description: nil, photos: [], distanceFromStartM: 30))
        route.waypoints?.append(Point(id: UUID(), name: "林间", lon: 117, lat: 31, category: "other",
                                      description: nil, photos: [other, extra], distanceFromStartM: 700))
        let standalone = Point.Photo(fileId: UUID(), thumbnailFileId: UUID())
        route.photos = [other, first, standalone]
        let items = TrailHighlight.make(route, album: TrailPhotoStop.album(route))
        XCTAssertEqual(items.map(\.count), [0, 1, 1, 2, 1])
        XCTAssertEqual(items.map(\.index), [nil, 0, 1, 2, 4])
        XCTAssertEqual(items.first?.name, L10n.ui("水源"))
        XCTAssertNil(items.last?.point)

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
