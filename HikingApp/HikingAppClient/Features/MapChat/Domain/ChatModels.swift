// 对应 HikingServer/map_chat/openapi.json。序列号使用十进制字符串，避免跨端精度损失。
import Foundation

nonisolated struct ChatErrorData: Codable, Hashable, Sendable {
    var requestId: String? = nil
    var retryAfter: Int? = nil
    var remaining: Int? = nil
    var currentRevision: Int? = nil
    var reason: String? = nil
    var fields: [String: String]? = nil
}

nonisolated struct ChatError: Codable, Hashable, Sendable {
    var code: Int
    var msg: String
    var data: ChatErrorData? = nil
}

nonisolated struct ChatAck: Codable, Hashable, Sendable {
    var ok: Bool
    var revision: Int? = nil
}

nonisolated struct ChatPoint: Codable, Hashable, Sendable {
    var lon: Double
    var lat: Double
}

nonisolated struct ChatAuthor: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var avatarUrl: String? = nil
    var avatarLook: TrailLook? = nil
    var avatarRevision: String? = nil
    var avatarExpiresAt: String? = nil
}

nonisolated struct ChatPlace: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var point: ChatPoint
}

nonisolated struct ChatTopic: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
}

nonisolated struct ChatReply: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var available: Bool
    var excerpt: String? = nil
}

nonisolated struct ChatLocation: Codable, Hashable, Sendable {
    var level: String
    var label: String
}

nonisolated struct ChatPin: Codable, Hashable, Sendable {
    var source: String
    var point: ChatPoint
    var label: String
    var sampledAt: String
    var routeVersionId: String
}

/// The sender may render a local projection, never substitute source bytes for an OSS variant.
nonisolated struct ChatSenderPreview: Codable, Hashable, Sendable {
    let clientMediaId: String
    let sha256: String
    let byteCount: Int
    let readValidUntil: String
}

nonisolated struct ChatAttachment: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var source: String
    var width: Int
    var height: Int
    var ordinal: Int? = nil
    var quality: String? = nil
    var availableVariants: [String]? = nil
    var version: Int? = nil
    var visibility: String? = nil
    var senderPreview: ChatSenderPreview? = nil
    enum CodingKeys: String, CodingKey {
        case id = "mediaId"
        case source, width, height, ordinal, quality, availableVariants, version, visibility, senderPreview
    }
}

extension ChatAttachment {
    nonisolated func localPreviewKey(_ clientID: String) -> String {
        guard let ordinal, ordinal > 0 else { return clientID }
        return "\(clientID)/\(ordinal)"
    }

    nonisolated init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let ordinal = try fields.decodeIfPresent(Int.self, forKey: .ordinal)
        let visibility = try fields.decodeIfPresent(String.self, forKey: .visibility)
        if visibility == "folded" {
            self.init(id: "folded-\(ordinal ?? 0)", source: "", width: 1, height: 1, ordinal: ordinal, visibility: visibility)
            return
        }
        self.init(id: try fields.decode(String.self, forKey: .id),
                  source: try fields.decode(String.self, forKey: .source),
                  width: try fields.decode(Int.self, forKey: .width), height: try fields.decode(Int.self, forKey: .height),
                  ordinal: ordinal, quality: try fields.decodeIfPresent(String.self, forKey: .quality),
                  availableVariants: try fields.decodeIfPresent([String].self, forKey: .availableVariants),
                  version: try fields.decodeIfPresent(Int.self, forKey: .version), visibility: visibility,
                  senderPreview: try? fields.decode(ChatSenderPreview.self, forKey: .senderPreview))
    }
}

nonisolated struct ChatSticker: Codable, Hashable, Sendable {
    var packId: String
    var stickerId: String
    var assetVersion: Int
    var alt: String
}

nonisolated struct ChatReaction: Codable, Hashable, Sendable {
    var key: String
    var count: Int
    var mine: Bool
}

nonisolated struct ChatMessage: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var roomId: String
    var version: Int
    var publishSeq: String
    var author: ChatAuthor? = nil
    var mine: Bool
    var clientMessageId: String? = nil
    var kind: String
    var outing: Bool? = nil
    var schemaVersion: Int
    var body: String? = nil
    var topic: ChatTopic? = nil
    var identity: String? = nil
    var location: ChatLocation? = nil
    var pin: ChatPin? = nil
    var attachments: [ChatAttachment]? = nil
    var presentation: String? = nil
    var media: ChatAttachment? {
        get { attachments?.first }
        set { attachments = newValue.map { [$0] } }
    }
    var resource: ChatSharedResource? = nil
    var card: ChatTeamCard? = nil
    var replyTo: ChatReply? = nil
    var sticker: ChatSticker? = nil
    var reactions: [ChatReaction]? = nil
    var submittedAt: String
    var publishedAt: String
    var observedAt: String? = nil
    var expiresAt: String
}

