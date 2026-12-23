import XCTest
import UIKit
@testable import HikingApp

nonisolated final class AvatarTests: XCTestCase {
    @MainActor func testNormalizedCropAndMetadata() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 300)).image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
            UIColor.blue.setFill()
            ctx.fill(CGRect(x: 300, y: 0, width: 300, height: 300))
        }
        let data = try XCTUnwrap(AvatarCrop.jpeg(image, rect: CGRect(x: -300, y: 0, width: 600, height: 300), side: 300))
        let result = try XCTUnwrap(UIImage(data: data))
        XCTAssertEqual(result.size, CGSize(width: 300, height: 300))
        XCTAssertLessThanOrEqual(data.count, 2097152)
        let draft = AvatarDraft(data: data, side: 300, revision: "12", key: "key", created: Date())
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let meta = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(draft.metadata)) as? [String:Any])
        XCTAssertEqual(meta["expected_revision"] as? String, "12")
        XCTAssertEqual(meta["byte_count"] as? Int, data.count)
        XCTAssertEqual((meta["md5_base64"] as? String)?.count, 24)
        XCTAssertEqual((meta["sha256"] as? String)?.count, 64)
        XCTAssertNil(meta["data"])
    }

    func testGrantHeadersSurviveWireDecoding() throws {
        let raw = #"{"upload_id":"ID","state":"allocated","upload":{"headers":{"Content-MD5":"hash","x-oss-forbid-overwrite":"true"},"url":"https://example.invalid/upload"}}"#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let op = try decoder.decode(AvatarOperation.self, from: Data(raw.utf8))
        XCTAssertEqual(op.upload?.headers["Content-MD5"],"hash")
        XCTAssertEqual(op.upload?.headers["x-oss-forbid-overwrite"],"true")
    }
}

extension AvatarTests {
    @MainActor func testOwnerOnlyAvatarReusesApprovedCropUntilReplacement() async throws {
        let store = AvatarUploadPreview()
        let owner = AvatarUploadPreview.Scope(server: URL(string: "https://example.invalid")!, owner: 10)
        let id = UUID()
        let image = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 60)).image { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 60, height: 60))
        }
        let bytes = try XCTUnwrap(image.jpegData(compressionQuality: 0.9))
        let draft = AvatarDraft(data: bytes, side: 60, revision: "3", key: "test", created: .now, id: id.uuidString)
        let small = "https://test.invalid/ready/\(id)/s128.jpg"
        let large = "https://test.invalid/ready/\(id)/s512.jpg"
        let stamp = store.generation
        func snapshot(_ rev: Int, hash: String, ttl: Double = 180) throws -> AvatarState {
            let grant: [String: Any] = ["upload_id": id.uuidString, "sha256":hash,"byte_count": bytes.count]
            let current: [String: Any] = ["owner_preview":grant, "small_url":small+"?s=1", "large_url":large+"?s=1",
                                          "expires_at":Date().addingTimeInterval(ttl).ISO8601Format(.iso8601)]
            let body: [String: Any] = ["current":current,"revision":String(rev),"avatar_revision":"1","can_upload":true]
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(AvatarState.self, from: JSONSerialization.data(withJSONObject: body))
        }
        store.stage(draft, for: owner, generation: stamp)
        XCTAssertNil(store.image(small, for: owner))
        await store.apply(try snapshot(4, hash: String(repeating: "0",count:64)), for: owner, generation: stamp)
        XCTAssertNil(store.image(small, for: owner))
        let approved = try snapshot(5, hash: draft.metadata.sha256)
        await store.apply(approved, for: owner, generation: stamp)
        XCTAssertNotNil(store.image(small+"?s=2", for: owner))
        XCTAssertNotNil(store.image(large+"?s=2", for: owner))
        XCTAssertNil(store.image(small, for: .init(server: owner.server, owner: 12)))
        XCTAssertNil(store.image(small, for: .init(server: URL(string: "https://other.invalid")!, owner: 10)))
        XCTAssertNil(store.image(small+"-other", for: owner))
        let reopened = AvatarUploadPreview()
        await reopened.apply(approved, for: owner, generation: reopened.generation)
        XCTAssertNotNil(reopened.image(large + "?s=3", for: owner))
        await store.apply(try snapshot(6, hash:draft.metadata.sha256, ttl:-1), for:owner,generation:stamp)
        await store.apply(approved, for: owner, generation: stamp)
        XCTAssertNil(store.image(small, for: owner))
        store.clear()
        store.stage(draft, for: owner, generation: stamp)
        await store.apply(approved, for: owner, generation: store.generation)
        XCTAssertNil(store.image(large, for: owner))
    }
}
