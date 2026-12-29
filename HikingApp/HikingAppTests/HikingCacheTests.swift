import SwiftUI
import XCTest
@testable import HikingApp

nonisolated final class HikingCacheTests: XCTestCase {
    private let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    override func tearDown() { try? FileManager.default.removeItem(at: root); super.tearDown() }

    func testPersistentAtomicEntryAndCleanupBoundary() async throws {
        let first = HikingCache(root: root)
        let key = HikingCacheKey(.api, scope: "public", parts: ["甲","b"])
        let gen = await first.generation(for: key)
        let wrote = await first.store(Data("first".utf8), for: key, generation: gen, metadata: ["etag":"A"])
        XCTAssertTrue(wrote)
        let second = HikingCache(root: root)
        let read = await second.read(key)
        XCTAssertEqual(read?.data, Data("first".utf8))
        XCTAssertEqual(read?.metadata["etag"], "A")
        let file = root.appendingPathComponent("user.gpx")
        try Data([99]).write(to: file)
        let size = try await second.clear(.api)
        XCTAssertEqual(size, 5)
        let late = await second.store(Data([1]), for: key, generation: gen)
        XCTAssertFalse(late)
        XCTAssertEqual(try Data(contentsOf: file), Data([99]))
    }

    func testLimitsAndIsolation() async throws {
        let cache = HikingCache(root: root, limits: [.api:20])
        for n in 1...6 {
            let key = HikingCacheKey(.api, scope:"public", parts: ["abc",String(n)])
            let stored = await cache.store(Data(repeating: 1, count: 6), for:key, generation:0)
            XCTAssertTrue(stored)
        }
        let size = try await cache.usage(.api)
        XCTAssertLessThanOrEqual(size,20)
        let privateWrite = await cache.store(Data([0]), for:.init(.api, scope:"alice", parts:["abc","1"]), generation:0)
        XCTAssertFalse(privateWrite)
        XCTAssertNotEqual(HikingCacheKey.digest(["a","b:c"]), HikingCacheKey.digest(["a:b","c"]))
    }

    func testPolicyBoundaries() throws {
        for path in ["routes/nearby/","plans/","me/routes/","destinations/not-an-id/","map-chat/","routes/1/withdraw/"] {
            XCTAssertNil(DiscoveryPolicy(path:path, search:false))
        }
        let policy = try XCTUnwrap(DiscoveryPolicy(path:"routes/",search:false))
        let date = Date()
        func lifetime(_ controls: String, vary: String = "Accept-Language") -> DiscoveryLifetime? {
            DiscoveryLifetime(.init(data:Data([1]),storedAt:date,
                 metadata:["cache-control":controls,"age":"240","vary":vary]),policy:policy)
        }
        XCTAssertNil(lifetime("private,no-store"))
        XCTAssertNil(lifetime("max-age=300",vary:"*"))
        XCTAssertNil(lifetime("max-age=300",vary:"X-Account"))
        let valid = try XCTUnwrap(lifetime("max-age=300, stale-while-revalidate=120, stale-if-error=500"))
        XCTAssertEqual(valid.freshUntil,date.addingTimeInterval(60))
        XCTAssertEqual(valid.previewUntil,date.addingTimeInterval(180))
        XCTAssertEqual(valid.fallbackUntil,date.addingTimeInterval(560))
        XCTAssertEqual(lifetime("max-age=300,must-revalidate,stale-if-error=1000")?.fallbackUntil,date.addingTimeInterval(60))
        XCTAssertLessThan(try XCTUnwrap(lifetime("no-cache")?.freshUntil),date)
    }
}

