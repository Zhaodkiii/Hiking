import XCTest
import MapKit
@testable import HikingApp

nonisolated final class HomeRegionTests: XCTestCase {
    @MainActor func testAdministrativeNamesAndNoise() {
        let parents = ["浙江省", "杭州市"]
        for key in ["西湖", "西湖区", "杭州西湖", "杭州市西湖区", "浙江杭州西湖区", "浙江省杭州市西湖区"] {
            XCTAssertTrue(HomeRegion.matches(key, name: "西湖区", parents: parents), key)
        }
        for key in ["杭州", "浙江", "西", "西湖路", "西湖风景区", "星巴克", "南昌西湖区"] {
            XCTAssertFalse(HomeRegion.matches(key, name: "西湖区", parents: parents), key)
        }
        XCTAssertFalse(HomeRegion.matches("北京路", name: "北京市", parents: []))
        XCTAssertFalse(HomeRegion.matches("合肥", name: "肥东县", parents: ["安徽省", "合肥市"]))
        XCTAssertTrue(HomeRegion.matches("黄山", name: "黄山区", parents: ["安徽省","黄山市"]))
    }

    @MainActor func testRegionWindowDoesNotDependOnKeywordResultsOrResetCamera() throws {
        let session = HomeSearchSession()
        session.query = "西湖"
        session.scope = .regions
        let center = MKMapPoint(CLLocationCoordinate2D(latitude: 30.25, longitude: 120.12))
        let rect = MKMapRect(x: center.x - 50000, y: center.y - 50000, width: 100000, height: 100000)
        session.showRegion(HomeRegion(name: "西湖区", context: "浙江省 · 杭州市", rect: rect))
        XCTAssertEqual(session.stop, .map)
        XCTAssertFalse(session.focused)
        XCTAssertTrue(session.hasPreview)
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let viewport = HomeMapViewport()
        let input = HomeMapBrowse(groups: [], focus: nil, mode: .explore, satellite: false, location: nil,
                                  reset: 0, select: { _ in }, choose: { _ in }, updateArea: { _ in },
                                  closePreview: {}, bottom: 196, search: session)
        viewport.update(map, input: input, animated: false)
        XCTAssertTrue(map.visibleMapRect.contains(center))
        XCTAssertLessThan(map.visibleMapRect.width, rect.width * 2)
        viewport.moved(map, input: input)
        XCTAssertNil(session.pendingArea)
        let id = session.frameID
        map.setVisibleMapRect(map.visibleMapRect.offsetBy(dx: 25000, dy: 0), animated: false)
        viewport.moved(map, input: input)
        let area = try XCTUnwrap(session.pendingArea?(196))
        session.setArea(area)
        XCTAssertNil(session.pendingArea)
        XCTAssertEqual(session.frameID, id)
        XCTAssertEqual(session.regionWindow?.rect.width, area.width)
        session.returnToResults()
        XCTAssertNil(session.regionWindow)
        XCTAssertEqual(session.scope, .regions)
        XCTAssertEqual(session.term, "西湖")
        XCTAssertEqual(session.stop, .list)
    }
}
