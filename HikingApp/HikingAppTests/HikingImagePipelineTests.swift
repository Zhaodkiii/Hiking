import UIKit
import SwiftUI
import XCTest
@testable import HikingApp

nonisolated final class HikingImagePipelineTests: XCTestCase {
    @MainActor private var png: Data {
        UIGraphicsImageRenderer(size: CGSize(width: 20, height: 10)).pngData { context in
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        }
    }

    @MainActor func testConcurrentPreviewAndThumbnailDownloadOnceAndReuseDisk() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = HikingCache(root: root, enabled: true)
        let service = HikingImagePipeline(disk: disk)
        let key = HikingCacheKey(.image, scope: "public", parts: ["demo", "route", "v2", "display"])
        let data = png
        var calls = 0
        let resource = HikingImagePipeline.Resource(key: key, limit: 1_000_000, lifetime: 3600, persist: true) { _ in
            calls += 1
            try await Task.sleep(for: .milliseconds(50))
            let http = HTTPURLResponse(url: URL(string: "https://example.com/test.png")!, statusCode: 200,
                                       httpVersion: nil, headerFields: ["Content-Type": "image/png"])!
            return (.init(bytes: data, http: http), nil)
        }
        let jobs = (0..<50).map { _ in Task { try await service.bytes(resource) } }
        let image = try await service.image(resource, pixels: 8)
        XCTAssertLessThanOrEqual(try XCTUnwrap(image.cgImage).width, 8)
        for job in jobs {
            let payload = try await job.value
            XCTAssertEqual(payload, data)
        }
        XCTAssertEqual(calls, 1)
        service.clear()
        let fromDisk = try await service.bytes(resource)
        XCTAssertEqual(fromDisk, data)
        XCTAssertEqual(calls, 1)
    }

    @MainActor func testCarouselWarmupOnlyDecodesLocalThumbnails() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = HikingImagePipeline(disk: HikingCache(root: root, enabled: true))
        let key = HikingCacheKey(.image, scope: "public", parts: ["carousel", "thumb"])
        let data = png
        var calls = 0
        var resource = HikingImagePipeline.Resource(key: key, limit: 100_000, lifetime: 3600, persist: true) { _ in
            calls += 1
            let http = HTTPURLResponse(url: URL(string: "https://example.com/thumb.png")!, statusCode: 200,
                                       httpVersion: nil, headerFields: ["Content-Type": "image/png"])!
            return (.init(bytes: data, http: http), nil)
        }
        resource.immutable = true
        await service.warmCachedThumbnail(resource, pixels: 640)
        XCTAssertEqual(calls, 0)
        XCTAssertNil(service.memoryImage(resource, pixels: 640))
        _ = try await service.bytes(resource)
        await service.warmCachedThumbnail(resource, pixels: 640)
        XCTAssertNotNil(service.memoryImage(resource, pixels: 640))
        XCTAssertEqual(calls, 1)
        service.clear()
        XCTAssertNil(service.memoryImage(resource, pixels: 640))
    }

    @MainActor func testResponseLimitsAndPrivateContentNeverReused() {
        let url = URL(string: "https://example.org/image")!
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Age":"240"])!
        XCTAssertEqual(HikingImagePipeline.ttl(response, control: "max-age=300", limit: 3600), 60)
        for policy in ["private", "no-store", "no-cache", "max-age=0"] {
            XCTAssertEqual(HikingImagePipeline.ttl(response, control: policy, limit: 3600), 0)
        }
        XCTAssertFalse(HikingImagePipeline.external(url, publicPhoto: false).persist)
        XCTAssertFalse(HikingImagePipeline.external(url.appending(queryItems: [.init(name: "signature", value: "test")]), publicPhoto: true).persist)
        XCTAssertTrue(HikingImagePipeline.external(url, publicPhoto: true).persist)
    }

    @MainActor func testInvalidAndDigestMismatchRejected() async throws {
        for sample in [Data("not an image".utf8), png] {
            do {
                _ = try await HikingImageDecoder.shared.validate(sample, expectedDigest: "wrong")
                XCTFail("Bad payload or changed bytes must never be admitted")
            } catch { }
        }
    }

    @MainActor func testOneCancelledSubscriberCannotCancelOtherUsersOfSameFile() async throws {
        let flights = HikingImageFlights<Int, Int>()
        var starts = 0
        func read() async throws -> Int {
            try await flights.value(for: 1) {
                starts += 1
                try await Task.sleep(for: .milliseconds(120))
                return 42
            }
        }
        let first = Task { try await read() }
        let second = Task { try await read() }
        try await Task.sleep(for: .milliseconds(30))
        first.cancel()
        do { _ = try await first.value; XCTFail() } catch is CancellationError { }
        let result = try await second.value
        XCTAssertEqual(result, 42)
        XCTAssertEqual(starts, 1)
    }

    @MainActor func testClearStopsLateResult() async throws {
        let flights = HikingImageFlights<Int, Int>()
        let job = Task {
            try await flights.value(for: 1) {
                try? await Task.sleep(for: .milliseconds(400))
                return 1
            }
        }
        try await Task.sleep(for: .milliseconds(30))
        flights.cancelAll()
        do { _ = try await job.value; XCTFail() } catch is CancellationError { }
        let replacement = try await flights.value(for: 1) { 2 }
        XCTAssertEqual(replacement, 2)
    }

    @MainActor func testExpiredImageWithMatchingETagReusesVerifiedBytes() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = HikingCache(root: root, enabled: true)
        let service = HikingImagePipeline(disk: disk)
        let data = png
        let tag = #""image-22""#
        let key = HikingCacheKey(.image, scope: "public", parts: ["test", "destination", "photo"])
        let metadata = ["until": "0", "digest": HikingImageDecoder.digest(data), "tag": tag]
        let stored = await disk.store(data, for: key, generation: 0, metadata: metadata)
        XCTAssertTrue(stored)
        let resource = HikingImagePipeline.Resource(key: key, limit: 1_000_000, lifetime: 3600, persist: true) { validator in
            XCTAssertEqual(validator, tag)
            let http = HTTPURLResponse(url: URL(string: "https://example.org/image")!, statusCode: 304,
                                       httpVersion: nil, headerFields: ["ETag": tag])!
            return (.init(bytes: Data(), http: http), nil)
        }
        let first = try await service.bytes(resource)
        let second = try await service.bytes(resource)
        XCTAssertEqual(first, data)
        XCTAssertEqual(second, first)
        XCTAssertEqual(service.metrics.validatorsMatched, 1)
        XCTAssertEqual(service.metrics.originReads, 1)
        XCTAssertEqual(service.metrics.diskHits, 1)
    }

    @MainActor func testBoundedTransfersAndNoStore() async throws {
        let data = png
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = HikingCache(root: root, enabled: true)
        let service = HikingImagePipeline(disk: disk)
        var live = 0
        var peak = 0
        let jobs = (0..<12).map { index in
            let key = HikingCacheKey(.image, scope: "public", parts: ["test", String(index)])
            let resource = HikingImagePipeline.Resource(key: key, limit: 1_000_000, lifetime: 3600, persist: true) { _ in
                live += 1
                peak = max(peak, live)
                defer { live -= 1 }
                try await Task.sleep(for: .milliseconds(25))
                let http = HTTPURLResponse(url: URL(string: "https://example.org/test.png")!, statusCode: 200,
                                           httpVersion: nil, headerFields: ["Cache-Control":"no-store"])!
                return (.init(bytes: data, http: http), nil)
            }
            return Task { try await service.bytes(resource) }
        }
        for job in jobs { _ = try await job.value }
        XCTAssertLessThanOrEqual(peak, 4)
        XCTAssertEqual(service.metrics.originReads, 12)
        let usage = try await disk.usage(.image)
        XCTAssertEqual(usage, 0)
    }
}

