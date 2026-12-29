import SwiftUI
import XCTest
@testable import HikingApp

nonisolated final class HK30BusinessFeedbackTests: XCTestCase {
    @MainActor private final class Recorder: NotificationClient {
        var events: [NotificationIntent] = []
        func publish(_ intent: NotificationIntent) { events.append(intent) }
    }

    @MainActor func testNoticeDoesNotDismissRecordingDrawerOrBlockTeamInvite() {
        let live = RecordingLiveSession()
        live.pendingInvite = "123456"
        XCTAssertTrue(live.canPreviewInvite)
        live.notice = "sharing stopped"
        XCTAssertFalse(live.coversRecordingDrawer)
        XCTAssertTrue(live.canPreviewInvite)
        live.openPlaceSheet()
        XCTAssertTrue(live.presenting)
        XCTAssertFalse(live.canPreviewInvite)
    }

    @MainActor func testMapAndPlaceSheetClaimSameNoticeOnlyOnce() {
        let live = RecordingLiveSession()
        let binding = Binding(get: { live.notice }, set: { live.notice = $0 })
        live.notice = "new"
        XCTAssertNil(LiveChatFeedback.take("old", from: binding))
        XCTAssertEqual(live.notice, "new")
        XCTAssertEqual(LiveChatFeedback.take("new", from: binding), "new")
        XCTAssertNil(live.notice)
        XCTAssertNil(LiveChatFeedback.take("new", from: binding))
        live.notice = "  \n"
        XCTAssertNil(LiveChatFeedback.take("  \n", from: binding))
        XCTAssertNil(live.notice)
    }

    @MainActor func testUIKitAlbumUsesInjectedFeedbackAndNeverPresentsAnAlertForRecipient() throws {
        let client = Recorder()
        let config = ChatAlbumPicker(roomType: "direct", limit: 1, caption: "", categories: [],
                                     onSend: { _, _, _, _, _ in XCTFail("unexpected send") },
                                     onCancel: {}, roomTitle: "测试用户", feedback: AppFeedback(client: client))
        let album = ChatAlbumController(config: config)
        defer { album.stop() }
        album.loadViewIfNeeded()
        album.recipient.sendActions(for: .touchUpInside)
        XCTAssertEqual(client.events.count, 1)
        let event = try XCTUnwrap(client.events.first)
        XCTAssertEqual(event.source, "chat.album")
        XCTAssertEqual(event.level, .info)
        XCTAssertTrue(event.message.contains("测试用户"))
        XCTAssertNil(album.presentedViewController)
    }

    @MainActor func testFullAlbumShowsWarningWithoutOpeningCameraOrRequestingAccess() {
        let client = Recorder()
        let config = ChatAlbumPicker(roomType: "team", limit: 1, caption: "", categories: [],
                                     onSend: { _, _, _, _, _ in XCTFail("unexpected send") },
                                     onCancel: {}, feedback: AppFeedback(client: client))
        let album = ChatAlbumController(config: config)
        defer { album.stop() }
        album.session.selected = [ChatAlbumItem(capture: UIImage())]
        album.openCamera()
        XCTAssertEqual(client.events.map(\.level), [.warning])
        XCTAssertNil(album.presentedViewController)
        XCTAssertEqual(album.session.selected.count, 1)
    }
}
