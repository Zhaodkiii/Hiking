import Foundation
import XCTest
@testable import HikingApp

nonisolated final class HikingDirectUploadTests: XCTestCase {
    func testSignedHeadersAndWireDigest() throws {
        let url = try XCTUnwrap(URL(string: "https://bucket.oss-cn-hangzhou.aliyuncs.com/test"))
        let digest = HikingDirectUpload.contentMD5(Data("abc".utf8))
        XCTAssertEqual(digest, "kAFQmDzST7DWlj99KOF/cg==")
        let headers = ["Content-Type": "image/jpeg", "Content-Length": "3", "Content-MD5": digest,
                       "x-oss-object-acl": "private", "x-oss-forbid-overwrite": "true"]
        func request(_ input: [String: String], at endpoint: URL, size: Int = 3) throws -> URLRequest {
            try HikingDirectUpload.request(url: endpoint, headers: input, mime: "image/jpeg", size: size)
        }
        let put = try request(headers, at: url)
        XCTAssertEqual(put.httpMethod, "PUT")
        XCTAssertEqual(put.value(forHTTPHeaderField: "Content-MD5"), digest)
        XCTAssertFalse(put.httpShouldHandleCookies)
        XCTAssertNil(put.value(forHTTPHeaderField: "Authorization"))
        XCTAssertThrowsError(try request(headers, at: url, size: 4))
        for (key, value) in ["Authorization": "token", "Cookie": "a=b", "x-oss-object-acl": "public-read",
                            "x-oss-forbid-overwrite": "false", "content-type": "image/jpeg"] {
            var invalid = headers
            invalid[key] = value
            XCTAssertThrowsError(try request(invalid, at: url))
        }
        for key in ["x-oss-object-acl", "x-oss-forbid-overwrite"] {
            var invalid = headers
            invalid.removeValue(forKey: key)
            XCTAssertThrowsError(try request(invalid, at: url))
        }
        for target in ["http://bucket.oss-cn-hangzhou.aliyuncs.com/test",
                       "https://bucket.oss-cn-hangzhou.aliyuncs.com.example.com/test",
                       "https://bucket.oss-cn-hangzhou.other.aliyuncs.com/test",
                       "https://bucket.oss-cn-hangzhou.aliyuncs.com:9999/test"] {
            let invalid = try XCTUnwrap(URL(string: target))
            XCTAssertThrowsError(try request(headers, at: invalid))
        }
        var large = headers
        large["Content-Length"] = String(100_000_000)
        XCTAssertNoThrow(try request(large, at: url, size: 100_000_000))
    }

    @MainActor func testRouteOperationEnvelope() throws {
        struct Reply: Decodable { let name: String }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let uid = UUID()
        let body = #"{"operation_id":"\#(uid.uuidString)","state":"pending","retry_after_seconds":2}"#
        let status = try decoder.decode(RouteFileOperation<Reply>.self, from: Data(body.utf8))
        guard case .pending(let id, let delay) = status else { return XCTFail("Expected pending operation") }
        XCTAssertEqual(id, uid)
        XCTAssertEqual(delay, 2)
        let ready = try decoder.decode(RouteFileOperation<Reply>.self, from: Data(#"{"name":"test"}"#.utf8))
        guard case .ready(let value) = ready else { return XCTFail("Expected preview result") }
        XCTAssertEqual(value.name, "test")
    }

    @MainActor func testPreviewAttemptIsResumableAndAccountScoped() throws {
        let server = try XCTUnwrap(URL(string: "https://example.org"))
        let manifest = Data(UUID().uuidString.utf8)
        let first = try RoutePreviewAttempt(server: server, owner: 1, manifest: manifest, sourceDigest: "digest")
        defer { first.finish() }
        XCTAssertFalse(first.resumed)
        let resumed = try RoutePreviewAttempt(server: server, owner: 1, manifest: manifest, sourceDigest: "digest")
        XCTAssertTrue(resumed.resumed)
        XCTAssertEqual(first.key, resumed.key)
        let other = try RoutePreviewAttempt(server: server, owner: 2, manifest: manifest, sourceDigest: "digest")
        defer { other.finish() }
        XCTAssertNotEqual(first.key, other.key)
        resumed.finish()
        let next = try RoutePreviewAttempt(server: server, owner: 1, manifest: manifest, sourceDigest: "digest")
        defer { next.finish() }
        XCTAssertNotEqual(next.key, first.key)
    }
}
