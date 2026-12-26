import CoreLocation
import Foundation
import Observation

nonisolated struct LiveMarker: Codable, Identifiable, Sendable {
    let id, title, note: String
    let lat, lon: Double
    let photos: [UUID]
}

nonisolated struct LiveUpdate: Encodable, Sendable {
    struct Blob: Encodable, Sendable {
        let size: Int
        let sha, md5: String
        init(_ file: URL) throws {
            let result = try HikingOSSFiles.inspect(file, withMD5: true)
            guard let checksum = result.2 else { throw HikingOSSFileError.corruptFile }
            size = result.0
            sha = result.1
            md5 = checksum
        }
    }
    struct Stats: Encodable, Sendable {
        let status: String
        let distance, ascent: Double
        let altitude: Double?
        let seconds, count: Int
        let photos: [UUID]
        let route: String
        let reference: UUID?
    }
    let session: UUID
    let markers: Blob
    let track: Blob?
    var summary: Stats?
    var receipt: String?
}

@MainActor @Observable
final class HikingBroadcast {
    var context: HikingOSSContext?
    private(set) var isPublic = false
    var interval = 60
    private(set) var delayed = false
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var active: UUID?
    @ObservationIgnored private var queue: Task<Void, Never>?
    @ObservationIgnored private var next = Date.distantPast
    @ObservationIgnored private var sending = false
    @ObservationIgnored private var confirmed: (count: Int, track: LiveUpdate.Blob)?
    @ObservationIgnored private var transfer = HikingOSSFiles.makeTransferSession()

