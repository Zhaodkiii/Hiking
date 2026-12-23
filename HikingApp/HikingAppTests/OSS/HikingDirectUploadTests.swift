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

    func testRouteFileWireMetadata() throws {
        let entry = RouteClientPackage.File(fileId: "file", path: "track.geojson", sha256: "digest",
                                            contentMd5: "checksum", size: 8)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(entry)) as? [String: Any])
        XCTAssertEqual(fields["file_id"] as? String, entry.fileId)
        XCTAssertEqual(fields["content_md5"] as? String, entry.contentMd5)
        XCTAssertEqual(entry.mime, "application/geo+json")
    }
}
