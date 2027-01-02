import CoreLocation
import Observation

/// Recording-scoped team membership is independent of the currently displayed chat room.
@MainActor @Observable
final class TrailTeamSession {
    private(set) var team: PlanLiveSnapshot? { didSet { refreshMapPeople() } }
    private(set) var items: [PlanLiveSnapshot] = []
    private(set) var recording = true
    private(set) var positions: [ChatTeamPoint] = [] { didSet { refreshMapPeople() } }
    private(set) var mapPeople: [LivePerson] = []

    // A GPS fix or camera update should not rebuild the roster and parse every timestamp.
    private func refreshMapPeople() {
        guard let team, !positions.isEmpty else { mapPeople = []; return }
        let roles = Dictionary(team.members.map { ($0.id, $0.role) }, uniquingKeysWith: { first, _ in first })
        let leader = team.members.first { $0.role == "leader" }?.name ?? ""
        mapPeople = positions.compactMap { point in
            guard let role = roles[point.author.id], let date = ChatDate.parse(point.sampledAt),
                  let expiry = ChatDate.parse(point.expiresAt) else { return nil }
            let membership = PersonTeam(planId: team.id, title: team.title, leaderName: leader,
                role: role, count: team.members.count, maxPeople: team.maxPeople, status: "member",
                memberId: point.author.id, roomId: team.roomId, routeTitle: team.routeTitle)
            return LivePerson(id: point.id, author: point.author, area: L10n.ui("我的队友"),
                              coordinate: .init(latitude: point.point.lat, longitude: point.point.lon),
                              sampledAt: date, expiresAt: expiry, sourceRoomID: team.roomId,
                              look: point.look, team: membership, teamOnly: true)
        }
    }
    private(set) var expiredMemberIDs = Set<String>()
    private(set) var starting = false
    private(set) var offline = false
    var notice: String?
    private var lease: ChatSession?
    var sharing: Bool { lease != nil }
    private var uploadedUntil: Date?
    private var lastAccepted: Date?
    private(set) var delayed = false
    var sessionID: UUID? { lease.flatMap { UUID(uuidString: $0.id) } }
    var positionStatus: String {
        if !sharing { return L10n.ui("已关闭") }
        if offline { return L10n.ui("网络中断，等待重连") }
        if delayed { return L10n.ui("位置更新延迟") }
        return mapLocationReady ? L10n.ui("共享中") : L10n.ui("等待定位")
    }
    var mapLocationReady: Bool {
        sharing && !delayed && (uploadedUntil ?? .distantPast) > Date().addingTimeInterval(offset)
    }

    @ObservationIgnored private weak var runtime: ChatRuntime?
    @ObservationIgnored private let locationService = LocationSharingService()
    @ObservationIgnored private var monitoring: Task<Void, Never>?
    @ObservationIgnored private var monitoringEnabled = false
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var binding = UUID()
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var routeWrite: UUID?
    @ObservationIgnored private var localRouteRevision: Int?

    @ObservationIgnored private var display = UUID()
    @ObservationIgnored private var shareID = UUID()
    @ObservationIgnored private var snapshotTask: Task<Void, Never>?
    @ObservationIgnored private var upload: Task<Void, Never>?
    @ObservationIgnored private var nextPoll = Date.distantPast
    @ObservationIgnored private var offset: TimeInterval = 0
    @ObservationIgnored private var remindedExpiry: String?
    @ObservationIgnored private var sequence = 0
    // Per-team correlation IDs keep a late completion from ending another recording.
    @ObservationIgnored private var activities: [String: (id: String, start: Task<Void, Never>)] = [:]
    @ObservationIgnored private var withdrawals: [String: Task<Void, Never>] = [:]

    enum RouteUpdate: Equatable {
        case recommended, replaced, cleared, external, externalClear
    }

    func localUpdate(since previous: PlanLiveSnapshot) -> RouteUpdate? {
        guard let team, team.id == previous.id, team.routeRevision > previous.routeRevision,
              localRouteRevision == team.routeRevision else { return nil }
        if team.routeVersionId == nil { return .cleared }
        return previous.routeVersionId == nil ? .recommended : .replaced
    }

    func externalUpdate(for value: PlanLiveSnapshot) -> RouteUpdate? {
        guard team?.id == value.id, team?.routeRevision == value.routeRevision,
              localRouteRevision != value.routeRevision else { return nil }
        return value.routeVersionId == nil ? .externalClear : .external
    }