private actor DiscoveryMock {
    var responses: [(Int, String, String)]
    var calls = [String]()
    init(_ responses: [(Int,String,String)]) { self.responses = responses }
    func send(_ request: URLRequest) async throws -> (Data,URLResponse) {
        calls.append(request.value(forHTTPHeaderField: "If-None-Match") ?? "-")
        guard !responses.isEmpty else { throw URLError(.badServerResponse) }
        let (code, text, control) = responses.removeFirst()
        if code == -1 { throw URLError(.notConnectedToInternet) }
        try await Task.sleep(for:.milliseconds(40))
        return (Data(text.utf8),HTTPURLResponse(url:request.url!,statusCode:code,httpVersion:nil,
              headerFields:["Retry-After":"12","Cache-Control":control,"ETag":"W/\"demo\"","Vary":"Accept-Language, Accept-Encoding, Authorization, Cookie, Accept"])!)
    }
}

nonisolated final class HikingDiscoveryReaderTests: XCTestCase {
    @MainActor private func read(_ reader: HikingDiscoveryReader, query: String = "") async throws -> String {
        let request = URLRequest(url:URL(string:"https://example.org/routes/"+query)!)
        return try await reader.read(request,policy:DiscoveryPolicy(path:"routes/",search:!query.isEmpty)!,owner:nil,
                                     onCache:{_ in}) { String(decoding:$0,as:UTF8.self) }
    }

    @MainActor func testMapWindowReusesDiskAcrossReaders() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let mock = DiscoveryMock([(200, "window", "private, max-age=300")])
        let request = URLRequest(url: URL(string: "https://example.org/map-window/?west=120000")!)
        let policy = try XCTUnwrap(DiscoveryPolicy(path: "map-window/", search: false))
        for _ in 0..<2 {
            let reader = HikingDiscoveryReader(cache: HikingCache(root: root), transport: { try await mock.send($0) })
            let text = try await reader.read(request, policy: policy, owner: nil, onCache: { _ in }) {
                String(decoding: $0, as: UTF8.self)
            }
            XCTAssertEqual(text, "window")
        }
        let calls = await mock.calls
        XCTAssertEqual(calls.count, 1)
    }

    @MainActor func testOneTransferCancellationAnd304() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let mock = DiscoveryMock([(200,"body","max-age=300"),(304,"","max-age=300")])
        let reader = HikingDiscoveryReader(cache:HikingCache(root:root),transport:{ try await mock.send($0) })
        let requests = (0..<10).map { _ in Task { try await self.read(reader) } }
        try await Task.sleep(for:.milliseconds(15))
        requests[0].cancel()
        for task in requests.dropFirst() {
            let response = try await task.value
            XCTAssertEqual(response,"body")
        }
        let hot = try await read(reader)
        XCTAssertEqual(hot,"body")
        let refreshed = try await HikingDiscoveryReader.$intent.withValue(.refresh) { try await self.read(reader) }
        XCTAssertEqual(refreshed,"body")
        let calls = await mock.calls
        XCTAssertEqual(calls,["-","W/\"demo\""])
    }

    @MainActor func testNoStoreAndMissingBodyRepair() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let mock = DiscoveryMock([(200,"a","no-store"),(304,"","max-age=120"),(200,"b","max-age=120")])
        let reader = HikingDiscoveryReader(cache:HikingCache(root:root),transport:{ try await mock.send($0) })
        let first = try await read(reader)
        let second = try await read(reader)
        XCTAssertEqual(first,"a")
        XCTAssertEqual(second,"b")
        let calls = await mock.calls
        XCTAssertEqual(calls,["-","-","-"])
    }

    @MainActor func testHistoryThenDenyAndNoSearchOnDisk() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let cache = HikingCache(root:root)
        let mock = DiscoveryMock([(200,"old","max-age=0,stale-if-error=300"),(503,"",""),(403,"",""),(200,"new","max-age=60")])
        let reader = HikingDiscoveryReader(cache:cache,transport:{ try await mock.send($0) })
        _ = try await read(reader)
        let old = try await read(reader)
        XCTAssertEqual(old,"old")
        do { _ = try await read(reader); XCTFail() } catch DestinationAPIError.http(403,_) {}
        _ = try await read(reader,query:"?q=abc")
        let bytes = try await cache.usage(.api)
        XCTAssertEqual(bytes,0)
    }
}

