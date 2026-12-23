import Foundation
import XCTest
@testable import HikingApp

/// Only the isolated QA runner provides this disposable, generated fixture.
/// Credentials never enter the test environment, stdout or an attachment.
nonisolated final class DeviceUploadTests: XCTestCase {
    private struct Item: Decodable {
        let purpose: String
        let data: Data
        let mime: String
        let url: URL
        let headers: [String: String]
    }
    func testPhysicalDirectPut() async throws {
        guard let token = ProcessInfo.processInfo.environment["HK_DEVICE_FIXTURE"],
              let id = UUID(uuidString: token) else { throw XCTSkip("Requires isolated device runner") }
        let url = URL.cachesDirectory.appending(path: "hk-device-\(id.uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let items = try JSONDecoder().decode([Item].self, from: Data(contentsOf: url))
        XCTAssertEqual(items.count, 2)
        for (index, item) in items.enumerated() {
            guard item.data.count < 2_000_000,
                  item.url.path.hasPrefix("/hiking/qa"),
                  ["activity_photo","activity_track"].contains(item.purpose) else {
                throw HikingOSSFileError.badResponse
            }
            let request = try HikingDirectUpload.request(url: item.url, headers: item.headers,
                                                         mime: item.mime, size: item.data.count)
            if let expected = request.value(forHTTPHeaderField: "Content-MD5") {
                XCTAssertEqual(HikingDirectUpload.contentMD5(item.data), expected)
            }
            let start = ProcessInfo.processInfo.systemUptime
            do {
                let response = try await HikingDirectUpload.put(request, bytes: item.data)
                XCTAssertEqual(response.statusCode, 200)
            } catch {
                XCTFail("Device PUT failed for item \(index)")
                return
            }
            let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
            print("DEVICE_PUT \(index) \(item.purpose) \(item.data.count) \(Int(ms.rounded()))")
        }
    }
}

extension HikingRoutePublicationEndToEndTests {
    /// The USB runner exchanges only synthetic metadata and short-lived QA write grants.
    /// Keep the original GPX and the generated files on the device.
    @MainActor func uploadSyntheticPackage(_ package: RouteClientPackage, at folder: URL, run: UUID) async throws {
        struct Grant: Decodable, Sendable {
            let fileId: String
            let url: URL
            let headers: [String: String]
        }
        let path = URL.cachesDirectory.appending(path: "hk-route-\(run.uuidString)")
        let output = path.appendingPathExtension("request")
        let input = path.appendingPathExtension("response")
        defer {
            try? FileManager.default.removeItem(at: output)
            try? FileManager.default.removeItem(at: input)
        }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        try encoder.encode(package).write(to: output, options: [.atomic, .completeFileProtection])
        let deadline = ProcessInfo.processInfo.systemUptime + 90
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        while ProcessInfo.processInfo.systemUptime < deadline {
            guard let bytes = try? Data(contentsOf: input), let grants = try? decoder.decode([Grant].self, from: bytes) else {
                try await Task.sleep(for: .milliseconds(100))
                continue
            }
            let start = ProcessInfo.processInfo.systemUptime
            let files = package.files
            guard grants.count == 3, files.count == 3 else { throw HikingOSSFileError.badResponse }
            for i in stride(from: 0, to: files.count, by: 2) {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for file in files[i..<min(i + 2, files.count)] {
                        let grant = try XCTUnwrap(grants.first { $0.fileId == file.fileId })
                        guard grant.url.path.hasPrefix("/hiking/qa-") else { throw HikingOSSFileError.badResponse }
                        group.addTask {
                            let request = try HikingDirectUpload.request(url: grant.url, headers: grant.headers,
                                                                         mime: file.mime, size: file.size)
                            guard request.value(forHTTPHeaderField: "Content-MD5") == file.contentMd5 else {
                                throw HikingOSSFileError.badResponse
                            }
                            _ = try await HikingDirectUpload.put(request, file: folder.appending(path: file.fileId), size: file.size)
                        }
                    }
                    try await group.waitForAll()
                }
            }
            print("DEVICE_ROUTE_UPLOAD bytes=\(files.reduce(0) { $0 + $1.size }) ms=\((ProcessInfo.processInfo.systemUptime-start)*1000)")
            return
        }
        throw URLError(.timedOut)
    }
}