    func bind(_ runtime: ChatRuntime, recording: Bool? = nil) {
        let mode = recording ?? self.recording
        guard self.runtime !== runtime || self.recording != mode else { return }
        close()
        if self.runtime?.recordingTeam === self { self.runtime?.recordingTeam = nil }
        self.recording = mode
        if mode { runtime.recordingTeam = self }
        self.runtime = runtime
    }

    private var api: ChatAPI {
        get throws {
            guard let runtime, runtime.destinationAPI.accountID != nil else { throw DestinationAPIError.signIn }
            return runtime.api
        }
    }

    func list() async throws {
        let token = binding
        let page: TrailTeamDirectory = try await request { try await api.get("plan-live/") }
        guard token == binding else { throw CancellationError() }
        items = page.items.filter { $0.lifecycle == "active" }
    }

    func fetch(planID: String) async throws -> PlanLiveSnapshot {
        let token = binding
        let value: PlanLiveSnapshot = try await request { try await api.get("plan-live/\(planID)/") }
        guard token == binding else { throw CancellationError() }
        guard value.id == planID, value.lifecycle == "active" else { throw TeamError(L10n.ui("本次组队已结束。")) }
        return value
    }

    func enter(_ info: PlanLiveSnapshot) {
        guard info.lifecycle == "active" else { return }
        if team?.id != info.id {
            setVisible(false)
            stopSharing()
            positions = []
            expiredMemberIDs = []
            localRouteRevision = nil
        }
        revision = UUID()
        routeWrite = nil
        team = info
        resumeActivity(info)
        offline = false
        setVisible(true)
    }

    private func resumeActivity(_ info: PlanLiveSnapshot) {
        guard recording, activities[info.id] == nil, let client = runtime?.api else { return }
        let id = UUID().uuidString.lowercased()
        let task = Task {
            await Self.reportActivity("resume_activity", client: client, plan: info.id, id: id)
        }
        activities[info.id] = (id, task)
    }

    /// Called only after the local track has been saved. Switching channels and pausing
    /// keep all memberships live. A request already in flight must finish before its end.
    func finishActivity() {
        guard let client = runtime?.api else { return }
        for (plan, activity) in activities {
            Task {
                await activity.start.value
                await Self.reportActivity("finish_activity", client: client, plan: plan, id: activity.id)
            }
        }
        activities.removeAll()
    }

    private static func reportActivity(_ action: String, client: ChatAPI, plan: String, id: String) async {
        let key = UUID().uuidString
        for delay in [0, 2, 8] {
            do {
                if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                try Task.checkCancellation()
                let result: PlanLiveSnapshot = try await client.post("plan-live/\(plan)/",
                    body: ["action": action, "activity_id": id], key: key)
                if result.lifecycle != "active" {
                    NotificationCenter.default.post(name: .createdTeamsChanged, object: nil)
                }
                return
            } catch is URLError where !Task.isCancelled {
                continue
            } catch {
                return
            }
        }
    }

    func accessRevoked(roomID: String) {
        if roomID == team?.roomId { invalidate() }
    }

    func startMonitoring() {
        monitoringEnabled = true
        if visible { setVisible(true) }
    }

