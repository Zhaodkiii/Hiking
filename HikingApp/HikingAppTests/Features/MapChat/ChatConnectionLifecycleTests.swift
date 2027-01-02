import SwiftUI
import XCTest
@testable import HikingApp

nonisolated final class ChatConnectionLifecycleTests: XCTestCase {
    @MainActor private func makeRuntime(exchange: @escaping ChatAPI.Exchange) throws -> ChatRuntime {
        let url = URL(string: "https://chat.invalid/")!
        let tokens = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: url,
                                       keychainService: UUID().uuidString)
        return ChatRuntime(api: DestinationAPI(baseURL: url, accountID: 9, tokens: tokens),
                           exchange: exchange, store: try ChatStore(directory: nil))
    }

    @MainActor func testShortReturnKeepsRuntimeButImmediatelyRevokesSharing() async throws {
        let chat = try makeRuntime { _, path, _, _, _ in
            XCTFail("Unexpected local request: \(path)")
            throw ChatFailure.stale
        }
        defer { chat.stop() }
        await chat.start(localOnly: true)
        let original = chat.generation
        let share = ChatPublicShare()
        share.start()
        chat.ownAvatarShare(share)
        chat.enterBackground(grace: .milliseconds(80))
        XCTAssertNil(share.request)
        XCTAssertTrue(chat.api.availability.backgrounded)
        await chat.start(localOnly: true)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(chat.generation, original)
        XCTAssertFalse(chat.api.availability.backgrounded)
        XCTAssertFalse(chat.realtimeSuspended)
    }

    @MainActor func testExpiryWhileSuspendedAndLogoutCancelPendingTimers() async throws {
        let chat = try makeRuntime { _, _, _, _, _ in throw ChatFailure.stale }
        await chat.start(localOnly: true)
        let first = chat.generation
        chat.enterBackground(grace: .zero)
        XCTAssertFalse(chat.resumeConnections())
        XCTAssertNotEqual(first, chat.generation)
        XCTAssertTrue(chat.realtimeSuspended)
        await chat.start(localOnly: true)
        chat.enterBackground(grace: .milliseconds(30))
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(chat.realtimeSuspended)
        await chat.start(localOnly: true)
        chat.enterBackground(grace: .milliseconds(30))
        chat.stop(logout: true)
        let loggedOut = chat.generation
        try await Task.sleep(for: .milliseconds(120))
        await chat.start(localOnly: true)
        XCTAssertEqual(loggedOut, chat.generation)
        XCTAssertTrue(chat.realtimeSuspended)
        XCTAssertFalse(chat.connectionDelayed)
    }

    @MainActor func testPrivateRevisionRequiresSuccessfulSyncAndSupportsLegacyServer() async throws {
        var reads = 0
        let chat = try makeRuntime { _, path, _, _, _ in
            XCTAssertEqual(path, "me/changes/")
            reads += 1
            if reads == 1 { throw URLError(.timedOut) }
            return Data(#"{"changes":[],"has_more":false,"cursor":"test"}"#.utf8)
        }
        defer { chat.stop() }
        for version in ["1", "1", "1", "2", "2"] {
            await chat.verifyPrivateChanges(revision: version)
        }
        XCTAssertEqual(reads, 3)
        await chat.verifyPrivateChanges(revision: nil)
        await chat.verifyPrivateChanges(revision: nil)
        XCTAssertEqual(reads, 5)
    }
}