nonisolated final class HikingCacheManagementTests: XCTestCase {
    @MainActor func testCleanupIsScopedAndRepeatedClicksAreCoalesced() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let cache = HikingCache(root:root)
        let model = HikingStorageManager(cache:cache)
        let image = HikingCacheKey(.image,scope:"public",parts:["image"])
        let track = HikingCacheKey(.resource,scope:"public",parts:["track"])
        await cache.store(Data([12]),for:image,generation:0)
        await cache.store(Data([8,9]),for:track,generation:0)
        await model.scan()
        XCTAssertEqual(model.sizes[.image],1)
        model.clear([.image])
        model.clear([.resource])
        while model.running || model.scanning { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertEqual(model.sizes[.image],0)
        XCTAssertEqual(model.sizes[.resource],2)
        XCTAssertEqual(model.completed,1)
    }

    @MainActor func testIsolatedDjangoReader() async throws {
        guard let endpoint = ProcessInfo.processInfo.environment["HK31_LOCAL_PORT"], let port = UInt16(endpoint),
              let base = URL(string:"http://127.0.0.1:\(port)") else { throw XCTSkip("仅在运行隔离 Django 实例时执行") }
        let auth = AuthTokenProvider(transport:URLSessionNetworkTransport(),baseURL:base,
                                     keychainService:"HK31.fixture.\(UUID().uuidString)")
        let api = DestinationAPI(baseURL:base,accountID:nil,tokens:auth)
        let regions = try await api.regions()
        let before = await HikingCache.shared.metrics
        let second = try await api.regions()
        let warm = await HikingCache.shared.metrics
        XCTAssertEqual(regions.items.count,second.items.count)
        XCTAssertEqual(before.network,warm.network)
        let refreshed = try await HikingDiscoveryReader.$intent.withValue(.refresh) { try await api.regions() }
        let after = await HikingCache.shared.metrics
        XCTAssertEqual(regions.items.count,refreshed.items.count)
        XCTAssertEqual(after.validated,before.validated+1)
        let page: HikingCatalogSync.Page = try await api.send("resource-changes/",method:"GET",body:nil as String?)
        XCTAssertFalse(page.nextCursor.isEmpty)
        let routes = try await api.homeRoutes()
        if ProcessInfo.processInfo.environment["HK_P1_MOCK_OSS"] == "1" {
            let route = try XCTUnwrap(routes.items.first)
            let placeID = try XCTUnwrap(route.destinationId)
            let place = try await api.destination(placeID)
            XCTAssertNotNil(route.geometryObject)
            XCTAssertNotNil(place.boundaryObject)
            let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let resources = HikingGeometryResources(cache: HikingCache(root: root)) { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(url.host, "fixture.oss-cn-beijing.aliyuncs.com")
                let (data, _) = try await URLSession.shared.data(from: base.appending(path: "objects" + url.path))
                return data
            }
            async let track = resources.route(route, api: api)
            async let boundary = resources.boundary(place, api: api)
            let (complete, rings) = try await (track, boundary)
            XCTAssertNil(complete.geometryObject)
            XCTAssertEqual(complete.geometry?.hasValidReferenceGeometry, true)
            XCTAssertFalse(rings.polygons.isEmpty)
            let metadata: HikingPublishedRoute = try await api.send("route-versions/\(route.versionId)/",
                                                                     method: "GET", body: nil as String?)
            XCTAssertEqual(metadata.geometryObject, route.geometryObject)
            let detail = try await resources.route(metadata, api: api)
            XCTAssertEqual(detail.geometry, complete.geometry)
        } else if let route = routes.items.first {
            let detail = try await api.routeVersion(route.versionId)
            XCTAssertEqual(route.id,detail.id)
        }
    }
}

