import CoreLocation
import Foundation
import Observation

nonisolated struct LiveMarker: Codable, Identifiable, Sendable, Equatable {
    let id, title, note: String
    let lat, lon: Double
    let photos: [UUID]
    var time: Double?
    var symbol: String?

    @MainActor static func pack(_ points: [HikingWaypoint], files: [HikingPhotoTransfer]) -> [Self] {
        let remote = Dictionary(uniqueKeysWithValues: files.map { ($0.id, $0.remoteID) }).compactMapValues { $0 }
        return points.map { item in
            Self(id: item.id, title: item.title, note: item.note,
                 lat: item.coordinate.latitude, lon: item.coordinate.longitude,
                 photos: item.photoURLs.compactMap { UUID(uuidString: $0.lastPathComponent).flatMap { remote[$0] } },
                 time: item.createdAt.timeIntervalSince1970, symbol: item.symbol)
        }
    }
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
    let session: UUID?
    var teamSession: UUID?
    enum CodingKeys: String, CodingKey {
        case session, markers, track, summary, receipt
        case teamSession = "team_session"
    }
    let markers: Blob?
    let track: Blob?
    var summary: Stats?
    var receipt: String?
}

@MainActor @Observable
final class HikingBroadcast {
    var context: HikingOSSContext?
    private(set) var isPublic = false
    private(set) var isTeam = false

    nonisolated struct Audience: Equatable, Sendable {
        let avatar: UUID?
        let team: UUID?
    }

    private func audience(_ recording: HikingRecordingSession) -> Audience {
        let live = recording.liveInteraction
        let mine = live.sharing.mine
        let avatar = isPublic ? mine.flatMap { $0.expiresAt > Date() ? UUID(uuidString: $0.id) : nil } : nil
        return Audience(avatar: avatar, team: isTeam && live.team.mapLocationReady ? live.team.sessionID : nil)
    }
    var interval = 60
    private(set) var delayed = false
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var active: UUID?
    @ObservationIgnored private var queue: Task<Void, Never>?
    @ObservationIgnored private var next = Date.distantPast
    @ObservationIgnored private var sending = false
    @ObservationIgnored private var confirmed: (count: Int, markers: [LiveMarker], track: LiveUpdate.Blob)?
    @ObservationIgnored private var transfer = HikingOSSFiles.makeTransferSession()

    // Persist opt-outs per draft and plan, including reconnects and app restarts.
    // A new hike gets the default again. Never grant public publication here.
    private func preferenceKey(_ recording: HikingRecordingSession) -> String? {
        recording.liveRecordID.map { "hike.teamDetailsDisabled." + $0 }
    }

    func clearTeamPreference(_ recording: HikingRecordingSession) {
        if let key = preferenceKey(recording) { UserDefaults.standard.removeObject(forKey: key) }
    }

    func restoreTeamSharing(_ recording: HikingRecordingSession) {
        guard recording.liveInteraction.team.sharing, let plan = recording.liveInteraction.team.team?.id,
              let key = preferenceKey(recording),
              UserDefaults.standard.stringArray(forKey: key)?.contains(plan) != true else { return }
        do { try setTeamSharing(true, recording: recording) }
        catch {
            stopTeam(recording)
            recording.liveInteraction.team.notice = L10n.ui("无法更新共享设置，请检查登录状态和本地存储")
        }
    }

    func setTeamSharing(_ enabled: Bool, recording: HikingRecordingSession) throws {
        guard let plan = recording.liveInteraction.team.team?.id, let key = preferenceKey(recording),
              recording.liveInteraction.team.sharing else { throw HikingOSSFileError.unavailable }
        var disabled = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        if enabled {
            if context != nil {
                try start(recording, teamOnly: true)
            } else {
                // Position may connect before the recording owner finishes binding.
                // No file transfer runs until the owner and draft are validated.
                isTeam = true
            }
            disabled.remove(plan)
        } else {
            disabled.insert(plan)
            stopTeam(recording)
        }
        if disabled.isEmpty { UserDefaults.standard.removeObject(forKey: key) }
        else { UserDefaults.standard.set(Array(disabled), forKey: key) }
    }

