import XCTest
@testable import HikingApp

nonisolated final class HikingRoutePublicationTests: XCTestCase {
    func testGPXKeepsTrackBreaksAndUsesLongitudeFirst() async throws {
        let result = try await HikingPublicationGPX.restore("""
        <gpx xmlns="http://www.topografix.com/GPX/1/1"><trk>
          <trkseg><trkpt lat="27" lon="114"/><trkpt lat="27.1" lon="114.1"/></trkseg>
          <trkseg><trkpt lat="27.3" lon="114.3"/><trkpt lat="27.4" lon="114.4"/></trkseg>
        </trk></gpx>
        """)
        XCTAssertEqual(result.segments, [[[114, 27], [114.1, 27.1]], [[114.3, 27.3], [114.4, 27.4]]])
    }

    func testGPXRejectsAnInvalidIntermediateCoordinate() async throws {
        let text = """
        <gpx><rte>
          <rtept lat="27" lon="114"/><rtept lat="127" lon="114.1"/><rtept lat="27.2" lon="114.2"/>
        </rte></gpx>
        """
        do {
            _ = try await HikingPublicationGPX.restore(text)
            XCTFail("Expected invalid GPX")
        } catch HikingPublicationGPX.SourceError.invalid {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}

extension HikingRoutePublicationTests {
    @MainActor func testPrivacyCroppingNeverJoinsGaps() {
        let path = PublicationPath([
            [.init(latitude:31,longitude:117),.init(latitude:31,longitude:117.012)],
            [.init(latitude:32,longitude:118),.init(latitude:32,longitude:118.012)]
        ])
        XCTAssertEqual(path.defaultCrop,200)
        let clipped=path.cropped(start:200,end:200)
        XCTAssertEqual(clipped.count,2)
        XCTAssertEqual( PublicationPath(clipped).length,path.length-400,accuracy:2)
        XCTAssertTrue(path.cropped(start:3000,end:0).isEmpty)
        XCTAssertEqual(PublicationPath([]).defaultCrop,0)
        XCTAssertLessThan(PublicationPath([[.init(latitude:31,longitude:117),.init(latitude:31,longitude:117.0003)]]).defaultCrop,4)
    }

    @MainActor func testPrivateOwnerMetadataAndDraftIsolation() throws {
        let activity = UUID(), route = UUID(), version = UUID()
        let data = Data("""
        {"id":"\(route)","version_id":"\(version)","version_no":2,"title":"测试","difficulty":"easy","distance_m":2500,"coverage":"partial","source_activity_id":"\(activity)","operator_locked":false,"status":"withdrawn","trim":[200,125]}
        """.utf8)
        let decoder=JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let owned=try decoder.decode(HikingOwnedRoute.self,from:data)
        XCTAssertEqual(owned.sourceActivityId,activity)
        XCTAssertTrue(owned.published.withdrawn)
        XCTAssertEqual(owned.trim,[200,125])
        XCTAssertEqual(owned.published.versionID,version.uuidString)
    }
}