nonisolated final class HikingCacheOptimizationTests: XCTestCase {
    func testOnlyMatchingListsAndDetailsAreEvicted() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = HikingCache(root: root)
        let changes = UUID(), other = UUID()
        let list = HikingCacheKey(.api, scope: "public", parts: ["list"])
        let detail = HikingCacheKey(.api, scope: "public", parts: ["detail"])
        let independent = HikingCacheKey(.api, scope: "public", parts: ["other"])
        let body = try JSONEncoder().encode(["id": other])
        await cache.store(try JSONEncoder().encode(["items": [changes, other]]), for: list, generation: 0)
        await cache.store(try JSONEncoder().encode(["id": changes]), for: detail, generation: 0)
        await cache.store(try JSONEncoder().encode(["id": changes]), for: independent, generation: 0)
        await cache.store(body, for: independent, generation: 0)
        let unrelated = try await cache.invalidateAPI([UUID()])
        XCTAssertFalse(unrelated)
        let changed = try await cache.invalidateAPI([changes])
        XCTAssertTrue(changed)
        let a = await cache.read(list), b = await cache.read(detail), c = await cache.read(independent)
        XCTAssertNil(a)
        XCTAssertNil(b)
        XCTAssertEqual(c?.data, body)
        let bytes = try await cache.usage(.api)
        XCTAssertEqual(bytes, Int64(body.count))
    }
}

extension HikingDiscoveryReaderTests {
    @MainActor func testExpiredCursorPreservesItemsButRestartsAtFirstPage() async {
        let model = DiscoveryResults<String>()
        await model.load(more:false) { _, _ in HikingPage(items:["old"], nextCursor:"expired") }
        await model.load(more:true) { _, _ in HikingPage(items:["second"], nextCursor:"expired-3") }
        var requests: [String?] = []
        await model.load(more:true) { cursor, _ in
            requests.append(cursor)
            XCTAssertEqual(model.items, ["old","second"])
            if cursor != nil { throw DestinationAPIError.http(400, nil) }
            XCTAssertEqual(HikingDiscoveryReader.intent, .refresh)
            return HikingPage(items:["new"], nextCursor:nil)
        }
        XCTAssertEqual(requests, ["expired-3",nil])
        XCTAssertNil(model.cursor)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.items, ["new"])
    }

    @MainActor func testLocalOnlyPreviewAndRefreshWithoutDiskLeak() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let mock = DiscoveryMock([(200,"yesterday","max-age=0,stale-if-error=90,stale-while-revalidate=60"),
                                  (200,"today","max-age=300")])
        let reader = HikingDiscoveryReader(cache:HikingCache(root: root),transport:{ try await mock.send($0) })
        _ = try await read(reader)
        let local = try await HikingDiscoveryReader.$intent.withValue(.localOnly) { try await self.read(reader) }
        XCTAssertEqual(local,"yesterday")
        let painted = expectation(description:"old content rendered before validation")
        let refreshed = try await HikingDiscoveryReader.$preview.withValue({ value, _ in
            XCTAssertEqual(value as? String, "yesterday")
            painted.fulfill()
        }) { try await self.read(reader) }
        await fulfillment(of: [painted], timeout: 1)
        XCTAssertEqual(refreshed,"today")
        let calls = await mock.calls
        XCTAssertEqual(calls,["-","W/\"demo\""])
    }
}

extension HikingCacheManagementTests {
    @MainActor func testLateRestoreCannotUndoNewerDenial() async throws {
        let server = URL(string:"https://\(UUID().uuidString).invalid")!
        let id = UUID()
        let ns = HikingRouteAccess.namespace(server)
        let key = "hiking.catalog.access.\(ns).\(id)"
        defer {
            HikingOfflineRouteStore.shared.unblock(routeID:id,server:server)
            UserDefaults.standard.removeObject(forKey:key)
        }
        func apply(_ op: String, _ revision: Int64) async throws {
            let event = HikingCatalogSync.Event(target:.init(kind:"route",id:id),operation:op,visibilityRevision:revision)
            try await HikingCatalogSync.shared.apply(.init(events:[event],nextCursor:"a",hasMore:false,
                                                            resetRequired:false),server:server)
        }
        try await apply("deny",8)
        try await apply("restore",7)
        XCTAssertTrue(HikingRouteAccess.isBlocked(routeID:id,server:server))
        try await apply("restore",9)
        try await apply("deny",8)
        XCTAssertFalse(HikingRouteAccess.isBlocked(routeID:id,server:server))
    }
}

