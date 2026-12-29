import XCTest
@testable import HikingApp

nonisolated final class NetworkGuideTests: XCTestCase {
    @MainActor func testInitialRequestDoesNotWaitForPath() async {
        let monitor = NetworkPathMonitor(probe: { .reachable })
        await monitor.check(automatic: true)
        XCTAssertTrue(monitor.isSatisfied)
        XCTAssertTrue(monitor.hasEvaluatedPath)
    }

    @MainActor func testDeniedDataAccessAndRecovery() async {
        let monitor = NetworkPathMonitor(probe: { .restricted })
        monitor.updatePath(connected: true)
        await monitor.check(automatic: true)
        XCTAssertFalse(monitor.isSatisfied)
        XCTAssertEqual(monitor.feedback, .restricted)
        monitor.updatePath(connected: true)
        XCTAssertTrue(monitor.isSatisfied)
        XCTAssertNil(monitor.feedback)
    }

    @MainActor func testOfflineRetryThenRecovery() async {
        var result = NetworkPathMonitor.CheckResult.offline
        let monitor = NetworkPathMonitor { result }
        monitor.updatePath(connected: false)
        await monitor.check()
        XCTAssertEqual(monitor.feedback, .offline)
        XCTAssertFalse(monitor.isChecking)
        result = .reachable
        await monitor.check()
        XCTAssertTrue(monitor.isSatisfied)
        XCTAssertNil(monitor.feedback)
    }

    @MainActor func testFailedServiceDoesNotBlockWorkingPath() async {
        let monitor = NetworkPathMonitor(probe: { .inconclusive })
        monitor.updatePath(connected: true)
        await monitor.check(automatic: true)
        XCTAssertTrue(monitor.isSatisfied)
        XCTAssertNil(monitor.feedback)
    }

    @MainActor func testRepeatedCheckAndLateFailureAfterRecovery() async {
        var count = 0
        var continuation: CheckedContinuation<NetworkPathMonitor.CheckResult, Never>?
        let monitor = NetworkPathMonitor {
            count += 1
            return await withCheckedContinuation { continuation = $0 }
        }
        monitor.updatePath(connected: false)
        let check = Task { await monitor.check() }
        while continuation == nil { await Task.yield() }
        await monitor.check()
        XCTAssertEqual(count, 1)
        monitor.updatePath(connected: true)
        continuation?.resume(returning: .restricted)
        await check.value
        XCTAssertTrue(monitor.isSatisfied)
        XCTAssertNil(monitor.feedback)
    }
}
