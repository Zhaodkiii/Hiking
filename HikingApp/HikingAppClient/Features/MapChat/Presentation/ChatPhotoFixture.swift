#if DEBUG
import SwiftUI
import CoreLocation

/// Standalone test room with generated colors, an ephemeral database and no API transport.
enum ChatPhotoFixture {
    static func make() async throws -> (ChatRuntime, ChatRoom, [ChatMessage]) {
        let time = "2026-12-23T02:00:00Z"
        let room = ChatRoom(roomId: "r", title: "山路", type: "destination", state: "open", revision: 1,
            timezone: "Asia/Shanghai", capabilities: ["read", "send", "image"], visibilityRevision: 4, serverTime: time, destinationId: "park")
        let store = try ChatStore(directory: nil)
        guard let url = URL(string: "https://chat.example.invalid") else { throw ChatFailure.image }
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: url, keychainService: UUID().uuidString)
        let api = DestinationAPI(baseURL: url, accountID: 1, tokens: auth)
        let runtime = ChatRuntime(api: api, exchange: { _,_,_,_,_ in
            throw ChatFailure.permission
        }, store: store)
        runtime.activeRoom = room
        let rows = (1...24).map { index in
            ChatMessage(id: "m\(index)", roomId: room.id, version: 1, publishSeq: String(index),
                mine: true, kind: "image", schemaVersion: 1, attachments: [
                    ChatAttachment(id: "i\(index)", source: "album", width: 1206, height: 2622,
                                   version: 1, visibility: "visible")],
                submittedAt: time, publishedAt: time, expiresAt: "2026-12-24T02:00:00Z")
        }
        try await store.history(.init(items: rows, watermark: "24", visibilityRevision: 4, serverTime: time), in: room)
        for (index, row) in rows.enumerated() {
            guard let photo = row.media else { throw ChatFailure.image }
            let link = ChatLink(mediaId: photo.id, variant: "thumb", available: true, resourceRev: 1,
                                readValidUntil: "2026-12-23T02:30:00Z")
            let rect = CGRect(x: 0, y: 0, width: 84, height: 183)
            let data = UIGraphicsImageRenderer(size: rect.size).jpegData(withCompressionQuality: 0.85) {
                UIColor(hue: CGFloat(index) / 24, saturation: 1, brightness: 1, alpha: 1).setFill()
                $0.fill(rect)
            }
            try await store.saveMedia(data, link: link, room: room.id, messageID: row.id)
            var display = link
            display.variant = "display"
            try await store.saveMedia(data, link: display, room: room.id, messageID: row.id)
        }
        try await runtime.publish(room)
        return (runtime, room, rows)
    }
}

struct ChatPhotoTestScreen: View {
    nonisolated private final class TestLocation: CLLocationManager {
        override var authorizationStatus: CLAuthorizationStatus { .authorizedAlways }
        override var accuracyAuthorization: CLAccuracyAuthorization { .fullAccuracy }
        override func startUpdatingLocation() {}
        override func stopUpdatingLocation() {}
    }

    private let testZoom = ProcessInfo.processInfo.arguments.contains("-recording-zoom")
    @State private var showsRecording = false
    @State private var recording: HikingRecordingSession?
    @State private var runtime: ChatRuntime?
    @State private var session = ConversationSession()
    @State private var pair = OutingConversation()
    @State private var failure = false

    var body: some View {
        Group {
            if ProcessInfo.processInfo.arguments.contains("-gallery-paging") {
                PagingFixture()
            } else if let runtime, let recording {
                if testZoom {
                    NavigationStack {
                        HikingLiveMapPage()
                    }
                    .recordingTab(active: showsRecording) {
                        HikingRecordingView(session: recording) {
                            showsRecording = false
                            recording.liveInteraction.resetSheetPresentation()
                        }
                    }
                    .environment(\.placeOpenRecording, { showsRecording = true })
                    .environmentObject(recording)
                    .environment(runtime)
                    .environment(\.destinationAPI, runtime.destinationAPI)
                } else {
                    HikingRecordingView(session: recording, onClose: {})
                        .environment(runtime)
                        .environment(\.destinationAPI, runtime.destinationAPI)
                }
            } else if let runtime, let room = runtime.activeRoom {
                ChatTimelineView(room: room, firstUnread: nil, focus: nil, session: session, visible: true,
                                 jump: 0, canMarkRead: false, inspect: { _ in }, reply: { _ in },
                                 report: { _ in }, context: { _ in }) {
                    Text(L10n.ui("滚动测试")).frame(height: 48)
                }
                .environment(runtime)
                .environment(pair)
            } else if failure {
                Text(L10n.ui("无法准备测试图片"))
            } else {
                ProgressView()
            }
        }
        .task {
            guard runtime == nil, !ProcessInfo.processInfo.arguments.contains("-gallery-paging") else { return }
            do {
                let (client, room, _) = try await ChatPhotoFixture.make()
                if testZoom || ProcessInfo.processInfo.arguments.contains("-recording-photos") {
                    let record = HikingRecordingSession(locationManager: TestLocation(),
                        storeDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
                    client.imageOffline = true
                    if !ProcessInfo.processInfo.arguments.contains("-recording-ready") { record.start() }
                    if !testZoom {
                        try await record.liveInteraction.enter(ChatDiscovery(roomId: room.id, destinationId: "park",
                            title: room.title, region: "", state: "open", match: "inside"), runtime: client)
                    }
                    recording = record
                }
                runtime = client
            }
            catch { failure = true }
        }
    }
}

private struct PagingFixture: View {
    private func frame(_ index: Int, width: CGFloat) -> UIImage {
        let size = CGSize(width: width, height: width * 4 / 3)
        return UIGraphicsImageRenderer(size: size).image { context in
            UIColor(hue: CGFloat(index) / 6, saturation: 0.85, brightness: 0.95, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    var body: some View {
        UnifiedFilePreview(count: 6, startIndex: 2, style: .secondCamera,
                           thumbnail: { frame($0, width: 48) }, placeholder: { frame($0, width: 96) }) { index, files in
            try await Task.sleep(for: .milliseconds(350))
            guard let data = frame(index, width: 450).jpegData(compressionQuality: 0.9) else { throw ChatFailure.image }
            return try await files.image(data: data, title: "Photo")
        }
    }
}
#endif
