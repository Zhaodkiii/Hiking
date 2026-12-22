"""Compile the current app's private chunk methods against deterministic storage faults.

Keep this test independent of the user's device, environment and real cloud account.
"""
import subprocess
import tempfile
from pathlib import Path

BASE = Path(__file__).resolve().parents[2] / "HikingApp/HikingAppClient/Features"
ROUTES = BASE / "HikingRoutes/Infrastructure"

SWIFT = r'''
import CryptoKit
import Foundation

enum HikingOSSFileError: Error { case corruptFile, ossStatus(Int), badResponse }
enum HikingOfflineRouteError: Error {
    case locked, space(Int64), range, incomplete, response, manifest
}
struct HikingPublishedRoute { let id = "route"; let versionId = "v1" }
struct HikingOfflineRouteKey {
    let versionID = "v1"
    let versionNo = 1
    init?(route: HikingPublishedRoute) {}
}
struct ManifestLink {
    let versionId: String
    let url = URL(string: "https://hk31.invalid/manifest")!
    let size: Int
    let sha256 = String(repeating:"0",count:64)
}
struct Job { let server: URL; let key: HikingOfflineRouteKey }
struct HikingOfflineManifest: Decodable {
    static func isDigest(_ value: String) -> Bool { value.count == 64 }
    func validate(for key: HikingOfflineRouteKey) throws { preconditionFailure("bad manifest reached validation") }
    struct File { let id: UUID; let size: Int; let sha256: String }
}
struct HikingOfflineFileLink {
    let url: URL
    let fileId: UUID
    let size: Int
    let sha256: String
}
enum HikingOSSFiles {
    static func signedRequest(_ url: URL, method: String) throws -> URLRequest {
        precondition(method == "GET" && url.host == "hk31.invalid")
        return URLRequest(url: url)
    }
    static func checkRetryAfter(_ response: HTTPURLResponse) throws {
        precondition(![429,503].contains(response.statusCode))
    }
    // REAL_STATUS_CHECK
    // REAL_DIGEST
}
final class DestinationAPI {
    let baseURL = URL(string:"https://hk31.invalid")!
    let replacement: HikingOfflineFileLink
    var count = 0
    var manifests = 0
    var denied = false
    func offlineManifest(routeID: String, version: Int) async throws -> ManifestLink {
        precondition(routeID == "route" && version == 1)
        manifests += 1
        return ManifestLink(versionId: manifests == 1 ? "v2" : "v1", size: manifests == 2 ? 0 : 128)
    }
    init(_ link: HikingOfflineFileLink) { replacement = link }
    func offlineFileLinks(versionID: String, fileIDs: [UUID]) async throws -> [HikingOfflineFileLink] {
        count += 1
        precondition(fileIDs == [replacement.fileId] && versionID == "v1")
        if denied { throw HikingOfflineRouteError.response }
        return [replacement]
    }
}
final class FaultTransfer {
    let root: URL
    let data: Data
    let fault: String
    var calls = 0
    init(_ root: URL, _ data: Data, _ fault: String) { self.root = root; self.data = data; self.fault = fault }
    func download(for request: URLRequest) async throws -> (URL, URLResponse) {
        if request.url?.lastPathComponent == "manifest" {
            let temp = root.appending(path:UUID().uuidString)
            try Data().write(to:temp)
            return (temp, HTTPURLResponse(url:request.url!,statusCode:304,httpVersion:nil,headerFields:nil)!)
        }
        calls += 1
        precondition(request.value(forHTTPHeaderField:"Range") == "bytes=8388608-10485759")
        precondition(request.value(forHTTPHeaderField:"If-Match") == "\"opaque-2\"")
        precondition(request.url?.lastPathComponent == (calls == 1 ? "old" : "new"))
        var metadata = ["ETag":"\"opaque-2\"","Content-Range":"bytes 8388608-10485759/10485760"]
        var body = data.suffix(2097152)
        var status = 206
        switch fault {
        case "wrong": metadata["Content-Range"] = "bytes 8388607-10485758/10485760"
        case "truncated": body.removeLast()
        case "full": body = data; status = 200
        case "version": metadata["ETag"] = "\"replacement\""
        case "corrupt": body[body.startIndex] ^= 1
        case "denied": status = 403
        case "renew": if calls == 1 { status = 403 }
        default: status = Int(fault) ?? 206
        }
        let temp = root.appending(path: UUID().uuidString)
        try (status >= 300 ? Data() : body).write(to: temp)
        let reply = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: metadata)!
        return (temp, reply)
    }
}
final class Driver {
    let workspace: URL
    let blockSize = HikingOfflinePolicy.blockSize
    let transfer: FaultTransfer
    init(_ root: URL, _ data: Data, _ fault: String) {
        workspace = root; transfer = FaultTransfer(root, data, fault)
    }
    private func check(_ job: Job) throws {}
    private func restrict(_ request: inout URLRequest, job: Job) {}
    struct Prepared {}
    static func decode<T: Decodable>(_ bytes: Data, as type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from:bytes)
    }
    func estimate(_ manifest: HikingOfflineManifest, bytes: Data, key: HikingOfflineRouteKey, server:URL) async throws -> Prepared {
        preconditionFailure("invalid manifest committed")
    }
    // REAL_PREPARE
    // REAL_DOWNLOAD
    // REAL_FILE_IO
    func run() async throws {
        let data = transfer.data
        let fault = transfer.fault
        let dst = workspace.appending(path:"committed")
        let prefix = dst.appendingPathExtension("bytes")
        let etag = dst.appendingPathExtension("etag")
        try data.prefix(blockSize).write(to:prefix)
        try "\"opaque-2\"".write(to:etag, atomically:true, encoding:.utf8)
        let expected = SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
        let file = HikingOfflineManifest.File(id:UUID(),size:data.count,sha256:expected)
        func link(_ path: String) -> HikingOfflineFileLink {
            HikingOfflineFileLink(url:URL(string:"https://hk31.invalid/"+path)!,fileId:file.id,size:data.count,sha256:expected)
        }
        let api = DestinationAPI(link("new"))
        api.denied = fault == "denied"
        let success = ["206","full","renew"].contains(fault)
        do {
            try await download(file,link:link("old"),route:HikingPublishedRoute(),to:dst,api:api) { _ in }
            precondition(success)
        } catch {
            guard !success else { throw error }
            if ["412","416","version","wrong","truncated"].contains(fault) {
                guard case HikingOfflineRouteError.range = error else { throw error }
            } else if fault == "corrupt" {
                guard case HikingOSSFileError.corruptFile = error else { throw error }
            } else {
                guard case HikingOfflineRouteError.response = error else { throw error }
            }
        }
        let renew = ["renew","403"].contains(fault)
        precondition(api.count == (renew || api.denied ? 1 : 0) && transfer.calls == (renew ? 2 : 1))
        precondition(FileManager.default.fileExists(atPath:dst.path) == success)
        if success {
            let result = try Data(contentsOf: dst)
            precondition(result == data)
        }
        if ["412","416","version","full","206","renew"].contains(fault) {
            precondition(!FileManager.default.fileExists(atPath:etag.path))
            precondition(!FileManager.default.fileExists(atPath:prefix.path))
        }
        if ["wrong","truncated","304"].contains(fault) {
            let prior = try Data(contentsOf:prefix)
            precondition(prior == data.prefix(blockSize))
        }
        if ["412","416"].contains(fault) {
            for phase in 1...3 {
                do {
                    _ = try await prepare(HikingPublishedRoute(),api:api)
                    preconditionFailure("bad retry accepted")
                } catch HikingOfflineRouteError.manifest where phase <= 2 {
                } catch HikingOSSFileError.ossStatus(304) where phase == 3 {
                }
                precondition(api.manifests == phase)
                precondition(!FileManager.default.fileExists(atPath:dst.path))
            }
        }
        for path in try FileManager.default.contentsOfDirectory(at:workspace, includingPropertiesForKeys:nil) {
            let bytes = try Data(contentsOf:path)
            precondition(bytes.range(of:Data("hk31.invalid".utf8)) == nil)
        }
        print("PASS",fault,"calls",transfer.calls,"renewal requests",api.count,"manifest retries",api.manifests)
    }
}
@main struct Main {
    static func main() async throws {
        let data = Data(repeating:0xAB,count:8*1024*1024) + Data(repeating:0x73,count:2*1024*1024)
        for fault in ["206","wrong","truncated","full","412","416","304","version","corrupt","renew","403","404","denied"] {
            let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path:UUID().uuidString)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            defer { try? FileManager.default.removeItem(at:dir) }
            try await Driver(dir, data, fault).run()
        }
    }
}
'''