extension HikingImagePipelineTests {
    @MainActor func testT018Cancel49Of50SingleDecodeAndTransfer() async throws {
        let disk = HikingCache(enabled:false)
        let pipeline = HikingImagePipeline(disk:disk)
        var calls = 0
        let bytes = png
        let resource = HikingImagePipeline.Resource(key:.init(.image,scope:"public",parts:["one"]),
            limit:1_000_000,lifetime:300,persist:false) { _ in
            calls += 1
            try await Task.sleep(for:.milliseconds(300))
            let response = HTTPURLResponse(url:URL(string:"https://example.org/photo")!,statusCode:200,
                httpVersion:nil,headerFields:["Content-Type":"image/png"])!
            return (.init(bytes:bytes,http:response),nil)
        }
        let tasks = (0..<50).map { _ in Task { try await pipeline.image(resource,pixels:32) } }
        for _ in 0..<60 where pipeline.metrics.requestsMerged < 49 { try await Task.sleep(for:.milliseconds(2)) }
        XCTAssertEqual(pipeline.metrics.requestsMerged,49)
        for task in tasks.dropLast() { task.cancel() }
        for task in tasks.dropLast() {
            do { _ = try await task.value; XCTFail() } catch is CancellationError {}
        }
        let last = try await tasks[49].value
        XCTAssertNotNil(last.cgImage)
        XCTAssertEqual(calls,1)
    }