nonisolated struct ChatPresenceInput: Codable, Hashable, Sendable {
    var identity: String
    var boundaryRevision: Int? = nil
    var sampledAt: String? = nil
    var consentVersion: Int? = nil
}

nonisolated struct ChatLocationInput: Codable, Hashable, Sendable {
    var state: String
    var previewId: String? = nil
}

nonisolated struct ChatSend: Codable, Hashable, Sendable, Identifiable {
    var clientMessageId: String
    var kind: String
    var entryKind: String? = nil
    var body: String? = nil
    var mediaIds: [String]? = nil
    var uploadGenerations: [Int]? = nil
    var mediaId: String? {
        get { mediaIds?.first }
        set { mediaIds = newValue.map { [$0] } }
    }
    var presentation: String? = nil
    var resource: ChatSharedResource? = nil
    var pin: ChatPin? = nil
    var sticker: ChatSticker? = nil
    var replyToId: String? = nil
    var topicPlaceId: String? = nil
    var mentionAuthorIds: [String]? = nil
    var presenceSnapshot: ChatPresenceInput? = nil
    var location: ChatLocationInput? = nil
    var observedAt: String? = nil
    var id: String { clientMessageId }
}

nonisolated struct ChatReceipt: Codable, Hashable, Sendable, Identifiable {
    var clientMessageId: String
    var messageId: String
    var state: String
    var version: Int
    var submittedAt: String
    var phase: String? = nil
    var publishSeq: String? = nil
    var publishedAt: String? = nil
    var reasonCode: String? = nil
    var remaining: Int? = nil
    var message: ChatMessage? = nil
    var id: String { clientMessageId }
}

nonisolated struct ChatHistory: Codable, Hashable, Sendable {
    var items: [ChatMessage]
    var nextCursor: String? = nil
    var watermark: String
    var visibilityRevision: Int
    var serverTime: String
    var firstUnreadId: String? = nil
    var unreadCount: Int? = nil
    var coverage: ChatCoverage? = nil
}

nonisolated struct ChatContext: Codable, Hashable, Sendable {
    var items: [ChatMessage]
    var anchorId: String
    var beforeCursor: String? = nil
    var afterCursor: String? = nil
    var watermark: String
    var visibilityRevision: Int
    var coverage: ChatCoverage? = nil
}

nonisolated struct ChatEvent: Codable, Hashable, Sendable {
    var seq: String
    var kind: String
    var subjectId: String
    var version: Int
    var message: ChatMessage? = nil
}

nonisolated struct ChatEvents: Codable, Hashable, Sendable {
    var events: [ChatEvent]
    var scannedThrough: String
    var watermark: String
    var hasMore: Bool
    var visibilityRevision: Int
}

nonisolated struct ChatArea: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var range: String
    var center: ChatPoint
}

nonisolated struct ChatDistribution: Codable, Hashable, Sendable {
    var status: String
    var scope: String
    var batch: String
    var asOf: String
    var validUntil: String
    var range: String? = nil
    var areas: [ChatArea]
}

nonisolated struct ChatPreview: Codable, Hashable, Sendable {
    var latestVisibleMessage: String? = nil
    var publishedAt: String? = nil
    var unread: Int
    var presenceRange: String? = nil
    var asOf: String? = nil
    var validUntil: String? = nil
}

nonisolated struct ChatDiscovery: Codable, Hashable, Sendable, Identifiable {
    var roomId: String
    var destinationId: String
    var title: String
    var region: String
    var state: String
    var boundaryRevision: Int? = nil
    var match: String
    var distanceM: Double? = nil
    var preview: ChatPreview? = nil
    var id: String { roomId }
}

nonisolated struct ChatDiscoveryPage: Codable, Hashable, Sendable {
    var items: [ChatDiscovery]
    var nextCursor: String? = nil
    var serverTime: String
}