extension HikingCacheManagementTests {
    @MainActor func testStorageScreenNormalAndAccessibility() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil }
        let base = URL(string:"https://hk31.invalid")!
        let auth = AuthTokenProvider(transport:URLSessionNetworkTransport(),baseURL:base,
                                     keychainService:"HK31.storage.\(UUID().uuidString)")
        let api = DestinationAPI(baseURL:base,accountID:nil,tokens:auth)
        for large in [false, true] {
            let root = NavigationStack { HikingStorageView(api:api, pendingCount:3) }
                .environment(\.locale,Locale(identifier:"zh_CN"))
                .dynamicTypeSize(large ? .accessibility3 : .large)
            window.overrideUserInterfaceStyle = large ? .dark : .light
            window.rootViewController = UIHostingController(rootView:root)
            window.makeKeyAndVisible()
            for _ in 0..<100 {
                if HikingStorageManager.shared.sizes.count == HikingCacheCategory.allCases.count,
                   !HikingStorageManager.shared.scanning { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertEqual(HikingStorageManager.shared.sizes.count, HikingCacheCategory.allCases.count)
            try await Task.sleep(for: .milliseconds(450))
            let image = UIGraphicsImageRenderer(bounds:window.bounds).image { _ in
                XCTAssertTrue(window.drawHierarchy(in:window.bounds,afterScreenUpdates:true))
            }
            XCTAssertGreaterThan(try XCTUnwrap(image.pngData()).count,8000)
            let attachment = XCTAttachment(image:image)
            attachment.name = large ? "HK31-storage-large" : "HK31-storage"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}

extension HikingDiscoveryReaderTests {
    @MainActor func testUnexpected304StopsAfterSingleRepair() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let mock = DiscoveryMock([(304,"","max-age=300"),(304,"","max-age=300")])
        let reader = HikingDiscoveryReader(cache:HikingCache(root:root), transport:{ try await mock.send($0) })
        do { _ = try await read(reader); XCTFail("Cannot use an unsolicited 304") }
        catch DestinationAPIError.response {}
        let calls = await mock.calls
        XCTAssertEqual(calls, ["-", "-"])
    }
}

extension HikingCacheOptimizationTests {
    func testPrefetchUsesRollingAdmissionBudget() {
        var budget = HikingPrefetchBudget(limit: 10)
        XCTAssertTrue(budget.reserve(6, at: 0))
        XCTAssertTrue(budget.reserve(4, at: 30))
        XCTAssertFalse(budget.reserve(1, at: 299))
        XCTAssertFalse(budget.reserve(7, at: 300))
        XCTAssertTrue(budget.reserve(6, at: 300))
        XCTAssertFalse(budget.reserve(0, at: 330))
        XCTAssertTrue(budget.reserve(4, at: 330))
    }
}

@MainActor
private final class HK31Clock {
    var date = Date()
}

extension HikingDiscoveryReaderTests {
    @MainActor func testT003T016T031TimeBoundariesRollbackAndAge() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let clock = HK31Clock()
        let cache = HikingCache(root:root)
        let mock = DiscoveryMock([(200,"home","max-age=300, stale-if-error=86100"),(200,"updated","max-age=300")])
        let reader = HikingDiscoveryReader(cache:cache,now:{clock.date},transport:{ try await mock.send($0) })
        _ = try await read(reader)
        let key = HikingCacheKey(.api,scope:"public",parts:["https://example.org/routes/",
            Locale.preferredLanguages.first ?? "zh-Hans","","anonymous"])
        await cache.memoryWarning()
        let stored = await cache.read(key)
        let original = try XCTUnwrap(stored)
        let policy = try XCTUnwrap(DiscoveryPolicy(path:"routes/", search:false))
        var history: Date?
        func local(_ seconds: TimeInterval) async throws -> String {
            clock.date = original.storedAt.addingTimeInterval(seconds)
            return try await HikingDiscoveryReader.$intent.withValue(.localOnly) {
                try await reader.read(URLRequest(url:URL(string:"https://example.org/routes/")!),policy:policy,
                    owner:nil,onCache:{history = $0}) { String(decoding:$0,as:UTF8.self) }
            }
        }
        let fresh = try await local(299)
        XCTAssertEqual(fresh,"home"); XCTAssertNil(history)
        let previous = try await local(300)
        XCTAssertEqual(previous,"home"); XCTAssertEqual(history,original.storedAt)
        do { _ = try await local(86400); XCTFail() } catch URLError.notConnectedToInternet {}
        let aged = try XCTUnwrap(DiscoveryLifetime(.init(data:original.data,storedAt:original.storedAt,
            metadata:["cache-control":"max-age=300","age":"240"]), policy:policy))
        XCTAssertTrue(original.storedAt.addingTimeInterval(59) < aged.freshUntil)
        XCTAssertFalse(original.storedAt.addingTimeInterval(60) < aged.freshUntil)
        do { _ = try await local(-600); XCTFail() } catch URLError.notConnectedToInternet {}
        clock.date = Date()
        let updated = try await read(reader)
        XCTAssertEqual(updated,"updated")
        let calls = await mock.calls
        XCTAssertEqual(calls,["-","-"])
    }

    @MainActor func testT004FiveSecondRefreshRetainsOldContent() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let reader = HikingDiscoveryReader(cache:HikingCache(root:root), transport: { request in
            let validating = request.value(forHTTPHeaderField:"If-None-Match") != nil
            if validating { try await Task.sleep(for:.seconds(5)) }
            return (Data((validating ? "v2" : "v1").utf8),
                    HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,
                      headerFields:["ETag":validating ? "\"2\"" : "\"1\"","Cache-Control":"max-age=0,stale-while-revalidate=30"])!)
        })
        _ = try await read(reader)
        let start = ContinuousClock.now
        var painted = [String]()
        let refreshed = try await HikingDiscoveryReader.$preview.withValue({ value, stamp in
            XCTAssertLessThan(start.duration(to:.now),.seconds(2))
            XCTAssertLessThanOrEqual(stamp,Date())
            painted.append(value as? String ?? "")
        }) { try await self.read(reader) }
        painted.append(refreshed)
        XCTAssertEqual(painted,["v1","v2"])
    }

    @MainActor func testT021OrderLanguageAndEnvironment() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let mock = DiscoveryMock((0..<6).map { (200,String($0),"max-age=300") })
        let reader = HikingDiscoveryReader(cache:HikingCache(root:root),transport:{try await mock.send($0)})
        let variants = [("a","zh","area=A&v=1&v=2"),("a","en","area=A&v=1&v=2"),("a","zh","area=A&v=2&v=1"),
                        ("b","zh","area=A&v=1&v=2"),("a","zh","area=B"),("a","zh","area=B&cursor=second")]
        for n in Array(variants.indices) + Array(variants.indices.reversed()) {
            let (host,lang,query) = variants[n]
            var request = URLRequest(url:URL(string:"https://\(host).invalid/routes/?\(query)")!)
            request.setValue(lang,forHTTPHeaderField:"Accept-Language")
            let result = try await reader.read(request,policy:DiscoveryPolicy(path:"routes/",search:false)!,
                owner:nil,onCache:nil) { String(decoding:$0,as:UTF8.self) }
            XCTAssertEqual(result,String(n))
        }
        let calls = await mock.calls
        XCTAssertEqual(calls.count,6)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath:root.path).allSatisfy { !$0.contains("area") })
    }

    @MainActor func testT022LatePageCannotAppendToDifferentRegion() async throws {
        let sample = #"{"id":"B","name":"山","aliases":[],"regionCode":"B","status":"published","revision":1,"publishedRouteCount":1}"#
        let item = try JSONDecoder().decode(HikingDestination.self,from:Data(sample.utf8))
        let page = DiscoveryResults<HikingDestination>()
        await page.load(more:false) { _,_ in HikingPage(items:[],nextCursor:"A2") }
        let later = Task { await page.load(more:true) { _,_ in
            try await Task.sleep(for:.milliseconds(120))
            return HikingPage(items:[item],nextCursor:"A3")
        }}
        try await Task.sleep(for:.milliseconds(30))
        page.reset()
        await page.load(more:false) { _,_ in HikingPage(items:[item,item],nextCursor:"B2") }
        await later.value
        XCTAssertEqual(page.items.map(\.id),["B"])
        XCTAssertEqual(page.cursor,"B2")
        await page.load(more:true) { _,_ in HikingPage(items:[item],nextCursor:"B3") }
        await page.load(more:true) { _,_ in HikingPage(items:[item],nextCursor:"B2") }
        XCTAssertNil(page.cursor)
    }

    @MainActor func testT025EmptySearchCannotOutlive60Seconds() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let clock = HK31Clock()
        let cache = HikingCache(root:root)
        let empty = #"{"code":0,"data":{"items":[]}}"#
        let mock = DiscoveryMock([(200,empty,"max-age=600,stale-if-error=600"),(403,"",""),(503,"","")])
        let reader = HikingDiscoveryReader(cache:cache,now:{clock.date},transport:{ try await mock.send($0) })
        _ = try await read(reader,query:"?q=private")
        clock.date.addTimeInterval(59)
        _ = try await read(reader,query:"?q=private")
        clock.date.addTimeInterval(1)
        do { _ = try await read(reader,query:"?q=private"); XCTFail() } catch DestinationAPIError.http(403,_) {}
        do { _ = try await read(reader,query:"?q=private"); XCTFail() } catch DestinationAPIError.http(503,_) {}
        let size = try await cache.usage(.api)
        XCTAssertEqual(size,0)
        XCTAssertNil(DiscoveryPolicy(path:"routes/nearby/", search:false))
    }

    @MainActor func testT032NoCacheMustRevalidateNoStore() async throws {
        for directive in ["no-cache","max-age=0,must-revalidate,stale-if-error=900","no-store"] {
            let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:root) }
            let mock = DiscoveryMock([(200,"start","max-age=10"),(200,"new",directive)])
            let reader = HikingDiscoveryReader(cache:HikingCache(root:root),transport:{ try await mock.send($0) })
            _ = try await read(reader)
            _ = try await HikingDiscoveryReader.$intent.withValue(.refresh) { try await self.read(reader) }
            let cold = HikingCache(root:root)
            let offline = HikingDiscoveryReader(cache:cold,transport:{ _ in throw URLError(.notConnectedToInternet) })
            do { _ = try await read(offline); XCTFail(directive) } catch URLError.notConnectedToInternet {}
            let bytes = try await cold.usage(.api)
            XCTAssertEqual(bytes,directive == "no-store" ? 0 : 3)
        }
    }

    @MainActor func testT041CooldownAndFallbackBudget() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let clock = HK31Clock()
        let mock = DiscoveryMock([(200,"existing","max-age=0,stale-if-error=180"),(429,"",""),(503,"",""),(-1,"","")])
        let reader = HikingDiscoveryReader(cache:HikingCache(root:root),now:{clock.date},transport:{ try await mock.send($0) })
        _ = try await read(reader)
        for _ in 0..<8 {
            do { _ = try await read(reader); XCTFail() } catch DestinationAPIError.http(429,_) {}
        }
        clock.date.addTimeInterval(12)
        for _ in 0..<2 {
            let fallback = try await read(reader)
            XCTAssertEqual(fallback,"existing")
        }
        let calls = await mock.calls
        XCTAssertEqual(calls.count,4)
    }

    @MainActor func testT001T013ChangingRegionIgnoresOldResults() {
        var feed = HikingHomeFeed<String>()
        let a = feed.start(region:"a")
        let b = feed.start(region:"b")
        feed.complete(b,items:[],cacheDate:nil)
        feed.complete(a,items:["old"],cacheDate:nil)
        guard case .ready(let items,_) = feed.content(for:"b") else { return XCTFail() }
        XCTAssertTrue(items.isEmpty)
        feed.fail(b)
        guard case .ready(_,let stamp) = feed.content(for:"b") else { return XCTFail() }
        XCTAssertNotNil(stamp)
        let c = feed.start(region:"c")
        feed.fail(c)
        guard case .failed = feed.content(for:"c") else { return XCTFail() }
    }
}