    func start(_ recording: HikingRecordingSession) throws {
        guard let context, let store = recording.store, let id = recording.liveRecordID,
              let activity = UUID(uuidString: id), try context.sourceAccount() == context.accountID,
              recording.canShowActiveActivity else { throw HikingOSSFileError.accountChanged }
        try store.authorizeLiveActivity(id, owner: context.accountID)
        active = activity
        isPublic = true
        recording.livePhotoDidSave?()
        wake()
        // SwiftUI cancels map tasks while a profile or detail page is on top.
        guard ticker == nil else { return }
        ticker = Task { [weak self, weak recording] in
            var lease: String?
            while !Task.isCancelled {
                if let self, let recording, self.isPublic {
                    let current = recording.liveInteraction.sharing.mine?.id
                    if current != lease { lease = current; self.wake() }
                    if current != nil { self.tick(recording) }
                } else { return }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func makePrivate(_ recording: HikingRecordingSession) throws {
        guard let id = recording.liveRecordID, let store = recording.store else {
            throw HikingOSSFileError.unavailable
        }
        try store.execute("DELETE FROM hike_publication_consent WHERE hike=? AND revision=1", [.text(id)])
        stop()
        recording.livePhotoDidSave?()
        let sharing = recording.liveInteraction.sharing
        if sharing.request != nil { sharing.stop(); sharing.start() }
    }

    func stop() {
        ticker?.cancel()
        ticker = nil
        confirmed = nil
        isPublic = false
        delayed = false
        guard let id = active else { return }
        active = nil
        let previous = queue
        let api = context?.api
        queue = Task {
            await previous?.value
            try? await api?.endLive(id)
        }
    }

    func wake() { next = .distantPast }

    // One writer per device. A trigger during a PUT only schedules the newest state.
    func tick(_ recording: HikingRecordingSession) {
        guard !sending, next <= Date(), let activity = active, let context,
              let mine = recording.liveInteraction.sharing.mine, mine.expiresAt > Date(),
              let session = UUID(uuidString: mine.id) else { return }
        sending = true
        next = Date().addingTimeInterval(Double(interval))
        let previous = queue
        queue = Task { [weak recording] in
            await previous?.value
            defer { sending = false }
            guard let recording else { return }
            do {
                try await publish(recording, activity: activity, session: session, context: context)
                delayed = false
            } catch {
                delayed = active == activity
                next = min(next, Date().addingTimeInterval(15))
            }
        }
    }

    private struct Grant: Decodable {
        struct Put: Decodable { let url: URL; let headers: [String: String] }
        let receipt: String
        let grants: [String: Put]
    }
    private struct Done: Decodable { let ok: Bool }

    private func publish(_ recording: HikingRecordingSession, activity: UUID, session: UUID,
                         context: HikingOSSContext) async throws {
        func validate() throws {
            guard active == activity, recording.canShowActiveActivity,
                  recording.liveInteraction.sharing.mine?.id.lowercased() == session.uuidString.lowercased(),
                  try context.sourceAccount() == context.accountID else { throw CancellationError() }
        }
        try validate()
        guard let store = recording.store, let id = recording.liveRecordID,
              UUID(uuidString: id) == activity else { return }
        let files = try store.photoTransfers(owner: context.accountID, activity: id)
        let remote = Dictionary(uniqueKeysWithValues: files.map { ($0.id, $0.remoteID) }).compactMapValues { $0 }
        let markers = recording.waypoints.map { item in
            LiveMarker(id: item.id, title: item.title, note: item.note,
                       lat: item.coordinate.latitude, lon: item.coordinate.longitude,
                       photos: item.photoURLs.compactMap { UUID(uuidString: $0.lastPathComponent).flatMap { remote[$0] } })
        }
        let ref = recording.publishedReference.flatMap { UUID(uuidString: $0.versionId) }
        let stats = LiveUpdate.Stats(status: recording.phase == .paused ? "paused" : "recording",
            distance: recording.distanceMeters, ascent: recording.ascentMeters, altitude: recording.altitudeMeters,
            seconds: recording.seconds, count: markers.count, photos: markers.flatMap(\.photos),
            route: ref == nil ? "" : recording.recordingRouteName, reference: ref)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let count = recording.pointCount
        let cached = confirmed?.count == count ? confirmed?.track : nil
        var body = try await Self.prepare(folder, root: store.directory, activity: activity, id: id,
                                          session: session, markers: markers, hasTrack: count > 0, cached: cached)
        try validate()
        let grant: Grant = try await context.api.livePost(activity, body: body)
        if cached != nil, grant.grants["track"] != nil {
            // The server no longer has the last successful registration.
            confirmed = nil
            wake()
            return
        }
        for (kind, put) in grant.grants {
            try validate()
            guard ["markers", "track"].contains(kind), HikingDirectUpload.isBucket(put.url.host ?? ""),
                  put.headers["x-oss-object-acl"] == "private",
                  put.headers["Content-MD5"] == (kind == "markers" ? body.markers.md5 : body.track?.md5)
            else { throw HikingOSSFileError.badResponse }
            var request = try HikingOSSFiles.signedRequest(put.url, method: "PUT")
            request.allHTTPHeaderFields = put.headers
            let (_, response) = try await transfer.upload(for: request, fromFile: folder.appending(path: kind))
            try HikingOSSFiles.check(response)
        }
        try validate()
        body.receipt = grant.receipt
        body.summary = stats
        let _: Done = try await context.api.livePost(activity, body: body)
        try validate()
        if let track = body.track { confirmed = (count, track) }
    }

    @concurrent private static func prepare(_ folder: URL, root: URL, activity: UUID, id: String,
                                           session: UUID, markers: [LiveMarker], hasTrack: Bool,
                                           cached: LiveUpdate.Blob?) async throws -> LiveUpdate {
        let markerFile = folder.appending(path: "markers")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(markers).write(to: markerFile)
        let track = folder.appending(path: "track")
        if hasTrack && cached == nil {
            try HikingTrackStore.exportTrack(directory: root, activityID: activity, recordID: id, to: track)
        }
        return try LiveUpdate(session: session, markers: .init(markerFile), track: cached ?? (hasTrack ? .init(track) : nil))
    }
}
