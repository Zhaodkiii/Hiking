import CoreLocation
import Observation

/// Recording-scoped team membership is independent of the currently displayed chat room.
@MainActor @Observable
final class TrailTeamSession {
    private(set) var team: TrailTeam?
    private(set) var items: [TrailTeam] = []
    private(set) var recording = true
    private(set) var mapPeople: [LivePerson] = []
    private(set) var positions: [ChatTeamPoint] = [] {
        didSet {
            mapPeople = positions.compactMap { point -> LivePerson? in
                guard let date = ChatDate.parse(point.sampledAt), let expiry = ChatDate.parse(point.expiresAt) else { return nil }
                return LivePerson(id: point.id, author: point.author, area: "队内 · 精度约 \(Int(point.accuracyM)) 米",
                                  coordinate: .init(latitude: point.point.lat, longitude: point.point.lon),
                                  avatarRevision: point.author.avatarRevision ?? point.author.avatarUrl ?? "",
                                  sampledAt: date, expiresAt: expiry)
            }
        }
    }
    private(set) var expiredMemberIDs = Set<String>()
    private(set) var starting = false
    private(set) var offline = false
    var notice: String?
    private var lease: ChatSession?
    var sharing: Bool { lease != nil }
    private var uploadedUntil: Date?
    var mapLocationReady: Bool {
        sharing && (uploadedUntil ?? .distantPast) > Date().addingTimeInterval(offset)
    }