extension HikingCacheManagementTests {
    @MainActor func testT076ProtectedFilesRemainByteIdenticalAcrossClearAndReopen() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let publicDir = root.appendingPathComponent("Cache")
        let db = HikingCache(root:publicDir)
        let protected = ["activities/track.gpx","drafts/text","original/photo","pending/upload.job",
                         "downloads/v2/manifest","downloads/map.mbtiles","unknown/old","Cache/unknown"]
        var files = [URL:Data]()
        for name in protected {
            let url = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            files[url] = Data(UUID().uuidString.utf8)
            try files[url]!.write(to:url)
        }
        for category in HikingCacheCategory.allCases {
            let stored = await db.store(Data([42]),for:.init(category,scope:"public",parts:["data"]),generation:0)
            XCTAssertTrue(stored)
        }
        let manager = HikingStorageManager(cache:db)
        await manager.scan()
        manager.clear(Set(HikingCacheCategory.allCases))
        while manager.running || manager.scanning { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertEqual(manager.completed,4)
        let cold = HikingCache(root:publicDir)
        for category in HikingCacheCategory.allCases {
            let size = try await cold.usage(category)
            XCTAssertEqual(size,0)
        }
        for (file,data) in files { XCTAssertEqual(try Data(contentsOf:file),data) }
    }
}

