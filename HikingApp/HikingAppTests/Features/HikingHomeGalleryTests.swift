import XCTest
@testable import HikingApp

nonisolated final class HikingHomeGalleryTests: XCTestCase {
    @MainActor func testPlacePhotosLeadAndSupplementalRoutesUseTheirOwnVersions() throws {
        let json = """
        {"id":"p","name":"狼山","aliases":[],"region_code":"A","status":"published",
         "revision":1,"published_route_count":2,
         "guide":{"photos":["https://example.org/a","https://example.org/a","https://example.org/b"]},
         "preview_routes":[{"id":"r","version_id":"v","version_no":1,"title":"环线",
           "difficulty":"easy","coverage":"complete","distance_m":800,"destination_id":"p"}]}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let place = try decoder.decode(HikingDestination.self, from: Data(json.utf8))
        var route = try XCTUnwrap(place.previewRoutes?.first)
        let photo = HikingRoutePhotoStrip.Photo(fileId: UUID(), thumbnailFileId: UUID())
        let base = try XCTUnwrap(URL(string: "https://example.invalid"))
        let tokens = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: base,
                                       keychainService: "Hiking.HomeGalleryTests")
        let api = DestinationAPI(baseURL: base, accountID: nil, tokens: tokens)
        let cover = HikingRoutePublicThumbnail.homeDisplay(api: api, route: route, photo: photo,
                                                           size: CGSize(width: 370, height: 205))
        XCTAssertEqual(cover.fileID, photo.fileId)
        XCTAssertTrue(cover.usesDisplay)
        XCTAssertEqual(HikingRoutePublicThumbnail.displayPixels, 1920)
        route.photos = [photo, photo]
        XCTAssertEqual(HomePlacePhoto.gallery(place: place, routes: [route]).count, 3)
        route.photos = (0..<12).map { _ in .init(fileId: UUID(), thumbnailFileId: UUID()) }
        let gallery = HomePlacePhoto.gallery(place: place, routes: [route])
        XCTAssertEqual(gallery.count, 9)
        guard case .place(let first) = gallery[0], case .place(let second) = gallery[1],
              case .route(let source, _) = gallery[2] else { return XCTFail("Unexpected photo order") }
        XCTAssertEqual(first.lastPathComponent, "a")
        XCTAssertEqual(second.lastPathComponent, "b")
        XCTAssertEqual(source.versionId, "v")
    }
}

extension HikingHomeGalleryTests {
    @MainActor func testPartialPlaceLoadsRemainingPagesOnceAndKeepsVisibleOrder() async throws {
        let decoder = JSONDecoder()
        let place = try decoder.decode(HikingDestination.self, from: Data("""
        {"id":"p","name":"湘湖","aliases":[],"regionCode":"A","status":"published",
         "revision":1,"publishedRouteCount":4}
        """.utf8))
        let routes = try (1...4).map { n in
            try decoder.decode(HikingPublishedRoute.self, from: Data("""
            {"id":"r\(n)","versionId":"v\(n)","versionNo":1,"title":"线路","difficulty":"easy",
             "coverage":"complete","distanceM":800,"destinationId":"p"}
            """.utf8))
        }
        let existing = [routes[2], routes[1], routes[0]]
        var state = HomePlaceRoutes()
        do {
            try await state.complete(place: place, existing: existing) { _ in throw URLError(.timedOut) }
            XCTFail("Expected network failure")
        } catch { XCTAssertEqual((error as? URLError)?.code, .timedOut) }
        XCTAssertEqual(state.merged(existing, place: place).count, 3)
        var calls = 0
        try await state.complete(place: place, existing: existing) { cursor in
            calls += 1
            if cursor == nil { return .init(items: existing, nextCursor: "next") }
            XCTAssertEqual(cursor, "next")
            return .init(items: [routes[1], routes[3], routes[3]], nextCursor: nil)
        }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(state.merged(existing, place: place).map(\.id), ["r3","r2","r1","r4"])
        for initial in [existing, routes] {
            try await state.complete(place: place, existing: initial) { _ in
                XCTFail("Already complete")
                return .init(items: [], nextCursor: nil)
            }
            XCTAssertEqual(state.merged(initial, place: place).count, 4)
        }
    }
}
