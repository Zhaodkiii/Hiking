import MapKit
import SwiftUI
import XCTest
@testable import HikingApp

nonisolated final class HomeMapInsetTests: XCTestCase {
    @MainActor func testRapidReversalsNeverMountALiveMap() async throws {
        let base = try XCTUnwrap(URL(string: "https://example.invalid"))
        let tokens = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: base,
                                       keychainService: "Hiking.HomeGalleryTests")
        let api = DestinationAPI(baseURL: base, accountID: nil, tokens: tokens)
        let data = """
        {"id":"r","versionId":"v","versionNo":1,"title":"环线","difficulty":"easy",
         "coverage":"complete","distanceM":800,
         "geometry":{"type":"LineString","coordinates":[[117,31],[117.03,31.075],[117.1,31.1],[117.056,31.012]]}}
        """
        let route = try JSONDecoder().decode(HikingPublishedRoute.self, from: Data(data.utf8))
        let size = CGSize(width: 366, height: 244)
        func cover(_ expanded: Bool) -> some View {
            Color.clear.aspectRatio(HomePhotoCarouselLayout.aspectRatio, contentMode: .fit)
                .overlay {
                    HomeMapInset(api: api, place: nil, routes: [route], title: route.title,
                                 expandedSize: expanded ? size : nil, action: {})
                }
                .frame(width: size.width)
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: cover(false))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        func maps(_ view: UIView) -> [MKMapView] {
            if let map = view as? MKMapView { return [map] }
            return view.subviews.flatMap { maps($0) }
        }
        for iteration in 0..<60 {
            let expanded = iteration.isMultiple(of: 2)
            withAnimation(.snappy) { host.rootView = cover(expanded) }
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(40))
            XCTAssertTrue(maps(host.view).isEmpty)
        }
        for expanded in [true, false] {
            withAnimation(.snappy) { host.rootView = cover(expanded) }
            try await Task.sleep(for: .milliseconds(650))
            XCTAssertTrue(maps(host.view).isEmpty)
        }
    }
}