nonisolated struct ChatPeer: Codable, Hashable, Sendable, Identifiable {
    var contactId: String
    var author: ChatAuthor
    var isMutual: Bool
    var hasDialogue: Bool
    var chatMode: String
    var remaining: Int? = nil
    var reserved: Int
    var canSend: Bool
    var foldMedia: Bool
    var relationRevision: Int
    var canInvite: Bool? = nil
    var reason: String? = nil
    var id: String { contactId }
}

nonisolated struct ChatPlanInfo: Codable, Hashable, Sendable {
    var planId: String
    var routeVersionId: String? = nil
    var teamOnly: Bool? = nil
    var membershipEpoch: Int
    var memberRevision: Int? = nil
    var itineraryRevision: Int? = nil
    var members: [ChatAuthor]
    var teamKind: String? = nil
}

nonisolated struct ChatRoom: Codable, Hashable, Sendable, Identifiable {
    var roomId: String
    var title: String
    var type: String
    var state: String
    var revision: Int
    var timezone: String
    var capabilities: [String]
    var visibilityRevision: Int
    var serverTime: String
    var destinationId: String? = nil
    var boundaryRevision: Int? = nil
    var places: [ChatPlace]? = nil
    var team: ChatPlanInfo? = nil
    var peer: ChatPeer? = nil
    var id: String { roomId }
    struct Limits: Codable, Sendable, Hashable {
        let photosPerSend: Int
        let canSchedule: Bool
    }
    var actions: [String]? = nil
    var limits: Limits? = nil
    var pinnedCards: [ChatTeamCard]? = nil
    var teamEnded: Bool? = nil
    var readValidUntil: String? = nil
    var writeValidUntil: String? = nil
    var eventWatermark: String? = nil
    var minAfter: String? = nil
}

nonisolated struct ChatThread: Codable, Hashable, Sendable, Identifiable {
    var roomId: String
    var type: String
    var title: String
    var folder: String
    var preview: String? = nil
    var latestAt: String? = nil
    var unread: Int
    var pinned: Bool
    var muted: Bool
    var followed: Bool
    var lastReadSeq: String
    var visibilityRevision: Int
    var revision: Int
    var coverUrl: String? = nil
    var avatarUrl: String? = nil
    var avatarLook: TrailLook? = nil
    var avatarRevision: String? = nil
    var id: String { roomId }
    var projectionRev: Int? = nil
    var latestSeq: String? = nil
    var latestId: String? = nil
    var firstUnreadId: String? = nil
    var validUntil: String? = nil
    var nextExpiryAt: String? = nil
    var membershipEpoch: Int? = nil
    var notificationPreference: String? = nil
    var teamEnded: Bool? = nil
}

nonisolated struct ChatInbox: Codable, Hashable, Sendable {
    var items: [ChatThread]
    var nextCursor: String? = nil
    var serverTime: String
    var badge: Int
    var unreadThreads: Int? = nil
    var requestUnread: Int? = nil
}

nonisolated struct ChatTicket: Codable, Hashable, Sendable {
    var ticket: String
    var expiresAt: String
    var socketPath: String
}

nonisolated struct ChatUpload: Codable, Hashable, Sendable {
    var method: String
    var url: String
    var headers: [String: String]
    var expiresAt: String
    var maxBytes: Int
}

nonisolated struct ChatMedia: Codable, Hashable, Sendable, Identifiable {
    var mediaId: String
    var state: String
    var phase: String
    var retryable: Bool
    var expiresAt: String? = nil
    var upload: ChatUpload? = nil
    var generation: Int? = nil
    var reasonCode: String? = nil
    var messageId: String? = nil
    var id: String { mediaId }
}

nonisolated struct ChatLink: Codable, Hashable, Sendable, Identifiable {
    var mediaId: String
    var variant: String
    var available: Bool
    var url: String? = nil
    var expiresAt: String? = nil
    var id: String { mediaId }
    var resourceRev: Int? = nil
    var readValidUntil: String? = nil
}

nonisolated struct ChatLinks: Codable, Hashable, Sendable {
    var items: [ChatLink]
}

nonisolated struct ChatSession: Codable, Hashable, Sendable, Identifiable {
    var sessionId: String
    var generation: Int
    var leaseUntil: String
    var intervalSeconds: Int
    var id: String { sessionId }
}

nonisolated struct ChatAccepted: Codable, Hashable, Sendable {
    var accepted: Bool
    var ownAvatar: ChatAvatar? = nil
    var expiresAt: String
    var leaseUntil: String
}