    @ObservationIgnored private weak var runtime: ChatRuntime?
    @ObservationIgnored private let locationService = LocationSharingService()
    @ObservationIgnored private var monitoring: Task<Void, Never>?
    @ObservationIgnored private var monitoringEnabled = false
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var binding = UUID()
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var display = UUID()
    @ObservationIgnored private var shareID = UUID()
    @ObservationIgnored private var snapshotTask: Task<Void, Never>?
    @ObservationIgnored private var upload: Task<Void, Never>?
    @ObservationIgnored private var nextPoll = Date.distantPast
    @ObservationIgnored private var offset: TimeInterval = 0
    @ObservationIgnored private var remindedExpiry: String?
    @ObservationIgnored private var sequence = 0
    @ObservationIgnored private var createRetry: (body: TrailTeamForm, key: String)?
    // Per-team correlation IDs keep a late completion from ending another recording.
    @ObservationIgnored private var activities: [String: (id: String, start: Task<Void, Never>)] = [:]
    @ObservationIgnored private var withdrawals: [String: Task<Void, Never>] = [:]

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
        let page: TrailTeamDirectory = try await request { try await api.get("trail-teams/") }
        guard token == binding else { throw CancellationError() }
        items = page.items.filter { $0.lifecycle == "active" }
    }

    func fetch(planID: String) async throws -> TrailTeam {
        let token = binding
        let value: TrailTeam = try await request { try await api.get("trail-teams/\(planID)/") }
        guard token == binding else { throw CancellationError() }
        guard value.id == planID, value.lifecycle == "active" else { throw TeamError("本次组队已结束。") }
        return value
    }

    func enter(_ info: TrailTeam) {
        guard info.lifecycle == "active" else { return }
        if team?.id != info.id {
            setVisible(false)
            stopSharing()
            positions = []
            expiredMemberIDs = []
        }
        revision = UUID()
        team = info
        resumeActivity(info)
        offline = false
        setVisible(true)
    }

    private func resumeActivity(_ info: TrailTeam) {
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
                let _: TrailTeam = try await client.post("trail-teams/\(plan)/",
                    body: ["action": action, "activity_id": id], key: key)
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
        guard monitoringEnabled, recording, let current = team, let runtime else { return }
        locationService.subscribe(api: runtime.api, roomID: current.roomId) { [weak self] page in
            self?.receivePositions(page)
        } revoked: { [weak self] in
            self?.positions = []
            self?.nextPoll = .distantPast
            self?.stopSharing()
        }
        nextPoll = Date().addingTimeInterval(5)
        monitoring = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                self?.tick()
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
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
        clearNearby()
        binding = UUID()
        revision = UUID()
        snapshotTask?.cancel()
        snapshotTask = nil
        items = []
        team = nil
        setVisible(false)
        expiredMemberIDs = []
        offline = false
        offset = 0
        locationService.observe(nil)
        createRetry = nil
        notice = nil
    }

    private func checkForm(_ form: TrailTeamForm) throws {
        guard (2...1000).contains(form.maxPeople) else { throw TeamError("队伍人数上限应为 2 至 1000 人。") }
        if form.recruiting && (form.destinationId?.isEmpty != false || form.day?.isEmpty != false) {
            throw TeamError("公开招募需要选择地点和日期。")
        }
    }

    func create(title: String? = nil, destinationId: String? = nil, day: String? = nil,
                departure: String? = nil, meeting: String? = nil, recruiting: Bool = false,
                maxPeople: Int = 20, routeVersionId: String? = nil) async throws -> TrailTeam {
        let token = binding
        let body = TrailTeamForm(editing: false, title: title, destinationId: destinationId, day: day,
                                 departure: departure, meeting: meeting, recruiting: recruiting,
                                 maxPeople: maxPeople, routeVersionId: routeVersionId)
        try checkForm(body)
        let key = createRetry.flatMap { $0.body == body ? $0.key : nil } ?? UUID().uuidString
        createRetry = (body, key)
        let value: TrailTeam = try await request { try await api.post("trail-teams/", body: body, key: key) }
        guard token == binding else { throw CancellationError() }
        if createRetry?.key == key { createRetry = nil }
        return value
    }

    func edit(title: String, destinationId: String?, day: String?, departure: String?,
              meeting: String?, recruiting: Bool, maxPeople: Int) async throws {
        guard let current = team, current.isLeader else { throw TeamError("仅队长可以编辑。") }
        let form = TrailTeamForm(editing: true, title: title, destinationId: destinationId, day: day,
                                 departure: departure, meeting: meeting, recruiting: recruiting,
                                 maxPeople: maxPeople, routeVersionId: nil,
                                 expectedMemberRevision: current.memberRevision,
                                 expectedItineraryRevision: current.itineraryRevision)
        try checkForm(form)
        guard maxPeople >= current.members.count else { throw TeamError("人数上限不能少于当前成员数。") }
        try await change(current, action: "edit", command: form)
    }

    private(set) var nearby: [NearbyTeam] = []
    private var discoveryMessage: String? = "正在查找附近队伍"
    private var searchScope = "附近"
    var nearbyStatus: String {
        if let discoveryMessage { return discoveryMessage }
        return nearby.isEmpty ? "\(searchScope)暂无可加入的队伍" : "\(searchScope) · \(nearby.count) 支队伍"
    }
    @ObservationIgnored private var lastSearch: CLLocation?
    @ObservationIgnored private var nextNearby = Date.distantPast
    @ObservationIgnored private var discoveryKey = UUID()

    func clearNearby() {
        discoveryKey = UUID()
        nextNearby = .distantPast
        lastSearch = nil
        discoveryMessage = "正在查找附近队伍"
        if !nearby.isEmpty { nearby = [] }
    }

    func updateNearby(_ location: CLLocation?, mapCenter: CLLocationCoordinate2D?) async {
        let now = Date()
        let point: CLLocationCoordinate2D
        let source: String
        if let location, CLLocationCoordinate2DIsValid(location.coordinate),
           (0...100).contains(location.horizontalAccuracy), (-2...30).contains(now.timeIntervalSince(location.timestamp)) {
            point = location.coordinate
            source = "附近"
        } else if let mapCenter, CLLocationCoordinate2DIsValid(mapCenter) {
            point = mapCenter
            source = "地图中心附近"
        } else {
            clearNearby()
            discoveryMessage = "等待定位或放大地图"
            return
        }
        guard recording else { clearNearby(); return }
        let center = CLLocation(latitude: point.latitude, longitude: point.longitude)
        if let lastSearch, center.distance(from: lastSearch) > 1500 { nextNearby = .distantPast }
        if nearby.contains(where: { !$0.valid(at: now) }) { nearby.removeAll { !$0.valid(at: now) } }
        guard now >= nextNearby else { return }
        nextNearby = now.addingTimeInterval(12)
        let key = UUID()
        discoveryKey = key
        // Public discovery only needs a coarse search centre. Never put the raw fix in a URL.
        func coarse(_ value: Double) -> String { String((value * 100).rounded() / 100) }
        lastSearch = center
        do {
            let page: NearbyTeamPage = try await api.get("trail-teams/nearby/",
                query: ["lat": coarse(point.latitude), "lon": coarse(point.longitude)])
            guard key == discoveryKey, !Task.isCancelled else { return }
            let fresh = page.items.filter { $0.id != team?.id && $0.valid(at: Date()) }
            searchScope = source
            discoveryMessage = nil
            if nearby != fresh { nearby = fresh }
        } catch {
            if key == discoveryKey && !Task.isCancelled {
                discoveryMessage = "附近队伍加载失败，正在重试"
                nearby = []
            }
        }
    }

    func setMapVisible(_ visible: Bool) async throws {
        guard let current = team, current.isLeader else { throw ChatFailure.stale }
        guard !visible || sharing else { throw TeamError("请先开启队内位置共享。") }
        guard !visible || mapLocationReady else { throw TeamError("队内共享已开启，正在等待位置上传。") }
        try await change(current, action: "map_visibility",
                         command: TrailTeamAction(action: "map_visibility", mapVisible: visible))
    }

    func joinFromMap(planID: String, action: String) async throws -> TrailTeamJoin {
        let token = binding
        let body = MapTeamJoinCommand(planId: planID, action: action)
        let result: TrailTeamJoin = try await request { try await api.post("trail-teams/join/", body: body) }
        guard token == binding else { throw CancellationError() }
        if let i = nearby.firstIndex(where: { $0.id == planID }) {
            discoveryKey = UUID()
            if result.status == "member" { nearby.remove(at: i) }
            else { nearby[i].pending = result.status == "pending" }
        }
        return result
    }

    func join(planID: String, action: String) async throws -> TrailTeamJoin {
        try await join(["plan_id": planID, "action": action])
    }

    func join(code: String, action: String) async throws -> TrailTeamJoin {
        try await join(["code": code, "action": action])
    }

    private func join(_ body: [String: String]) async throws -> TrailTeamJoin {
        let token = binding
        let value: TrailTeamJoin = try await request { try await api.post("trail-teams/join/", body: body) }
        guard token == binding else { throw CancellationError() }
        return value
    }

    func act(_ action: String, targetId: String? = nil, routeVersionId: String? = nil,
             title: String? = nil) async throws {
        guard let current = team else { throw ChatFailure.stale }
        if action == "adopt", let routeVersionId, routeVersionId != current.routeVersionId {
            throw TeamError("队伍线路已更新，请查看最新版。")
        }
        let command = TrailTeamAction(action: action, targetId: targetId,
            routeVersionId: action == "publish" ? routeVersionId : nil,
            routeRevision: ["adopt", "publish", "clear"].contains(action) ? current.routeRevision : nil, title: title,
            expectedMemberRevision: current.memberRevision, expectedItineraryRevision: current.itineraryRevision)
        try await change(current, action: action, command: command)
    }

    private func change<B: Encodable>(_ current: TrailTeam, action: String, command: B) async throws {
        let key = UUID()
        revision = key
        let updated: TrailTeam = try await request(action: action) {
            try await api.post("trail-teams/\(current.id)/", body: command)
        }
        guard key == revision, team?.id == current.id else { throw ChatFailure.stale }
        revision = UUID()
        if ["leave", "end"].contains(action) || updated.lifecycle != "active" { close(onlyCurrent: true); return }
        guard updated.id == current.id, updated.roomId == current.roomId else { throw ChatFailure.stale }
        apply(updated)
        if let i = items.firstIndex(where: { $0.id == updated.id }), let team { items[i] = team }
        nextPoll = .distantPast
    }

    private func apply(_ info: TrailTeam) {
        guard let old = team, old.id == info.id, old.roomId == info.roomId,
              info.routeRevision >= old.routeRevision, info.memberRevision >= old.memberRevision else { return }
        if old.memberRevision != info.memberRevision {
            uploadedUntil = nil
            positions = []
            expiredMemberIDs = []
            if sharing, let added = info.members.first(where: { m in !old.members.contains { $0.id == m.id } }) {
                notice = "\(added.name) 已加入，可见队内共享。"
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
                notice = "本次组队已结束，记录和跟线继续。"
                return
            }
            if visible, current.isLeader, remindedExpiry != current.expiresAt,
               end.timeIntervalSince(now) <= 1800 {
                remindedExpiry = current.expiresAt
                notice = "本次组队将在 30 分钟内结束，可在队伍详情延长。"
            }
        }
        if let uploadedUntil, uploadedUntil <= now { self.uploadedUntil = nil }
        // The recording clock ticks every second. Only reparse dates on a new
        // snapshot, not every time the recording view redraws.
        let expired = Set(mapPeople.lazy.filter {
            $0.expiresAt <= now || now.timeIntervalSince($0.sampledAt) >= 120
        }.map(\.id))
        if !expired.isEmpty {
            expiredMemberIDs.formUnion(positions.filter { expired.contains($0.id) }.map(\.author.id))
            positions.removeAll { expired.contains($0.id) }
        }
        if let lease, let end = try? ChatWire.date(lease.leaseUntil), end <= now {
            stopSharing()
            notice = "队内共享已到期。"
        }
        sendLocation()
        guard snapshotTask == nil, Date() >= nextPoll else { return }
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
            return expiry > now && (-10..<120).contains(now.timeIntervalSince(sample))
        }
    }

    private func poll(_ current: TrailTeam) async {
        let token = revision
        let screen = display
        do {
            let updated: TrailTeam = try await api.get("trail-teams/\(current.id)/")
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
        close(onlyCurrent: true)
        notice = "队伍已结束或权限已变更。个人记录和跟线继续。"
    }

    func startSharing(takeover: Bool = false) async throws {
        guard recording else { throw TeamError("请在徒步记录中开启队内共享。") }
        guard !starting, !sharing, let current = team else { return }
        let client = try api
        let id = UUID()
        shareID = id
        starting = true
        defer { if id == shareID { starting = false } }
        // Never create a second lease while a stop for this account is still outstanding.
        guard withdrawals.isEmpty else { throw TeamError("正在停止上次共享，请稍后再试。") }
        let body = ChatTeamStartBody(clientSessionId: id.uuidString.lowercased(), takeover: takeover,
            policyVersion: 1, memberRevision: current.memberRevision, itineraryRevision: current.itineraryRevision)
        let lease: ChatSession = try await request {
            try await client.post("teams/\(current.id)/live/", body: body)
        }
        guard shareID == id, team?.id == current.id, !Task.isCancelled else {
            withdraw(client: client, teamID: current.id, lease: lease)
            throw CancellationError()
        }
        self.lease = lease
        sequence = 0
        locationService.beginUploads()
        sendLocation()
    }

    func stopSharing() {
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
            let deadline = Date().addingTimeInterval(120)
            repeat {
                do {
                    let _: ChatAck = try await client.delete(path)
                    return
                } catch DestinationAPIError.http(404, _) { return }
                catch {
                    if self?.runtime?.api.availability === client.availability, self?.notice == nil {
                        self?.notice = "本机已停止共享，队友端旧位置最多保留 2 分钟。"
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
        guard let current = team, let lease, let client = runtime?.api, upload == nil,
              let sample = locationService.takeSample(for: lease) else { return }
        let token = shareID
        sequence += 1
        let body = ChatTeamUpdateBody(generation: lease.generation, seq: String(sequence),
            sampledAt: sample.timestamp.ISO8601Format(), memberRevision: current.memberRevision,
            point: ChatPoint(lon: sample.coordinate.longitude, lat: sample.coordinate.latitude),
            accuracyM: sample.horizontalAccuracy)
        upload = Task { [weak self] in
            guard let self, shareID == token, !Task.isCancelled else { return }
            defer { if token == shareID { upload = nil } }
            do {
                let result: ChatAccepted = try await client.put("teams/\(current.id)/live/\(lease.id)/", body: body)
                guard token == shareID else { return }
                self.lease?.leaseUntil = result.leaseUntil
                if result.accepted, team?.memberRevision == current.memberRevision {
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
                    catch { notice = "队内共享未恢复。请检查网络后重新开启。" }
                case DestinationAPIError.http(400..<500, _), ChatFailure.disabled:
                    stopSharing()
                    notice = "共享已停止，请重新检查队伍和位置权限。"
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
                throw TeamError("当前服务无法处理地图展示设置，请确认服务端已更新。")
            case "SHARING_DISABLED" where action == "map_visibility":
                uploadedUntil = nil
                throw TeamError("队内共享的位置暂未同步，请等下一次定位更新后再试。")
            case "INVALID_ARGUMENT": throw TeamError("提交的信息无效，请检查后重试。")
            case "POLICY_CHANGED": throw TeamError("位置共享规则已更新，请更新应用。")
            case "SESSION_CONFLICT": throw DestinationAPIError.http(status, code)
            case "CODE_EXPIRED": throw TeamError("队伍码已失效，请向队长索取新码。")
            case "TEAM_FULL": throw TeamError("队伍已满，请联系队长。")
            case "TEAM_ENDED", "TEAM_NOT_FOUND", "TEAM_ACCESS_REVOKED": throw TeamError("队伍已结束或无法加入。")
            case "CONTACT_UNAVAILABLE": throw TeamError("当前无法加入此队伍。")
            case "REQUEST_EXPIRED": throw TeamError("申请已失效，请重新申请。")
            case "TRANSFER_REQUIRED": throw TeamError("请先转让队长或结束组队。")
            case "TRANSFER_EXPIRED": throw TeamError("转让已失效。")
            case "TEAM_MEMBER_NOT_FOUND": throw TeamError("对方已离开队伍。")
            case "LEADER_REQUIRED": throw TeamError("仅队长可以操作。")
            case "ROUTE_CHANGED", "MEMBERSHIP_CHANGED":
                nextPoll = .distantPast
                throw TeamError("队伍信息已更新，请刷新后重试。")
            case "ROUTE_UNAVAILABLE": throw TeamError("线路未公开、已更新或缺少有效轨迹，请重新选择已发布的线路。")
            case "OUTSIDE_WINDOW": throw TeamError("当前不在队伍共享时间内。")
            case "SHARING_DISABLED": throw TeamError("请先开启队内共享，等定位更新后再试。")
            case "RATE_LIMITED": throw TeamError("操作频繁，请稍后再试。")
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
