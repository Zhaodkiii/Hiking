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