private actor HK31MissingBodyTransport {
    let cache: HikingCache
    let key: HikingCacheKey
    var sent = [String]()
    init(cache:HikingCache,key:HikingCacheKey) { self.cache = cache; self.key = key }
    func send(_ request: URLRequest) async throws -> (Data,URLResponse) {
        sent.append(request.value(forHTTPHeaderField:"If-None-Match") ?? "-")
        let initial = sent.count == 1
        if sent.count == 2 { await cache.remove(key) }
        let response = HTTPURLResponse(url:request.url!,statusCode:initial ? 200 : 304,httpVersion:nil,
            headerFields:["ETag":"W/\"v1\"","Cache-Control":"max-age=0"])!
        return (initial ? Data("v1".utf8) : Data(),response)
    }
}

extension HikingDiscoveryReaderTests {
    @MainActor func testT028T030ColdValidatorBodyDisappearsDuringRequest() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let key = HikingCacheKey(.api,scope:"public",parts:["https://example.org/routes/",
            Locale.preferredLanguages.first ?? "zh-Hans","","anonymous"])
        let cold = HikingCache(root:root)
        let service = HK31MissingBodyTransport(cache:cold,key:key)
        let first = HikingDiscoveryReader(cache:HikingCache(root:root),transport:{try await service.send($0)})
        _ = try await read(first)
        let next = HikingDiscoveryReader(cache:cold,transport:{try await service.send($0)})
        do { _ = try await read(next); XCTFail() } catch DestinationAPIError.response {}
        let sent = await service.sent
        XCTAssertEqual(sent,["-","W/\"v1\"","-"])
        let metrics = await cold.metrics
        XCTAssertEqual(metrics.repaired,1)
        XCTAssertEqual(metrics.validated,0)
    }

    @MainActor func testT038UntrustedReplicaCannotServeFallback() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let cache = HikingCache(root:root)
        let mock = DiscoveryMock([(200,"snapshot","max-age=0,stale-if-error=300"),
            (503,#"{"msg":"CATALOG_AUTHORITY_UNAVAILABLE"}"#,"private,no-store")])
        let reader = HikingDiscoveryReader(cache:cache,transport:{ try await mock.send($0) })
        _ = try await read(reader)
        do { _ = try await read(reader); XCTFail() } catch DestinationAPIError.response {}
        let bytes = try await cache.usage(.api)
        XCTAssertEqual(bytes,0)
    }
}
