import UIKit
import XCTest
@testable import HikingApp

nonisolated final class HikingThemeRenderingTests: XCTestCase {
    @MainActor func testAdaptiveTrailColorsResolveOnBackgroundRenderThread() async {
        let colors = [UIColor(HikingHomeColor.moss), UIColor(HikingDiscoveryStyle.card)]
        let adaptive = await Task.detached {
            colors.allSatisfy { color in
                let light = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
                let dark = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
                return !light.isEqual(dark)
            }
        }.value
        XCTAssertTrue(adaptive)
    }
}