nonisolated struct ChatLocPreview: Codable, Hashable, Sendable {
    var level: String
    var label: String
    var previewId: String
    var expiresAt: String
}

nonisolated struct ChatAvatar: Codable, Hashable, Sendable, Identifiable {
    var team: PersonTeam? = nil
    var look: TrailLook? = nil
    var outing: OutingPerson? = nil
    var sessionId: String
    var author: ChatAuthor
    var areaKey: String
    var label: String
    var center: ChatPoint
    var sampledAt: String
    var expiresAt: String
    var id: String { sessionId }
}

nonisolated struct ChatAvatars: Codable, Hashable, Sendable {
    var items: [ChatAvatar]
    var revision: Int
    var serverTime: String
}

nonisolated struct ChatTeamPoint: Codable, Hashable, Sendable, Identifiable {
    var look: TrailLook? = nil
    var sessionId: String
    var author: ChatAuthor
    var point: ChatPoint
    var sampledAt: String
    var expiresAt: String
    var accuracyM: Double
    var headingDeg: Double? = nil
    var progress: Double? = nil
    var stationary: Bool? = nil
    var id: String { sessionId }
}

nonisolated struct ChatPositions: Codable, Hashable, Sendable {
    var items: [ChatTeamPoint]
    var memberRevision: Int
    var serverTime: String
}

nonisolated struct ChatCleanupPreview: Codable, Hashable, Sendable {
    var scope: String
    var count: Int
    var cutoff: String
    var confirmationToken: String
}

nonisolated struct ChatCleanup: Codable, Hashable, Sendable {
    var jobId: String
    var state: String
    var affectedCount: Int
    var completedAt: String? = nil
}

nonisolated struct ChatCard: Codable, Hashable, Sendable {
    var profileState: String
    var publicId: String? = nil
    var author: ChatAuthor? = nil
    var contactId: String? = nil
    var contactToken: String? = nil
    var expiresAt: String? = nil
    var actions: [String]
}

nonisolated struct ChatFriend: Codable, Hashable, Sendable, Identifiable {
    var contactId: String
    var name: String
    var avatarUrl: String? = nil
    var avatarLook: TrailLook? = nil
    var avatarRevision: String? = nil
    var id: String { contactId }
    var publicId: String? = nil
    var isMutual: Bool
}

nonisolated struct ChatFriendPage: Codable, Hashable, Sendable {
    var items: [ChatFriend]
    var nextCursor: String? = nil
    var serverTime: String
}

nonisolated struct ChatRelation: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var visibilityRevision: Int
}

nonisolated struct ChatRelationPage: Codable, Hashable, Sendable {
    var items: [ChatRelation]
    var nextCursor: String? = nil
    var serverTime: String
}

nonisolated struct ChatPrefs: Codable, Hashable, Sendable {
    var allowStrangerDm: Bool
    var revision: Int
}

nonisolated struct ChatCase: Codable, Hashable, Sendable, Identifiable {
    var caseId: String
    var state: String
    var category: String
    var createdAt: String
    var conclusion: String? = nil
    var id: String { caseId }
}

nonisolated struct ChatCasePage: Codable, Hashable, Sendable {
    var items: [ChatCase]
    var nextCursor: String? = nil
    var serverTime: String
}

nonisolated struct ChatDirectInput: Codable, Hashable, Sendable {
    var contactId: String? = nil
    var contactToken: String? = nil
}

nonisolated struct ChatSetThreadBody: Codable, Hashable, Sendable {
    var readThrough: String? = nil
    var muted: Bool? = nil
    var pinned: Bool? = nil
    var followed: Bool? = nil
    var hide: Bool? = nil
    var expectedRevision: Int? = nil
}

nonisolated struct ChatTicketBody: Codable, Hashable, Sendable {
    var roomId: String? = nil
}

nonisolated struct ChatAllocateMediaBody: Codable, Hashable, Sendable {
    var clientMediaId: String
    var mime: String
    var bytes: Int
    var sha256: String
    var source: String
    var width: Int? = nil
    var height: Int? = nil
    var quality = "standard"
    var contentMd5: String? = nil
}

nonisolated struct ChatGetLinkBody: Codable, Hashable, Sendable {
    var variant: String
    var reveal: Bool? = nil
}

nonisolated struct ChatBatchLinksBody: Codable, Hashable, Sendable {
    var mediaIds: [String]
}