    @MainActor func testT019Late200CannotRepopulateDiskAfterCleanup() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let cache = HikingCache(root:root)
        let pipeline = HikingImagePipeline(disk:cache)
        let bytes = png
        let key = HikingCacheKey(.image,scope:"public",parts:["delayed"])
        var resume: CheckedContinuation<Void,Never>?
        let resource = HikingImagePipeline.Resource(key:key,limit:1000000,lifetime:600,persist:true) { _ in
            await withCheckedContinuation { resume = $0 }
            return (.init(bytes:bytes,http:HTTPURLResponse(url:URL(string:"https://example.org/late")!,
                statusCode:200,httpVersion:nil,headerFields:nil)!),nil)
        }
        let task = Task { try await pipeline.bytes(resource) }
        for _ in 0..<100 where resume == nil { try await Task.sleep(for:.milliseconds(5)) }
        XCTAssertNotNil(resume)
        task.cancel()
        pipeline.clear()
        try await cache.clear(.image)
        resume?.resume()
        do { _ = try await task.value; XCTFail() } catch is CancellationError {}
        try await Task.sleep(for:.milliseconds(40))
        let result = await cache.read(key)
        XCTAssertNil(result)
    }

    @MainActor func testT027LocalOnlyNeverFetchesOrSigns() async throws {
        let pipeline = HikingImagePipeline(disk:HikingCache(enabled:false))
        let resource = HikingImagePipeline.Resource(key:.init(.image,scope:"public",parts:["local"]),
             limit:1000000,lifetime:0,persist:false) { _ in XCTFail("network"); throw URLError(.badURL) }
        let base = URL(string:"https://hk31.invalid")!
        let api = DestinationAPI(baseURL:base,accountID:nil,tokens:AuthTokenProvider(
            transport:URLSessionNetworkTransport(),baseURL:base,keychainService:UUID().uuidString))
        try await HikingDiscoveryReader.$intent.withValue(.localOnly) {
            do { _ = try await pipeline.bytes(resource); XCTFail() } catch URLError.resourceUnavailable {}
            do { _ = try await pipeline.image(resource,pixels:30); XCTFail() } catch URLError.notConnectedToInternet {}
            do { _ = try await api.offlineFileLinks(versionID:UUID().uuidString,fileIDs:[UUID()]); XCTFail() }
            catch URLError.notConnectedToInternet {}
        }
    }

    @MainActor func testT047InvalidMIMEAndDamagedFramesDoNotPoisonNextImage() async throws {
        let bytes = png
        for (sample, type) in [(bytes,"image/jpeg"),(bytes,"text/html"),(Data(bytes.prefix(12)),"image/png")] {
            do { _ = try await HikingImageDecoder.shared.validate(sample,mime:type); XCTFail(type) }
            catch URLError.cannotDecodeContentData {}
        }
        let id = try await HikingImageDecoder.shared.validate(bytes,mime:"image/png")
        XCTAssertEqual(id,HikingImageDecoder.digest(bytes))
    }

    @MainActor func testT071T075DecodedCacheIsClearedOnSessionAndMemoryWarning() async throws {
        let pipeline = HikingImagePipeline(disk:HikingCache(enabled:false))
        let data = png
        var calls = 0
        let resource = HikingImagePipeline.Resource(key:.init(.image,scope:"memory",parts:["avatar"]),
            limit:1000000,lifetime:300,persist:false) { _ in
            calls += 1
            return (.init(bytes:data,http:HTTPURLResponse(url:URL(string:"https://example.org/avatar")!,statusCode:200,
                httpVersion:nil,headerFields:nil)!),nil)
        }
        for signal in [Notification.Name.hikingCacheDidClear, UIApplication.didReceiveMemoryWarningNotification] {
            _ = try await pipeline.image(resource,pixels:32)
            let warm = await pipeline.localImage(resource,pixels:32)
            XCTAssertNotNil(warm)
            NotificationCenter.default.post(name:signal,object:nil)
            let previous = await pipeline.localImage(resource,pixels:32)
            XCTAssertNil(previous)
        }
        XCTAssertEqual(calls,2)
    }
}