    func start(_ recording: HikingRecordingSession, teamOnly: Bool = false) throws {
        if teamOnly && !recording.liveInteraction.team.sharing { throw HikingOSSFileError.unavailable }
        guard let context, let store = recording.store, let id = recording.liveRecordID,
              let activity = UUID(uuidString: id), try context.sourceAccount() == context.accountID,
              recording.canShowActiveActivity else { throw HikingOSSFileError.accountChanged }
        try store.authorizeLiveActivity(id, owner: context.accountID, publish: !teamOnly)
        active = activity
        if teamOnly { isTeam = true } else { isPublic = true }
        recording.livePhotoDidSave?()
        wake()
        // SwiftUI cancels map tasks while a profile or detail page is on top.
        guard ticker == nil else { return }
        ticker = Task { [weak self, weak recording] in
            var lease: Audience?
            while !Task.isCancelled {
                if let self, let recording, self.isPublic || self.isTeam {
                    let current = self.audience(recording)
                    if current != lease { lease = current; self.wake() }
                    if current.avatar != nil || current.team != nil { self.tick(recording) }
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
        isPublic = false
        revoke(scope: "avatar")
        recording.livePhotoDidSave?()
        let sharing = recording.liveInteraction.sharing
        if sharing.request != nil { sharing.stop(); sharing.start() }
    }

    func stopTeam(_ recording: HikingRecordingSession) {
        guard isTeam else { return }
        if recording.recordingCrew?.active == true { recording.recordingCrew?.finish() }
        isTeam = false
        revoke(scope: "team")
        recording.livePhotoDidSave?()
    }

    func stop() {
        isTeam = false
        isPublic = false
        revoke(scope: "all")
    }

    private func revoke(scope: String) {
        guard let id = active else { return }
        if isTeam || isPublic {
            wake()
        } else {
            ticker?.cancel()
            ticker = nil
            confirmed = nil
            delayed = false
            active = nil
        }
        let previous = queue
        let api = context?.api
        queue = Task {
            await previous?.value
            for delay in [0, 2, 5] {
                do {
                    if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                    try await api?.endLive(id, scope: scope)
                    return
                } catch { if Task.isCancelled { return } }
            }
        }
    }

    func wake() { next = .distantPast }

    // One writer per device. A trigger during a PUT only schedules the newest state.
    func tick(_ recording: HikingRecordingSession) {
        let targets = audience(recording)
        guard !sending, next <= Date(), let activity = active, let context,
              targets.avatar != nil || targets.team != nil else { return }
        sending = true
        next = Date().addingTimeInterval(Double(interval))
        let previous = queue
        queue = Task { [weak recording] in
            await previous?.value
            defer { sending = false }
            guard let recording else { return }
            do {
                try await publish(recording, activity: activity, targets: targets, context: context)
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

    private func publish(_ recording: HikingRecordingSession, activity: UUID, targets: Audience,
                         context: HikingOSSContext) async throws {
        func validate() throws {
            guard active == activity, recording.canShowActiveActivity,
                  audience(recording) == targets,
                  try context.sourceAccount() == context.accountID else { throw CancellationError() }
        }
        try validate()
        guard let store = recording.store, let id = recording.liveRecordID,
              UUID(uuidString: id) == activity else { return }
        let files = try store.photoTransfers(owner: context.accountID, activity: id)
        let markers = LiveMarker.pack(recording.waypoints, files: files)
        let ref = recording.publishedReference.flatMap { UUID(uuidString: $0.versionId) }
        let stats = LiveUpdate.Stats(status: recording.phase == .paused ? "paused" : "recording",
            distance: recording.distanceMeters, ascent: recording.ascentMeters, altitude: recording.altitudeMeters,
            seconds: recording.seconds, count: markers.count, photos: markers.flatMap(\.photos),
            route: ref == nil ? "" : recording.recordingRouteName, reference: ref)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let count = recording.pointCount
        let cached = confirmed?.count == count && confirmed?.markers == markers ? confirmed?.track : nil
        var body = try await Self.prepare(folder, root: store.directory, activity: activity, id: id,
                                          targets: targets, markers: markers, hasTrack: count > 0, cached: cached)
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
                  put.headers["Content-MD5"] == (kind == "markers" ? body.markers?.md5 : body.track?.md5)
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
        if let track = body.track { confirmed = (count, markers, track) }
    }

    @concurrent private static func prepare(_ folder: URL, root: URL, activity: UUID, id: String,
                                           targets: Audience, markers: [LiveMarker], hasTrack: Bool,
                                           cached: LiveUpdate.Blob?) async throws -> LiveUpdate {
        if !hasTrack {
            let file = folder.appending(path: "markers")
            try JSONEncoder().encode(markers).write(to: file)
            return try LiveUpdate(session: targets.avatar, teamSession: targets.team, markers: .init(file), track: nil)
        }
        let track = folder.appending(path: "track")
        if cached == nil {
            try HikingTrackStore.exportTrack(directory: root, activityID: activity, recordID: id, to: track, markers: markers)
        }
        return try LiveUpdate(session: targets.avatar, teamSession: targets.team, markers: nil,
                              track: cached ?? .init(track))
    }
}