nonisolated struct ChatPreviewLocationBody: Codable, Hashable, Sendable {
    var areaKey: String
    var sampledAt: String
    var boundaryRevision: Int
    var accuracyBand: String
}

nonisolated struct ChatAnonymousStartBody: Codable, Hashable, Sendable, Identifiable {
    var clientSessionId: String
    var takeover: Bool
    var policyVersion: Int
    var roomId: String
    var boundaryRevision: Int
    var id: String { roomId }
}

nonisolated struct ChatAnonymousUpdateBody: Codable, Hashable, Sendable {
    var generation: Int
    var seq: String
    var sampledAt: String
    var areaKey: String
    var boundaryRevision: Int
    var accuracyBand: String
}

nonisolated struct ChatAvatarStartBody: Codable, Hashable, Sendable {
    var clientSessionId: String
    var takeover: Bool
    var policyVersion: Int
    var boundaryRevision: Int
}

nonisolated struct ChatAvatarUpdateBody: Codable, Hashable, Sendable {
    var generation: Int
    var seq: String
    var sampledAt: String
    var point: ChatPoint
    var boundaryRevision: Int
    var accuracyBand: String
}

nonisolated struct ChatTeamStartBody: Codable, Hashable, Sendable {
    var clientSessionId: String
    var takeover: Bool
    var policyVersion: Int
    var mapVisible: Bool? = nil
    var mode = "itinerary"
    var durationMinutes: Int? = nil
    var memberRevision: Int
    var itineraryRevision: Int
}

nonisolated struct ChatTeamUpdateBody: Codable, Hashable, Sendable {
    var generation: Int
    var seq: String
    var sampledAt: String
    var memberRevision: Int
    var point: ChatPoint
    var accuracyM: Double
    var headingDeg: Double? = nil
    var progress: Double? = nil
    var stationary: Bool? = nil
}

nonisolated struct ChatStartCleanupBody: Codable, Hashable, Sendable {
    var confirmationToken: String
    var clientRequestId: String
}

nonisolated struct ChatCreateBlocksBody: Codable, Hashable, Sendable, Identifiable {
    var roomId: String
    var publicAuthorId: String
    var id: String { roomId }
}

nonisolated struct ChatCreateDeniesBody: Codable, Hashable, Sendable {
    var contactId: String? = nil
    var contactToken: String? = nil
}

nonisolated struct ChatUpdatePrefsBody: Codable, Hashable, Sendable {
    var allowStrangerDm: Bool
    var expectedRevision: Int
}

nonisolated struct ChatReportBody: Codable, Hashable, Sendable {
    var category: String
    var detail: String? = nil
    var clientRequestId: String
}

nonisolated struct ChatAppealBody: Codable, Hashable, Sendable, Identifiable {
    var caseId: String
    var reason: String
    var id: String { caseId }
}

nonisolated struct ChatCoverage: Codable, Hashable, Sendable {
    var lo: String
    var hi: String
    var reachedStart: Bool
    var reachedEnd: Bool
    var generationHint: String
}

nonisolated struct ChatRemoval: Codable, Hashable, Sendable {
    var roomId: String
    var reason: String
    var projectionRev: Int
}

nonisolated struct ChatInvalidation: Codable, Hashable, Sendable {
    var scope: String
    var targetId: String? = nil
    var revision: Int
    var action: String
}

nonisolated struct ChatCounters: Codable, Hashable, Sendable {
    var badge: Int
    var unreadThreads: Int
    var requestUnread: Int
    var counterRev: Int
}

nonisolated struct ChatServiceItem: Codable, Hashable, Sendable {
    var kind: String
    var title: String
    var preview: String
    var latestAt: String
    var unread: Int? = nil
    var pending: Int? = nil
}

nonisolated struct ChatServices: Codable, Hashable, Sendable {
    var plan: ChatServiceItem? = nil
    var outing: ChatServiceItem? = nil
    var unavailable: [String]
    var serverTime: String
}

nonisolated struct ChatInboxSync: Codable, Hashable, Sendable {
    var state: String
    var nextToken: String? = nil
    var nextCursor: String? = nil
    var hasMore: Bool
    var visibilityRevision: Int
    var serverTime: String
    var upserts: [ChatThread]
    var removals: [ChatRemoval]
    var invalidations: [ChatInvalidation]
    var counters: ChatCounters? = nil
    var services: ChatServices? = nil
}
