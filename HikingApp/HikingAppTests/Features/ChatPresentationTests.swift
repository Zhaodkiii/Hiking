import XCTest
@testable import HikingApp

nonisolated final class ChatPresentationTests: XCTestCase {
    private var room: ChatRoom {
        ChatRoom(roomId: "r", title: "武功山", type: "direct", state: "open", revision: 1,
                 timezone: "Asia/Shanghai", capabilities: ["send", "react", "team_pin"],
                 visibilityRevision: 1, serverTime: "2026-12-01T00:00:00Z")
    }

    @MainActor func testStrangerQuotaAndFriendshipAreIndependentFromCapabilities() {
        var direct = room
        XCTAssertFalse(direct.chatAllowsSend)
        direct.peer = ChatPeer(contactId: "c", author: .init(id: "a", name: "同伴"),
                               isMutual: false, hasDialogue: false, chatMode: "limited", remaining: 3, reserved: 0, canSend: true, foldMedia: true, relationRevision: 1)
        XCTAssertTrue(direct.chatAllowsSend)
        XCTAssertFalse(direct.chatAllowsReaction)
        XCTAssertFalse(direct.chatHasPinTool)
        direct.peer?.remaining = 0
        XCTAssertFalse(direct.chatAllowsSend)
        direct.peer?.remaining = nil
        XCTAssertFalse(direct.chatAllowsSend)
        direct.peer?.isMutual = true
        direct.peer?.chatMode = "mutual"
        direct.peer?.foldMedia = false
        XCTAssertTrue(direct.chatAllowsSend)
        XCTAssertTrue(direct.chatAllowsReaction)
        direct.peer?.canSend = false
        XCTAssertFalse(direct.chatAllowsSend)
    }

    @MainActor func testMutedRoomCannotSendEvenWithStaleSendCapability() {
        var destination = room
        destination.type = "destination"
        destination.capabilities.append("muted")
        XCTAssertFalse(destination.chatAllowsSend)
        XCTAssertFalse(destination.chatAllowsReaction)
        XCTAssertTrue(destination.chatRestriction.contains((L10n.usesChinese ? "禁言" : "muted")))
    }

    @MainActor func testTeamPinNeedsCurrentRouteAndWriteAccess() {
        var team = room
        team.type = "team"
        team.team = ChatPlanInfo(planId: "p", membershipEpoch: 1, members: [])
        XCTAssertFalse(team.chatHasPinTool)
        team.team?.routeVersionId = "v"
        XCTAssertTrue(team.chatHasPinTool)
        team.state = "archived"
        XCTAssertFalse(team.chatAllowsSend)
        XCTAssertFalse(team.chatAllowsReaction)
        XCTAssertFalse(team.chatHasPinTool)
    }

    @MainActor func testRequestFolderNeverLeaksToMainInbox() {
        var thread = ChatThread(roomId: "r", type: "direct", title: "武功山", folder: "requests",
                                unread: 1, pinned: false, muted: true, followed: false, lastReadSeq: "0",
                                visibilityRevision: 1, revision: 1)
        XCTAssertFalse(thread.matches("all", search: "武功"))
        thread.folder = "main"
        XCTAssertTrue(thread.matches("direct", search: "武功"))
        XCTAssertFalse(thread.matches("destination", search: ""))
        XCTAssertFalse(thread.matches("all", search: "其它"))
    }

    @MainActor func testUnknownIdentityAndNewMessageKindsHaveSafeFallbacks() {
        var message = ChatMessage(id: "m", roomId: "r", version: 1, publishSeq: "1", mine: false,
                                  kind: "future", schemaVersion: 3, submittedAt: "", publishedAt: "", expiresAt: "")
        XCTAssertEqual(message.shortText, (L10n.usesChinese ? "此消息暂不可显示" : "Message unavailable"))
        XCTAssertEqual(message.statusLabel, (L10n.usesChinese ? "位置未知" : "Unknown Location"))
        message.identity = "onsite"
        XCTAssertEqual(message.statusLabel, (L10n.usesChinese ? "现场" : "On Site"))
        message.identity = "offsite"
        XCTAssertEqual(message.statusLabel, (L10n.usesChinese ? "场外" : "Off Site"))
        message.kind = "image"
        XCTAssertEqual(message.shortText, (L10n.usesChinese ? "[图片]" : "[Photo]"))
        message.kind = "revoked"
        XCTAssertEqual(message.shortText, (L10n.usesChinese ? "消息已撤回" : "Message unsent"))
    }
}
