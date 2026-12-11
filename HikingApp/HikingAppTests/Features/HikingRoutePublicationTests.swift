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