extension HikingImagePipelineTests {
    @MainActor func testAuthorizedLocalBytesNeedNoSigningOrHTTPAndAreNotPersisted() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = HikingCache(root: root, enabled: true)
        let service = HikingImagePipeline(disk: disk)
        let key = HikingCacheKey(.image, scope:"public", parts:["server","route","id","variant"])
        let data = png
        let hash = HikingImageDecoder.digest(data)
        XCTAssertTrue(HikingUploadReuse.matches(data,sha256:hash,byteCount:data.count))
        XCTAssertFalse(HikingUploadReuse.matches(data,sha256:hash,byteCount:data.count-1))
        XCTAssertFalse(HikingUploadReuse.matches(Data(repeating:0,count:data.count),sha256:hash,byteCount:data.count))
        var calls = 0
        var resource = HikingImagePipeline.Resource(key:key, limit:1_000_000,lifetime:300,persist:true) { tag in
            calls += 1
            XCTAssertNil(tag)
            throw URLError(.notConnectedToInternet)
        }
        resource.localBytes = { data }
        let local = try await HikingDiscoveryReader.$intent.withValue(.localOnly) { try await service.bytes(resource) }
        XCTAssertEqual(local,data)
        _ = try await service.image(resource, pixels:16)
        let size = try await disk.usage(.image)
        XCTAssertEqual(size,0)
        XCTAssertEqual(service.metrics.originReads,0)
        XCTAssertEqual(service.metrics.localSourceHits,2)
        service.clear()
        resource.localBytes = { throw CancellationError() }
        do { _ = try await service.bytes(resource); XCTFail() } catch is CancellationError {}
        XCTAssertEqual(calls,0)
        resource.localBytes = { Data([1,2,3]) }
        do { _ = try await service.bytes(resource); XCTFail() } catch is URLError {}
        XCTAssertEqual(calls,1)
    }
}

extension HikingImagePipelineTests {
    @MainActor func testDjangoSenderReceiptProjectsWithoutSigning() async throws {
        guard let raw = ProcessInfo.processInfo.environment["HK311_RECEIPT"] else {
            throw XCTSkip("Run hk31_local.py --stage U2 to supply a fresh isolated Django receipt.")
        }
        struct Fixture: Decodable { let receipt: ChatReceipt; let jpeg: Data }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let fixture = try decoder.decode(Fixture.self, from: Data(raw.utf8))
        let receipt = fixture.receipt
        let item = try XCTUnwrap(receipt.message)
        let image = try XCTUnwrap(item.attachments?.first)
        let proof = try XCTUnwrap(image.senderPreview)
        let room = ChatRoom(roomId: item.roomId, title:"测试",type:"destination",state:"open",revision:1,
            timezone:"Asia/Shanghai",capabilities:["read","send"],visibilityRevision:1,serverTime:item.publishedAt)
        let store = try ChatStore(directory:nil)
        try await store.history(.init(items:[],nextCursor:nil,watermark:"0",visibilityRevision:1,
                                      serverTime:item.publishedAt), in:room)
        var parts = try await ChatMediaTransfer.describe([fixture.jpeg], sources:["album"], high:false)
        parts[0].clientMediaId = proof.clientMediaId
        let job = ChatJob(room:room.id,command:ChatSend(clientMessageId:receipt.clientMessageId,kind:"image"),
                          parts:parts,preview:fixture.jpeg)
        try await store.enqueue(job,in:room,files:[fixture.jpeg])
        try await store.progress(job.id,ordinal:0,mediaID:image.id,ready:true)
        try await store.settle(receipt,room:room.id)
        let url = URL(string:"https://hk311.invalid")!
        let auth = AuthTokenProvider(transport:URLSessionNetworkTransport(),baseURL:url,keychainService:UUID().uuidString)
        let api = DestinationAPI(baseURL:url, accountID:1, tokens:auth)
        let runtime = ChatRuntime(api:api,exchange:{ _,_,_,_,_ in
            XCTFail("A matching local upload should require no signed links")
            throw ChatFailure.permission
        }, store:store)
        runtime.activeRoom = room
        defer { runtime.stop() }
        try await runtime.publish(room)
        for variant in ["thumb","display"] {
            let data = try await ChatPublishedImage.load(variant,id:image.id,runtime:runtime)
            XCTAssertNotNil(UIImage(data:data))
        }
        // A fresh SwiftUI tree must paint the black fixture on its first synchronous frame.
        let first = try await runtime.thumbnail(image, pixels: 640)
        runtime.close()
        runtime.activeRoom = room
        try await runtime.publish(room)
        XCTAssertTrue(runtime.cachedThumbnail(image, pixels: 640) === first)
        for _ in 0..<10 {
            let tile = ChatImage(attachment: image, hiddenInitially: false, message: item, tile: 80)
                .environment(runtime).frame(width: 80, height: 80)
            let frame = try chatFirstFrame(tile, side: 80)
            let center = try XCTUnwrap(frame.cropping(to: CGRect(x: 40, y: 40, width: 1, height: 1)))
            var rgba = [UInt8](repeating: 0, count: 4)
            try rgba.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 1, height: 1,
                    bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(center, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            XCTAssertEqual(rgba[3], 255)
            XCTAssertLessThan(rgba.prefix(3).max() ?? 255, 20)
        }
        XCTAssertEqual(runtime.thumbnailMetrics.decodes, 1)
        XCTAssertEqual(runtime.thumbnails.objectRequests, 0)
        XCTAssertEqual(runtime.thumbnails.batchRequests, 0)
        let bytes = try await store.cacheBytes()
        XCTAssertEqual(Int64(bytes),Int64(fixture.jpeg.count))
    }
}
