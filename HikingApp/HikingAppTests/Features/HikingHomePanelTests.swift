import SwiftUI
import XCTest
@testable import HikingApp

nonisolated final class HikingHomePanelTests: XCTestCase {
    @MainActor func testFirstMapLayoutDoesNotBuildResults() async throws {
        let counts = try await layout(.map)
        XCTAssertGreaterThan(counts.headers, 0)
        XCTAssertEqual(counts.results, 0)
    }

    @MainActor func testPreviewAndListBuildResults() async throws {
        for stop in [HomePanelStop.preview, .list] {
            let counts = try await layout(stop)
            XCTAssertGreaterThan(counts.results, 0, "Missing results at \(stop)")
        }
    }

    @MainActor func testPanelSnapsWithinItsOwnRange() {
        let stops = HomePanelStops(height: 800, header: 128)
        XCTAssertEqual(stops.destination(start: 0, release: 25, projected: 25), 0)
        XCTAssertEqual(stops.destination(start: 0, release: 160, projected: 270), stops.preview)
        XCTAssertEqual(stops.destination(start: stops.preview, release: 500, projected: 1_100), stops.list)
        XCTAssertEqual(stops.destination(start: stops.list, release: 100, projected: -30), 0)
    }

    @MainActor func testListOwnsDragThroughOverscrollAndBounce() {
        let motion = HomeListMotion()
        motion.update(.tracking, offset: 28)
        let start = HomePanelStart(stop: .list, canPull: motion.canPull)
        motion.update(.interacting, offset: -35)
        XCTAssertFalse(start.movesPanel(x: 0, y: 100))
        XCTAssertFalse(motion.canPull)
        motion.update(.decelerating, offset: 0)
        XCTAssertFalse(motion.canPull)
        motion.update(.tracking, offset: 0)
        XCTAssertFalse(motion.canPull)
        motion.update(.idle, offset: 0)
        motion.update(.tracking, offset: 0)
        let next = HomePanelStart(stop: .list, canPull: motion.canPull)
        XCTAssertTrue(next.movesPanel(x: 0, y: 60))
        XCTAssertFalse(next.movesPanel(x: 0, y: -60))
        XCTAssertFalse(next.movesPanel(x: 60, y: 5))
    }

    @MainActor func testResidualOffsetAfterBounceAllowsNextPullOnlyAtRest() {
        let motion = HomeListMotion()
        motion.update(.decelerating, offset: -2.67)
        XCTAssertFalse(motion.canPull)
        motion.update(.idle, offset: -2.67)
        XCTAssertTrue(motion.canPull)
        motion.update(.tracking, offset: -2.67)
        XCTAssertTrue(motion.canPull)
        motion.update(.idle, offset: 2.67)
        XCTAssertFalse(motion.canPull)
    }

    @MainActor func testPreviewPrioritizesPanelAndLeavesPhotosHorizontal() {
        let start = HomePanelStart(stop: .preview, canPull: false)
        XCTAssertTrue(start.movesPanel(x: 1, y: -20))
        XCTAssertTrue(start.movesPanel(x: 1, y: 20))
        XCTAssertFalse(start.movesPanel(x: -20, y: 1))
        let stops = HomePanelStops(height: 800, header: 128)
        XCTAssertEqual(stops.destination(start: 0, release: 60, projected: 990), stops.preview)
        XCTAssertEqual(stops.destination(start: stops.preview, release: 740, projected: 990), stops.list)
    }

    @MainActor private func layout(_ stop: HomePanelStop) async throws -> (headers: Int, results: Int) {
        var headers = 0
        var results = 0
        let panel = HikingHomePanel(stop: .constant(stop)) { _ in
            Color.clear
        } header: {
            let _ = headers += 1
            Text("搜索")
        } results: {
            let _ = results += 1
            HikingHomeResultList {
                Text("线路")
            }
        }
        let host = PanelTestHost(rootView: panel)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        for _ in 0..<100 where !host.appeared {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(host.appeared)
        return (headers, results)
    }
}

private final class PanelTestHost<Content: View>: UIHostingController<Content> {
    private(set) var appeared = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        appeared = true
    }
}