    func setVisible(_ visible: Bool) {
        if visible && self.visible && monitoring != nil { return }
        self.visible = visible
        display = UUID()
        nextPoll = .distantPast
        if !visible {
            monitoring?.cancel()
            monitoring = nil
            locationService.stop()
            positions = []
            return
        }
        guard monitoringEnabled, recording, team != nil, runtime != nil else { return }
        updatePositionFeed()
        nextPoll = Date().addingTimeInterval(5)
        monitoring = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                self?.tick()
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    // The recording clock and an authorized GPS lease can outlive the UI.
    // Only the read-only subscription belongs to the socket lifecycle.
    func updatePositionFeed() {
        guard visible, monitoringEnabled, recording, let current = team, let runtime,
              !runtime.realtimeSuspended, !runtime.api.availability.localOnly else {
            locationService.stop()
            return
        }
        locationService.subscribe(api: runtime.api, roomID: current.roomId) { [weak self] page in
            self?.receivePositions(page)
        } revoked: { [weak self] in
            self?.positions = []
            self?.nextPoll = .distantPast
            self?.stopSharing()
        }
    }

    func receivePositions(_ page: ChatPositions) {
        guard visible, recording, let current = team, page.memberRevision >= current.memberRevision,
              let now = locationService.accept(page) else { return }
        guard page.memberRevision == current.memberRevision else {
            positions = []
            nextPoll = .distantPast
            return
        }
        offset = now.timeIntervalSinceNow
        let allowed = Set(current.members.map(\.id))
        let next = Self.fresh(page.items, at: now, excluding: current.myId)
            .filter { allowed.contains($0.author.id) }
        expiredMemberIDs.subtract(next.map(\.author.id))
        if positions != next { positions = next }
    }

    func close(onlyCurrent: Bool = false) {
        if onlyCurrent, let team {
            activities.removeValue(forKey: team.id)?.start.cancel()
        } else {
            activities.values.forEach { $0.start.cancel() }
            activities.removeAll()
        }
        stopSharing()
        binding = UUID()
        revision = UUID()
        routeWrite = nil
        localRouteRevision = nil
        snapshotTask?.cancel()
        snapshotTask = nil
        items = []
        team = nil
        setVisible(false)
        expiredMemberIDs = []
        offline = false
        offset = 0
        locationService.observe(nil)
        notice = nil
    }

    func setMapVisible(_ visible: Bool) async throws {
        guard let current = team, current.isLeader else { throw ChatFailure.stale }
        guard !visible || sharing else { throw TeamError(L10n.ui("请先开启队内位置共享。")) }
        guard !visible || mapLocationReady else { throw TeamError(L10n.ui("队内共享已开启，正在等待位置上传。")) }
        try await change(current, action: "map_visibility",
                         command: TrailTeamAction(action: "map_visibility", mapVisible: visible))
    }

    func joinFromMap(planID: String, action: String) async throws -> TrailTeamJoin {
        let token = binding
        let body = MapTeamJoinCommand(planId: planID, action: action)
        let result: TrailTeamJoin = try await request { try await api.post("plan-live/join/", body: body) }
        if action != "status" { PlazaCalendar.shared.invalidate() }
        guard token == binding else { throw CancellationError() }
        return result
    }

    func join(code: String, action: String) async throws -> TrailTeamJoin {
        try await join(["code": code, "action": action])
    }

    private func join(_ body: [String: String]) async throws -> TrailTeamJoin {
        let token = binding
        let value: TrailTeamJoin = try await request { try await api.post("plan-live/join/", body: body) }
        if body["action"] != "status" { PlazaCalendar.shared.invalidate() }
        guard token == binding else { throw CancellationError() }
        return value
    }

    /// Both publishing and adopting use the pinned version. The dashboard
    /// preview never authorizes a route, even when its polyline looks valid.
    func privateRoute(_ id: String, planID: String) async throws -> HikingPublishedRoute {
        try await api.teamRoute(id, planID: planID)
    }

    static func verifiedRoute(_ versionID: String,
                              api: DestinationAPI) async throws -> HikingPublishedRoute {
        guard UUID(uuidString: versionID) != nil else { throw ChatFailure.stale }
        let loaded = try await api.routeForFollowing(versionID: versionID)
        try Task.checkCancellation()
        try await validateRoute(loaded, versionID: versionID)
        try Task.checkCancellation()
        return loaded
    }

    @concurrent static func validateRoute(_ route: HikingPublishedRoute, versionID: String) async throws {
        guard let version = UUID(uuidString: versionID), version == UUID(uuidString: route.versionId),
              UUID(uuidString: route.id) != nil else {
            throw TrackStoreError(message: L10n.ui("线路版本已变更，请重新选择。"))
        }
        guard route.demo != true, ["complete", "partial"].contains(route.coverage) else {
            throw TrackStoreError(message: L10n.ui("请选择有轨迹覆盖信息的公开线路。"))
        }
        guard route.distanceM.isFinite, route.distanceM > 0, route.geometryObject == nil,
              route.geometry?.hasValidReferenceGeometry == true else {
            throw TrackStoreError(message: L10n.ui("未能确认完整轨迹，请重试或选择其他线路。"))
        }
    }

    func act(_ action: String, targetId: String? = nil, routeVersionId: String? = nil, privateRoute: TeamRouteUpload? = nil) async throws {
        guard let current = team else { throw ChatFailure.stale }
        if action == "publish" {
            guard let runtime, (routeVersionId != nil) != (privateRoute != nil), current.isLeader, !offline else { throw ChatFailure.stale }
            let token = binding
            if let routeVersionId { _ = try await Self.verifiedRoute(routeVersionId, api: runtime.destinationAPI) }
            guard binding == token, team?.id == current.id, team?.isLeader == true,
                  team?.memberRevision == current.memberRevision, team?.itineraryRevision == current.itineraryRevision,
                  team?.routeRevision == current.routeRevision else {
                throw TeamError(L10n.ui("队伍或线路已更新，请重新确认。"))
            }
        }
        if action == "adopt" {
            guard let routeVersionId, routeVersionId == current.routeVersionId else {
                throw TeamError(L10n.ui("所选线路已变更，请重新确认后跟随。"))
            }
        }
        let command = TrailTeamAction(action: action, targetId: targetId,
            routeVersionId: action == "publish" ? routeVersionId : nil,
            privateRoute: action == "publish" ? privateRoute : nil,
            routeRevision: ["adopt", "publish", "clear"].contains(action) ? current.routeRevision : nil,
            expectedMemberRevision: current.memberRevision, expectedItineraryRevision: current.itineraryRevision)
        try await change(current, action: action, command: command)
    }

    private func change<B: Encodable>(_ current: PlanLiveSnapshot, action: String, command: B) async throws {
        let key = UUID()
        let writesRoute = action == "publish" || action == "clear"
        if writesRoute { routeWrite = key }
        defer { if routeWrite == key { routeWrite = nil } }
        revision = key
        let updated: PlanLiveSnapshot = try await request(action: action) {
            try await api.post("plan-live/\(current.id)/", body: command)
        }
        if current.isLeader && (updated.lifecycle != "active" || ["end", "leave", "extend"].contains(action)) {
            NotificationCenter.default.post(name: .createdTeamsChanged, object: nil)
        } else if updated.memberRevision != current.memberRevision || updated.itineraryRevision != current.itineraryRevision {
            PlazaCalendar.shared.invalidate()
        }
        guard key == revision, team?.id == current.id else { throw ChatFailure.stale }
        revision = UUID()
        if ["leave", "end"].contains(action) || updated.lifecycle != "active" { close(onlyCurrent: true); return }
        guard updated.id == current.id, updated.roomId == current.roomId else { throw ChatFailure.stale }
        // SwiftUI can observe the change after the sheet has started dismissing.
        // Identify our write by its acknowledged revision, independent of view timing.
        if writesRoute, updated.routeRevision > current.routeRevision {
            localRouteRevision = updated.routeRevision
        }
        apply(updated)
        if let i = items.firstIndex(where: { $0.id == updated.id }), let team { items[i] = team }
        nextPoll = .distantPast
    }

    private func apply(_ info: PlanLiveSnapshot) {
        guard let old = team, old.id == info.id, old.roomId == info.roomId,
              info.routeRevision >= old.routeRevision, info.memberRevision >= old.memberRevision else { return }
        if old.isLeader != info.isLeader {
            NotificationCenter.default.post(name: .createdTeamsChanged, object: nil)
        }
        if old.memberRevision != info.memberRevision {
            uploadedUntil = nil
            positions = []
            expiredMemberIDs = []
            if sharing, let added = info.members.first(where: { m in !old.members.contains { $0.id == m.id } }) {
                notice = L10n.ui("{1} 已加入，可见队内共享。", "\(added.name)")
            }
        }
        let members = Set(info.members.map(\.id))
        if positions.contains(where: { !members.contains($0.author.id) }) {
            positions.removeAll { !members.contains($0.author.id) }
        }
        if old != info { team = info }
    }

    /// The non-recording roster only refreshes membership while its panel is open.
    func run() async {
        guard !recording else { return }
        while !Task.isCancelled {
            tick()
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
    }

    /// Expire stale points independently of hung network requests. No background GPS manager.
    private func tick() {
        guard let current = team else { return }
        let now = Date().addingTimeInterval(offset)
        if let end = try? ChatWire.date(current.expiresAt) {
            if end <= now {
                close(onlyCurrent: true)
                notice = L10n.ui("本次组队已结束，记录和跟线继续。")
                return
            }
            if visible, current.isLeader, remindedExpiry != current.expiresAt,
               end.timeIntervalSince(now) <= 1800 {
                remindedExpiry = current.expiresAt
                notice = L10n.ui("本次组队将在 30 分钟内结束，可在队伍详情延长。")
            }
        }
        if let lastAccepted, now.timeIntervalSince(lastAccepted) > 75, !delayed { delayed = true }
        if let uploadedUntil, uploadedUntil <= now { self.uploadedUntil = nil }
        // The recording clock ticks every second. Only reparse dates on a new
        // snapshot, not every time the recording view redraws.
        let expired = Set(mapPeople.lazy.filter {
            $0.expiresAt <= now || now.timeIntervalSince($0.sampledAt) >= 300
        }.map(\.id))
        if !expired.isEmpty {
            expiredMemberIDs.formUnion(positions.filter { expired.contains($0.id) }.map(\.author.id))
            positions.removeAll { expired.contains($0.id) }
        }
        if let lease, let end = try? ChatWire.date(lease.leaseUntil), end <= now {
            stopSharing()
            notice = L10n.ui("队内共享已到期。")
        }
        sendLocation()
        // A read started after the POST could otherwise deliver its result first.
        guard routeWrite == nil, snapshotTask == nil, Date() >= nextPoll else { return }
        nextPoll = Date().addingTimeInterval(recording ? 60 : 8)
        snapshotTask = Task { [weak self] in
            await self?.poll(current)
            self?.snapshotTask = nil
        }
    }

    static func fresh(_ rows: [ChatTeamPoint], at now: Date, excluding id: String) -> [ChatTeamPoint] {
        rows.filter {
            guard $0.author.id != id, (0...100).contains($0.accuracyM), $0.accuracyM > 0,
                  CLLocationCoordinate2DIsValid(.init(latitude: $0.point.lat, longitude: $0.point.lon)),
                  let sample = try? ChatWire.date($0.sampledAt), let expiry = try? ChatWire.date($0.expiresAt)
            else { return false }
            return expiry > now && (-10..<300).contains(now.timeIntervalSince(sample))
        }
    }

    private func poll(_ current: PlanLiveSnapshot) async {
        guard routeWrite == nil, team?.id == current.id else { return }
        let token = revision
        let screen = display
        do {
            let updated: PlanLiveSnapshot = try await api.get("plan-live/\(current.id)/")
            guard revision == token else { return }
            guard updated.lifecycle == "active" else { invalidate(); return }
            let membershipChanged = team?.memberRevision != updated.memberRevision
            apply(updated)
            offline = false
            guard recording, visible, screen == display, membershipChanged || locationService.needsSnapshot else { return }
            let page: ChatPositions = try await api.get("teams/\(updated.id)/positions/")
            guard revision == token, screen == display, visible else { return }
            receivePositions(page)
        } catch {
            guard revision == token, !Task.isCancelled else { return }
            switch error {
            case DestinationAPIError.http(_, "OUTSIDE_WINDOW"), DestinationAPIError.http(_, "SHARING_DISABLED"):
                positions = []
                stopSharing()
            case DestinationAPIError.http(_, "TEAM_ENDED"), DestinationAPIError.http(401, _), DestinationAPIError.http(403, _),
                 DestinationAPIError.http(404, _), DestinationAPIError.http(410, _), ChatFailure.disabled:
                invalidate()
            default: offline = true
            }
        }
    }

    private func invalidate() {
        if team?.isLeader == true {
            NotificationCenter.default.post(name: .createdTeamsChanged, object: nil)
        }
        close(onlyCurrent: true)
        notice = L10n.ui("队伍已结束或权限已变更。个人记录和跟线继续。")
    }

    func startSharing(takeover: Bool = false, waitForPreviousStop: Bool = false, defaultMapVisibility: Bool = false) async throws {
        guard recording else { throw TeamError(L10n.ui("请在徒步记录中开启队内共享。")) }
        guard !starting, !sharing, let current = team else { return }
        let client = try api
        let id = UUID()
        shareID = id
        starting = true
        defer { if id == shareID { starting = false } }
        // Automatic entry can overlap the previous team's asynchronous stop.
        if waitForPreviousStop {
            for pending in Array(withdrawals.values) { await pending.value }
            guard shareID == id, team?.id == current.id, !Task.isCancelled else {
                throw CancellationError()
            }
        }
        // Never create a second lease while a stop for this account is still outstanding.
        guard withdrawals.isEmpty else { throw TeamError(L10n.ui("正在停止上次共享，请稍后再试。")) }
        let body = ChatTeamStartBody(clientSessionId: id.uuidString.lowercased(), takeover: takeover,
            policyVersion: 1, mapVisible: defaultMapVisibility && current.isLeader ? true : nil,
            memberRevision: current.memberRevision, itineraryRevision: current.itineraryRevision)
        let lease: ChatSession = try await request {
            try await client.post("teams/\(current.id)/live/", body: body)
        }
        guard shareID == id, team?.id == current.id, !Task.isCancelled else {
            withdraw(client: client, teamID: current.id, lease: lease)
            throw CancellationError()
        }
        self.lease = lease
        if let recorder { recorder.broadcast.restoreTeamSharing(recorder) }
        if defaultMapVisibility && current.isLeader {
            team?.mapEnabled = true
        }
        sequence = 0
        locationService.beginUploads()
        sendLocation()
    }

    @ObservationIgnored weak var recorder: HikingRecordingSession?

    func stopSharing() {
        if let recorder { recorder.broadcast.stopTeam(recorder) }
        lastAccepted = nil
        delayed = false
        uploadedUntil = nil
        if sharing, team?.isLeader == true {
            team?.mapEnabled = false
            team?.mapVisible = false
        }
        shareID = UUID()
        starting = false
        upload?.cancel()
        upload = nil
        if let client = runtime?.api, let current = team, let lease {
            withdraw(client: client, teamID: current.id, lease: lease)
        }
        lease = nil
    }

    private func withdraw(client: ChatAPI, teamID: String, lease: ChatSession) {
        let path = "teams/\(teamID)/live/\(lease.id)/"
        withdrawals[path] = Task { [weak self] in
            defer { self?.withdrawals[path] = nil }
            let deadline = Date().addingTimeInterval(300)
            repeat {
                do {
                    let _: ChatAck = try await client.delete(path)
                    return
                } catch DestinationAPIError.http(404, _) { return }
                catch {
                    if self?.runtime?.api.availability === client.availability, self?.notice == nil {
                        self?.notice = L10n.ui("本机已停止共享，队友端旧位置最多保留 5 分钟。")
                    }
                }
                try? await Task.sleep(for: .seconds(5))
            } while Date() < deadline && !Task.isCancelled
        }
    }

    func updateLocation(_ location: CLLocation?) {
        locationService.observe(recording ? location : nil)
        sendLocation()
    }

    private func sendLocation() {
        guard let current = team, let lease, let client = runtime?.api, upload == nil else { return }
        #if DEBUG
        let walk = recorder?.debugPlayback
        if let walk, recorder?.canPlayTeamTrail == true,
           walk.progress == 1 || Date().timeIntervalSince(lastAccepted ?? .distantPast) >= 4 {
            locationService.beginUploads()
        }
        #endif
        guard let sample = locationService.takeSample(for: lease) else { return }
        let token = shareID
        sequence += 1
        var body = ChatTeamUpdateBody(generation: lease.generation, seq: String(sequence),
            sampledAt: sample.timestamp.ISO8601Format(), memberRevision: current.memberRevision,
            point: ChatPoint(lon: sample.coordinate.longitude, lat: sample.coordinate.latitude),
            accuracyM: sample.horizontalAccuracy)
        #if DEBUG
        if recorder?.canPlayTeamTrail == true { body.progress = walk?.progress }
        #endif
        upload = Task { [weak self] in
            guard let self, shareID == token, !Task.isCancelled else { return }
            defer { if token == shareID { upload = nil } }
            do {
                let result: ChatAccepted = try await client.put("teams/\(current.id)/live/\(lease.id)/", body: body)
                guard token == shareID else { return }
                self.lease?.leaseUntil = result.leaseUntil
                if result.accepted, team?.memberRevision == current.memberRevision {
                    lastAccepted = sample.timestamp
                    delayed = false
                    uploadedUntil = try? ChatWire.date(result.expiresAt)
                }
            } catch {
                guard token == shareID else { return }
                switch error {
                case DestinationAPIError.http(_, "MEMBERSHIP_CHANGED"):
                    nextPoll = .distantPast
                case DestinationAPIError.http(_, "STALE_SAMPLE"): break
                case DestinationAPIError.http(_, "SESSION_EXPIRED"):
                    // The server's short position lease can expire during loss of signal.
                    // Start without takeover so another device's sharing is respected.
                    self.lease = nil
                    uploadedUntil = nil
                    upload = nil
                    do { try await startSharing() }
                    catch is CancellationError {}
                    catch { notice = L10n.ui("队内共享未恢复。请检查网络后重新开启。") }
                case DestinationAPIError.http(400..<500, _), ChatFailure.disabled:
                    stopSharing()
                    notice = L10n.ui("共享已停止，请重新检查队伍和位置权限。")
                    nextPoll = .distantPast
                default: offline = true
                }
            }
        }
    }

    private func request<T>(action: String? = nil, _ block: () async throws -> T) async throws -> T {
        do { return try await block() }
        catch DestinationAPIError.http(let status, let code) {
            switch code {
            case "INVALID_ARGUMENT" where action == "map_visibility":
                throw TeamError(L10n.ui("当前服务无法处理地图展示设置，请确认服务端已更新。"))
            case "SHARING_DISABLED" where action == "map_visibility":
                uploadedUntil = nil
                throw TeamError(L10n.ui("队内共享的位置暂未同步，请等下一次定位更新后再试。"))
            case "INVALID_ARGUMENT": throw TeamError(L10n.ui("提交的信息无效，请检查后重试。"))
            case "POLICY_CHANGED": throw TeamError(L10n.ui("位置共享规则已更新，请更新应用。"))
            case "SESSION_CONFLICT": throw DestinationAPIError.http(status, code)
            case "CODE_EXPIRED": throw TeamError(L10n.ui("队伍码已失效，请向队长索取新码。"))
            case "TEAM_FULL": throw TeamError(L10n.ui("队伍已满，请联系队长。"))
            case "TEAM_ENDED", "TEAM_NOT_FOUND", "TEAM_ACCESS_REVOKED": throw TeamError(L10n.ui("队伍已结束或无法加入。"))
            case "CONTACT_UNAVAILABLE": throw TeamError(L10n.ui("当前无法加入此队伍。"))
            case "REQUEST_EXPIRED": throw TeamError(L10n.ui("申请已失效，请重新申请。"))
            case "TRANSFER_REQUIRED": throw TeamError(L10n.ui("请先转让队长或结束组队。"))
            case "TRANSFER_EXPIRED": throw TeamError(L10n.ui("转让已失效。"))
            case "TEAM_MEMBER_NOT_FOUND": throw TeamError(L10n.ui("对方已离开队伍。"))
            case "LEADER_REQUIRED": throw TeamError(L10n.ui("仅队长可以操作。"))
            case "ROUTE_CHANGED", "MEMBERSHIP_CHANGED":
                nextPoll = .distantPast
                throw TeamError(L10n.ui("队伍信息已更新，请刷新后重试。"))
            case "ROUTE_UNAVAILABLE": throw TeamError(L10n.ui("线路已更新或不再可用，请刷新后重新选择。"))
            case "INVALID_TEAM_TRACK", "INVALID_GEOMETRY": throw TeamError(L10n.ui("线路缺少有效轨迹，请选择其他线路。"))
            case "INVALID_TEAM_PHOTO", "IMAGES_DISABLED": throw TeamError(L10n.ui("照片暂不可用，请移除照片后重试。"))
            case "PAYLOAD_TOO_LARGE": throw TeamError(L10n.ui("线路文件过大，请减少轨迹点或照片。"))
            case "TEAM_ROUTES_DISABLED": throw TeamError(L10n.ui("队伍线路推荐暂未开放。"))
            case "OUTSIDE_WINDOW": throw TeamError(L10n.ui("当前不在队伍共享时间内。"))
            case "SHARING_DISABLED": throw TeamError(L10n.ui("请先开启队内共享，等定位更新后再试。"))
            case "RATE_LIMITED": throw TeamError(L10n.ui("操作频繁，请稍后再试。"))
            default: throw DestinationAPIError.http(status, code)
            }
        }
    }

    private struct TeamError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