def extract(text, start, end):
    left = text.index(start)
    return text[left:text.index(end, left)]


def main():
    source = (ROUTES / "HikingOfflineRouteStore.swift").read_text()
    files = (BASE / "HikingRecording/Infrastructure/HikingOSSFiles.swift").read_text()
    code = SWIFT.replace(
        "// REAL_STATUS_CHECK", extract(files, "static func check(_ response:", "static func checkRetryAfter(")
    ).replace(
        "// REAL_DIGEST", extract(files, "nonisolated static func verify(", "nonisolated private final class NoRedirects")
    ).replace(
        "// REAL_PREPARE", extract(source, "func prepare(_ route:", "func estimate(_ manifest:")
    ).replace(
        "// REAL_DOWNLOAD", extract(source, "private func download(\n", "private func content(at")
    ).replace(
        "// REAL_FILE_IO", extract(source, "private func fileSize(", "\n}")
    )
    with tempfile.TemporaryDirectory() as folder:
        driver = Path(folder) / "Driver.swift"
        driver.write_text(code)
        binary = Path(folder) / "driver"
        subprocess.run(["xcrun", "swiftc", ROUTES / "HikingOfflinePolicy.swift", driver,
                        "-o", binary], check=True)
        subprocess.run([binary], check=True)


if __name__ == "__main__":
    main()
