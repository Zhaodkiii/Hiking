import Foundation
import XCTest
@testable import HikingApp

nonisolated final class InterfaceLocalizationTests: XCTestCase {
    func testBothLanguagesAreBundled() throws {
        for (language, done, privacy, stop) in [
            ("en", "Done", "Location and Privacy", "Stop Sharing Location"),
            ("zh-Hans", "完成", "定位与隐私", "停止共享位置")
        ] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            XCTAssertEqual(bundle.localizedString(forKey: "common.done", value: nil, table: nil), done)
            XCTAssertEqual(bundle.localizedString(forKey: "定位与隐私", value: nil, table: "Interface"), privacy)
            XCTAssertEqual(bundle.localizedString(forKey: "停止共享位置", value: nil, table: "Interface"), stop)
            for key in ["email", "google", "device"] {
                let full = "account_management.sign_in." + key
                XCTAssertNotEqual(bundle.localizedString(forKey: full, value: nil, table: nil), full)
            }
        }
    }

    func testArgumentsAreNeverTranslatedOrReinterpreted() {
        let label = L10n.ui("{1}，照片 {2}，共 {3} 张", "山{2}%@", "1", "4")
        XCTAssertEqual(label, L10n.usesChinese ? "山{2}%@，照片 1，共 4 张" : "山{2}%@, photo 1 of 4")
        XCTAssertEqual(L10n.ui("消息"), L10n.usesChinese ? "消息" : "Messages")
    }

    @MainActor func testLegacyValuesAndWireFormatAreLanguageIndependent() {
        XCTAssertEqual(AttachmentSource.choices("路线", hasRecent: false), [.favorites, .routes])
        XCTAssertEqual(OutingClock.wire.string(from: Date(timeIntervalSince1970: 0)), "1970-01-01")
        XCTAssertEqual(HikingReferencePath.shape([]), .segmented)
        XCTAssertEqual(HikingReferencePath.shapeLabel([]), "分段")
        XCTAssertEqual(HikingLibraryIndex.Visibility.published.rawValue, "公开")
        XCTAssertEqual(HikingLibraryIndex.Visibility.published.label, L10n.usesChinese ? "公开" : "Public")
    }
}
