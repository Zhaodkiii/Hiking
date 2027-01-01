import CoreLocation
import Foundation
import Observation

/// Recording-scoped interaction and the last selected channel. ChatRuntime
/// owns the current chat room and drafts, independently of the GPS track.
@MainActor @Observable
final class RecordingLiveSession {
    let session = ConversationSession()
    let team = TrailTeamSession()
    func checkTeamSwitch() -> Bool {
        if hasUnsentPhoto {
            notice = L10n.ui("请先处理当前照片，再从队伍列表进入。")
            return false
        }
        return true
    }
    private(set) var sheetPresentation: RecordingSheetPresentation?
    var sheet: RecordingSheet? { sheetPresentation?.sheet }
    var teamSheetPresented: Bool {
        if case .team? = sheet { return true }
        return false
    }
    var pendingInvite: String?
    var previewInvite: String?
    var canPreviewInvite: Bool {
        pendingInvite != nil && !presenting && !entering && !inputOpen && pendingChannel == nil
    }
    // A retained lastPlace can belong to a previous map channel.
    var inPlace: Bool { joined && !teamChannel }

    func openPlaceSheet() {
        guard !entering else { return }
        present(.place)
    }

    var mapKeyboardVisible = false
    var inputOpen = false {
        didSet { if !inputOpen { mapKeyboardVisible = false } }
    }
    var expandedComments = true
    var focusedMember: HikingMapSearchTarget?
    var lastPlace: ChatDiscovery?
    var teamChannel = false
    var explicitlyOff = false
    var routeNotice = false
    var pendingChannel: Channel?
    enum Channel { case team, join }
    private var hiddenComments = Set<String>()
    private var replies: [String: ChatMessage] = [:]
    var activeTeam: Bool { teamChannel && joined }
    var teamOnMap: Bool { activeTeam && room != nil && roomID == team.team?.roomId }
    var hasUpdate: Bool { team.team?.route != nil && routeNotice }
    var locationLabel: String? {
        guard team.sharing else { return nil }
        if sharing.request != nil { return L10n.ui("两处共享 · 停止队内共享") }
        return activeTeam ? nil : L10n.ui("停止队内共享")
    }

    func present(_ sheet: RecordingSheet) {
        guard sheetPresentation == nil else { return }
        sheetPresentation = RecordingSheetPresentation(sheet: sheet)
    }

    func attachSheet(to host: RecordingSheetPresentation.Host) {
        guard let presentation = sheetPresentation, presentation.host == nil else { return }
        sheetPresentation?.host = host
    }

    func dismissSheet() {
        if sheetPresentation?.host == nil {
            resetSheetPresentation()
        } else {
            // SwiftUI clears the binding before calling onDismiss.
            sheetPresentation?.isDismissing = true
        }
    }

    func sheetDidDismiss(from host: RecordingSheetPresentation.Host) -> RecordingSheet? {
        guard let presentation = sheetPresentation, presentation.host == host else { return nil }
        resetSheetPresentation()
        return presentation.sheet
    }

    func dismissTeamSheet() {
        if teamSheetPresented { dismissSheet() }
    }

    func resetSheetPresentation() {
        if teamSheetPresented { previewInvite = nil }
        sheetPresentation = nil
    }

    func followTeamRoute(_ id: String, recording: HikingRecordingSession, api: DestinationAPI) async throws {
        guard recording.canResume, let current = team.team, current.routeVersionId == id else {
            throw ChatFailure.stale
        }
        let route: HikingPublishedRoute
        if current.teamOnly == true {
            route = try await team.privateRoute(id, planID: current.id)
        } else {
            route = try await TrailTeamSession.verifiedRoute(id, api: api)
        }
        // Recheck after the download. Never overwrite a newer recommendation
        // or the user's previous reference with a late result.
        guard recording.canResume, team.team?.id == current.id,
              team.team?.routeRevision == current.routeRevision, team.team?.routeVersionId == id,
              current.routeId == nil || current.routeId?.lowercased() == route.id.lowercased(),
              recording.selectPublishedReference(route) else {
            throw TrackStoreError(message: L10n.ui("线路已变更或数据不完整，原跟线已保留。"))
        }
        routeNotice = false
        do { try await team.act("adopt", routeVersionId: id) }
        catch { notice = L10n.ui("已跟线，本次选择暂未同步到队伍。") }
    }

    func focus(_ id: String) {
        guard let point = team.positions.first(where: { $0.author.id == id }) else { return }
        focusedMember = .init(name: point.author.name,
                              coordinate: .init(latitude: point.point.lat, longitude: point.point.lon))
    }

    private var skippedPlace = false
    private var automaticTeamRoom: String?

    var canAutoEnter: Bool {
        guard !explicitlyOff, !entering, !presenting, !inputOpen, !composing,
              !hasUnsentPhoto, pendingChannel == nil, pendingInvite == nil,
              !session.viewingImage, !skippedPlace else { return false }
        return !joined || (activeTeam && roomID == automaticTeamRoom && room != nil)
    }

    enum EntryChannel: Codable {
        case place(ChatDiscovery)
        case team(String)
        case off
    }

    // Transfer the explicit channel only after GPS recording starts. Never transfer a lease.
    struct MapEntry: Codable {
        let account: Int64
        let channel: EntryChannel
        let comments: Bool
        var associatedTeamID: String? = nil
    }
    var mapEntry: MapEntry?
    @ObservationIgnored private var channelMemoryKey: String?

    func bindChannelMemory(recording: HikingRecordingSession, account: Int64) {
        guard let activity = recording.liveRecordID else { return }
        channelMemoryKey = "hiking.recording.channel.\(account).\(activity)"
    }

    private func rememberChannel() {
        guard let key = channelMemoryKey, let account = runtime?.destinationAPI.accountID,
              let room else { return }
        let channel: EntryChannel
        if activeTeam, let id = team.team?.id {
            channel = .team(id)
        } else if inPlace, let place = lastPlace, place.id == room.id {
            channel = .place(place)
        } else {
            return
        }
        let entry = MapEntry(account: account, channel: channel, comments: commentsEnabled,
                             associatedTeamID: inPlace ? team.team?.id : nil)
        if let data = try? JSONEncoder().encode(entry) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private func rememberInteractionOff() {
        guard let key = channelMemoryKey, let account = runtime?.destinationAPI.accountID,
              let data = try? JSONEncoder().encode(MapEntry(account: account, channel: .off, comments: false)) else {
            forgetChannel()
            return
        }
        UserDefaults.standard.set(data, forKey: key)
    }

    private func forgetChannel() {
        if let key = channelMemoryKey { UserDefaults.standard.removeObject(forKey: key) }
    }

    private var rememberedChannel: MapEntry? {
        guard let key = channelMemoryKey, let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(MapEntry.self, from: data)
    }

    var takeoverTeam: String?

    func shareTeamID(_ recording: HikingRecordingSession) -> String? {
        guard !recording.usingTestTrack, joined, !explicitlyOff, recording.phase == .recording,
              recording.mapAuthorization == .authorizedAlways else { return nil }
        return team.team?.id
    }

    func startTeamSharing(_ id: String, recording: HikingRecordingSession,
                          runtime: ChatRuntime, takeover: Bool = false) async {
        var delay = 2
        while !Task.isCancelled, shareTeamID(recording) == id, !team.sharing,
              self.runtime === runtime {
            if takeover {
                guard !runtime.offline, runtime.destinationAPI.cloudAllowed() else {
                    team.notice = RecordingDiscoveryIssue.offline.message
                    return
                }
            } else if !(await runtime.waitForRecordingCloud()) { return }
            guard shareTeamID(recording) == id, self.runtime === runtime else { return }
            do {
                team.updateLocation(recording.location)
                try await team.startSharing(takeover: takeover, waitForPreviousStop: true, defaultMapVisibility: true)
                return
            } catch DestinationAPIError.http(409, "SESSION_CONFLICT") {
                if !Task.isCancelled, shareTeamID(recording) == id, !team.sharing { takeoverTeam = id }
                return
            } catch {
                guard !Task.isCancelled, shareTeamID(recording) == id,
                      !(error is CancellationError) else { return }
                // Never replay a takeover against a possibly different device after a network failure.
                if takeover || !Self.transient(error) {
                    team.notice = RecordingDiscoveryIssue.classify(error, cloudBlocked: !runtime.destinationAPI.cloudAllowed()).message
                    return
                }
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                delay = min(delay * 2, 30)
            }
        }
    }

    private static func transient(_ error: Error) -> Bool {
        if case DestinationAPIError.http(500...599, _) = error { return true }
        guard let url = error as? URLError else { return false }
        return [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost,
                .cannotConnectToHost, .dnsLookupFailed].contains(url.code)
    }

    func autoEnter(recording: HikingRecordingSession, runtime: ChatRuntime) async {
        let api = runtime.destinationAPI
        guard !recording.usingTestTrack, let account = api.accountID else { return }
        team.bind(runtime)
        bindChannelMemory(recording: recording, account: account)
        while let entry = mapEntry ?? rememberedChannel, canAutoEnter, !joined,
              recording.canResume, !Task.isCancelled, runtime.destinationAPI.accountID == account {
            guard entry.account == account else { mapEntry = nil; break }
            if case .off = entry.channel {
                mapEntry = nil
                explicitlyOff = true
                return
            }
            guard await runtime.waitForRecordingCloud(), canAutoEnter, !joined, recording.canResume else { return }
            let explicit = mapEntry != nil
            mapEntry = nil
            do {
                switch entry.channel {
                case .off: return
                case .place(let place):
                    if let id = entry.associatedTeamID, team.team?.id != id {
                        try await team.list()
                        if let current = team.items.first(where: { $0.id == id }) {
                            team.enter(current)
                        }
                    }
                    try await enter(place, runtime: runtime)
                case .team(let id):
                    if !explicit {
                        try await team.list()
                        guard team.items.contains(where: { $0.id == id }) else {
                            forgetChannel()
                            break
                        }
                    }
                    try await enterTeam(id, runtime: runtime)
                }
                guard joined else { break }
                commentsEnabled = entry.comments
                rememberChannel()
                return
            } catch {
                if Task.isCancelled { return }
                if case DestinationAPIError.http(let status, _) = error, [403, 404, 410].contains(status) {
                    forgetChannel()
                    break
                }
                if !Self.transient(error) {
                    notice = RecordingDiscoveryIssue.classify(error, cloudBlocked: !api.cloudAllowed()).message
                    return
                }
                if explicit && mapEntry == nil { mapEntry = entry }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
        var nextTeamCheck = Date.distantPast
        var nextDiscovery = Date.distantPast
        func ready() -> Bool {
            !Task.isCancelled && !recording.usingTestTrack && recording.phase == .recording && api.accountID == runtime.destinationAPI.accountID &&
                canAutoEnter && runtime.activeRoom?.id == roomID
        }
        while !Task.isCancelled, recording.phase == .recording, runtime.destinationAPI.accountID == account {
            guard await runtime.waitForRecordingCloud() else { return }
            if ready(), !joined, Date() >= nextTeamCheck {
                let key = generation
                do {
                    if team.team == nil { try await team.list() }
                    guard ready(), !joined, generation == key else { continue }
                    let preferred = team.items.first { $0.id == recording.chatPlanID }
                    if let current = team.team ?? preferred ?? team.items.first {
                        try await enterTeam(current.id, runtime: runtime)
                        automaticTeamRoom = roomID
                    }
                    nextTeamCheck = .distantFuture
                } catch {
                    nextTeamCheck = Date().addingTimeInterval(30)
                }
            }
            if ready(), Date() >= nextDiscovery,
               let fix = recording.reliableRecordingFix(at: .now),
               let near = ChatDiscovery.nearbyQuery(fix) {
                nextDiscovery = Date().addingTimeInterval(20)
                let key = generation
                do {
                    let page = try await api.discoverRooms(["near": near], automatic: true)
                    if ready(), key == generation, let place = page.insidePlace,
                       let latest = recording.reliableRecordingFix(at: .now), latest.distance(from: fix) < 30 {
                        try await enter(place, runtime: runtime)
                        return
                    }
                } catch {
                    // Retry without interrupting track recording.
                }
            }
            if (joined && !activeTeam) || explicitlyOff || skippedPlace { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
    }

    func select(_ channel: Channel, runtime: ChatRuntime) {
        guard !entering else { return }
        guard runtime.destinationAPI.accountID != nil else { notice = L10n.ui("请先登录再加入互动。记录和跟线可继续使用。"); return }
        if hasUnsentPhoto { pendingChannel = channel; return }
        if case .team = channel, teamOnMap {
            present(.team(.details))
        } else {
            present(.team(.join))
        }
    }

    func enterTeam(_ id: String, runtime: ChatRuntime) async throws {
        guard !entering, runtime.destinationAPI.accountID != nil else { throw DestinationAPIError.signIn }
        team.bind(runtime)
        let previous = generation
        entering = true
        let info: PlanLiveSnapshot
        do { info = try await team.fetch(planID: id) }
        catch { if previous == generation { entering = false }; throw error }
        guard previous == generation else { throw CancellationError() }
        entering = false
        try Task.checkCancellation()
        if runtime.disabled { await runtime.retryService() }
        guard previous == generation else { throw CancellationError() }
        let prior = room
        clearRoom()
        let key = generation
        self.runtime = runtime
        entering = true
        defer { if key == generation { entering = false } }
        do {
            try await runtime.open(roomID: info.roomId)
            guard key == generation, !Task.isCancelled else { throw CancellationError() }
            guard let chat = runtime.activeRoom, chat.id == info.roomId, chat.type == "team",
                  chat.team?.planId == info.id else { throw ChatFailure.protocolMismatch }
            team.enter(info)
            team.setVisible(true)
            teamChannel = true
            activate(chat)
        } catch {
            if key == generation, runtime.activeRoom?.id == info.roomId { runtime.close() }
            await restore(prior, runtime: runtime, key: key)
            throw error
        }
    }

    // A failed switch must never send drafts into the requested room. Fetch
    // permissions again before restoring the previous conversation.
    private func restore(_ prior: ChatRoom?, runtime: ChatRuntime, key: UUID) async {
        guard let prior, generation == key, !Task.isCancelled, runtime.activeRoom == nil else { return }
        if prior.type == "team", team.team?.roomId != prior.id { return }
        do {
            try await runtime.open(roomID: prior.id)
            guard generation == key, let current = runtime.activeRoom, current.id == prior.id,
                  current.type == prior.type else { return }
            teamChannel = current.type == "team"
            team.setVisible(team.team != nil)
            activate(current)
        } catch {
            if generation == key { team.setVisible(team.team != nil) }
        }
    }

    private func activate(_ opened: ChatRoom) {
        title = opened.title
        roomID = opened.id
        skippedPlace = false
        explicitlyOff = false
        commentsEnabled = !hiddenComments.contains(opened.id)
        session.draftReply = replies[opened.id]
        rememberChannel()
    }

    func disableInteraction() {
        rememberInteractionOff()
        explicitlyOff = true
        closeMapInteraction()
    }

    func closeMapInteraction() {
        discoveryFix = nil
        clearNearbyPeople()
        mapEntry = nil
        discardPhoto()
        team.stopSharing()
        team.setVisible(false)
        dismissTeamSheet()
        previewInvite = nil
        pendingInvite = nil
        if case .place? = sheet { dismissSheet() }
        pendingChannel = nil
        clearRoom()
    }

    func removeTeamChannel() {
        routeNotice = false
        if activeTeam { forgetChannel(); discardPhoto(); clearRoom() }
        else if inPlace { rememberChannel() }
    }

    func endSession() {
        forgetChannel()
        takeoverTeam = nil
        channelMemoryKey = nil
        skippedPlace = false
        closeMapInteraction()
        pendingInvite = nil
        previewInvite = nil
        team.close()
        replies.removeAll()
        hiddenComments.removeAll()
        lastPlace = nil
        explicitlyOff = false
        routeNotice = false
        runtime = nil
    }

    let selection = LiveAvatarLayer()
    private(set) var roomID: String?
    private(set) var title = ""
    private(set) var entering = false
    private(set) var connectionDelayed = false
    private var peers: [LivePerson] = []
    private var now = Date()
    private var generation = UUID()
    @ObservationIgnored private weak var runtime: ChatRuntime?
    @ObservationIgnored private var offset: TimeInterval = 0
    private(set) var openingChat = false
    var showingChat = false

    func startMapInput(in roomID: String) {
        guard room?.id == roomID, !openingChat, !showingChat, !session.viewingImage else { return }
        if room?.chatAllowsSend == true { inputOpen = true }
        else { openMapChat() }
    }

    func openMapChat() {
        guard room != nil, !openingChat, !showingChat, !chatTransitionActive, !session.viewingImage else { return }
        openingChat = true
    }

    let chatZoomSource = RecordingChatZoomSource()
    private(set) var chatOverDrawer = false
    var chatTransitionActive = false

    func finishOpeningChat(overDrawer: Bool = false) {
        guard openingChat, !composing else { return }
        openingChat = false
        inputOpen = false
        if room != nil {
            chatOverDrawer = overDrawer
            showingChat = true
        }
    }

    var composing = false
    var commentsEnabled = true {
        didSet { if commentsEnabled { expandedComments = true } }
    }
    var showingPeople = false
    var confirmingExit = false
    var mention: String?
    var notice: String?
    var member: ChatAuthor?
    var privateRoom: ChatRoom?
    var joined: Bool { roomID != nil }
    var presenting: Bool { sheetPresentation != nil || coversRecordingDrawer }
    var coversRecordingDrawer: Bool {
        showingPeople || openingChat || showingChat || confirmingExit || member != nil ||
            privateRoom != nil
    }
    var sharing: ChatPublicShare { session.sharing }
    var room: ChatRoom? {
        // Observe roomID even on the first render, before the unobserved weak runtime is bound.
        guard let roomID, let room = runtime?.activeRoom, room.id == roomID,
              room.type == (teamChannel ? "team" : "destination") else { return nil }
        return room
    }
    // Use the same server clock as the location feed when checking lease expiry.
    var locationTime: Date { Date().addingTimeInterval(offset) }

    var canShareInPlace: Bool {
        guard inPlace, let room else { return false }
        return room.state == "open" && room.capabilities.contains("avatar")
    }

    var placePeople: [LivePerson] {
        guard canShareInPlace else { return [] }
        return sharing.visible(peers: peers, showPeers: true, now: now)
    }

    private struct NearbyPage: Decodable {
        struct Item: Decodable { let roomId: String; let avatar: ChatAvatar }
        let items: [Item]
        let serverTime: String
    }
    private(set) var discoveryFix: CLLocation?
    private var nearbyPeople: [LivePerson] = []
    private var peopleQuery: RecordingPeopleQuery?
    private var peopleGeneration = UUID()
    private var nearbyOffset: TimeInterval = 0

    func clearNearbyPeople() {
        peopleGeneration = UUID()
        peopleQuery = nil
        nearbyPeople = []
    }

    func updateDiscoveryFix(_ location: CLLocation?) {
        let fix = RecordingPeopleQuery.validFix(location)
        if discoveryFix !== fix { discoveryFix = fix }
        let current = Date().addingTimeInterval(nearbyOffset)
        if nearbyPeople.contains(where: { $0.expiresAt <= current }) {
            nearbyPeople.removeAll { $0.expiresAt <= current }
        }
        if showingPeople { refreshSelection() }
    }

    func loadNearbyPeople(_ query: RecordingPeopleQuery, runtime: ChatRuntime) async {
        guard !explicitlyOff, let account = runtime.destinationAPI.accountID,
              query == RecordingPeopleQuery(fix: discoveryFix) else { return }
        let key = UUID()
        peopleGeneration = key
        do {
            let page: NearbyPage = try await runtime.api.get("avatar-shares/nearby/", query: query.parameters)
            guard !Task.isCancelled, key == peopleGeneration, account == runtime.destinationAPI.accountID else { return }
            nearbyOffset = try ChatWire.date(page.serverTime).timeIntervalSinceNow
            nearbyPeople = try page.items.map {
                var person = try LivePerson(avatar: $0.avatar)
                person.sourceRoomID = $0.roomId
                return person
            }
            peopleQuery = query
        } catch {
            if !Task.isCancelled, key == peopleGeneration { clearNearbyPeople() }
        }
    }

    var recordingPlacePeople: [LivePerson] {
        guard let fix = RecordingPeopleQuery.validFix(discoveryFix), !explicitlyOff else { return [] }
        return placePeople.filter { RecordingPeopleQuery.contains($0.coordinate, from: fix) }
    }

    var people: [LivePerson] {
        guard !explicitlyOff else { return [] }
        // A team subscription is independent of the viewer's GPS, their own
        // sharing switch and the area search. Only public people need a fix.
        let teammates = team.mapPeople
        guard let fix = RecordingPeopleQuery.validFix(discoveryFix) else { return teammates }
        var result = recordingPlacePeople
        if peopleQuery == RecordingPeopleQuery(fix: fix) {
            // The current place already has a real-time feed. Never replace newer positions
            // with a polling snapshot or show the same session twice.
            var seen = Set(result.map(\.id))
            let current = Date().addingTimeInterval(nearbyOffset)
            for person in nearbyPeople where person.sourceRoomID != roomID &&
                person.expiresAt > current && RecordingPeopleQuery.contains(person.coordinate, from: fix) &&
                seen.insert(person.id).inserted {
                result.append(person)
            }
        }
        // A public share and a private teammate share use different session IDs.
        // Only the server can link their room-scoped author IDs for fellow members.
        var privatePins = Dictionary(teammates.map { ($0.author.id, $0) },
                                     uniquingKeysWith: { $0.sampledAt >= $1.sampledAt ? $0 : $1 })
        for index in result.indices {
            guard let link = result[index].team, link.roomId == team.team?.roomId,
                  let id = link.memberId, let teammate = privatePins.removeValue(forKey: id) else { continue }
            result[index].teamSessionID = teammate.id
        }
        result.append(contentsOf: privatePins.values)
        return result
    }

    func showPlacePeople() {
        let members = recordingPlacePeople
        guard !members.isEmpty else { return }
        selection.show(members)
        showingPeople = true
        dismissSheet()
    }

    init() { session.managedByRecording = true }

    func enter(_ place: ChatDiscovery, runtime: ChatRuntime) async throws {
        guard !entering, runtime.destinationAPI.accountID != nil else { throw DestinationAPIError.signIn }
        if room?.id == place.id { return }
        let prior = room
        clearRoom()
        self.runtime = runtime
        entering = true
        let key = generation
        defer { if generation == key { entering = false } }
        do {
            if runtime.disabled { await runtime.retryService() }
            guard key == generation, !Task.isCancelled else { throw CancellationError() }
            try await runtime.open(roomID: place.id)
            guard key == generation, !Task.isCancelled else { throw CancellationError() }
            guard let opened = runtime.activeRoom, opened.id == place.id,
                  opened.type == "destination", opened.destinationId == place.destinationId else {
                throw ChatFailure.protocolMismatch
            }
            lastPlace = place
            activate(opened)
            team.setVisible(team.team != nil)
        } catch {
            if generation == key, runtime.activeRoom?.id == place.id { runtime.close() }
            await restore(prior, runtime: runtime, key: key)
            throw error
        }
    }

    var hasUnsentPhoto: Bool {
        guard let roomID, let draft = runtime?.imageDraft(for: roomID) else { return false }
        return draft.phase != .sending
    }

    func discardPhoto() {
        if let roomID, hasUnsentPhoto { runtime?.removeImage(in: roomID) }
    }

    func leave() {
        rememberInteractionOff()
        skippedPlace = true
        lastPlace = nil
        confirmingExit = false
        clearRoom()
        runtime = nil
    }

    private func clearRoom() {
        automaticTeamRoom = nil
        if let roomID {
            if commentsEnabled { hiddenComments.remove(roomID) } else { hiddenComments.insert(roomID) }
            replies[roomID] = session.draftReply
        }
        teamChannel = false
        focusedMember = nil
        inputOpen = false
        expandedComments = true
        generation = UUID()
        sharing.stop()
        if entering || joined && (runtime?.activeRoom == nil || runtime?.activeRoom?.id == roomID) {
            runtime?.close()
        }
        openingChat = false
        showingChat = false
        composing = false
        commentsEnabled = true
        session.draftReply = nil
        session.focusMessage = nil
        mention = nil
        member = nil
        privateRoom = nil
        selection.dismiss()
        showingPeople = false
        peers = []
        now = .now
        offset = 0
        roomID = nil
        title = ""
        connectionDelayed = false
        entering = false
    }

    // A pushed child hides the map without ending the user's location lease.
    var mapCovered: Bool {
        member != nil || showingChat || session.viewingImage || sheet != nil
    }

    func suspend() {
        sharing.stop()
        peers = []
        selection.dismiss()
        showingPeople = false
    }

    private func refreshSelection() {
        guard showingPeople else { return }
        let ids = Set(selection.selection.map(\.id))
        let visible = people.filter { ids.contains($0.id) }
        if visible.isEmpty { selection.dismiss(); showingPeople = false }
        else if visible.count != ids.count { selection.show(visible) }
    }

    func monitor(onPositions: (([LivePerson], Date) -> Void)? = nil) async {
        guard !teamChannel else { return }
        guard let runtime, let room else { suspend(); return }
        guard canShareInPlace else { suspend(); return }
        let key = generation
        let service = LocationSharingService()
        let feed = Task {
            await service.monitorAvatars(api: runtime.api, roomID: room.id) { [self] page in
                guard generation == key, runtime.activeRoom?.id == room.id else { return }
                do {
                    offset = try ChatWire.date(page.serverTime).timeIntervalSinceNow
                    peers = try page.items.map { row in
                        var person = try LivePerson(avatar: row)
                        person.sourceRoomID = room.id
                        return person
                    }
                    onPositions?(peers, locationTime)
                    connectionDelayed = false
                } catch { connectionDelayed = true }
            } failed: { [self] revoked in
                guard generation == key else { return }
                connectionDelayed = true
                if revoked { suspend() }
            }
        }
        defer { feed.cancel(); service.stop() }
        while !Task.isCancelled, generation == key, runtime.activeRoom?.id == room.id {
            now = Date().addingTimeInterval(offset)
            peers.removeAll { $0.expiresAt <= now }
            refreshSelection()
            try? await Task.sleep(for: .seconds(1))
        }
    }
}

extension ChatDiscovery {
    /// Only discovery gets the rounded centre. The server accounts for its rounding radius.
    static func nearbyQuery(_ location: CLLocation?, now: Date = .now) -> String? {
        guard let location, CLLocationCoordinate2DIsValid(location.coordinate),
              abs(location.timestamp.timeIntervalSince(now)) <= 30,
              location.horizontalAccuracy > 0, location.horizontalAccuracy <= 1_000 else { return nil }
        return String(format: "%.4f,%.4f,%.0f", locale: Locale(identifier: "en_US_POSIX"),
                      location.coordinate.longitude, location.coordinate.latitude,
                      ceil(location.horizontalAccuracy))
    }
}

extension ChatDiscoveryPage {
    nonisolated var insidePlace: ChatDiscovery? {
        items.first { $0.match == "inside" && $0.state == "open" }
    }
}

extension ChatRuntime {
    func waitForRecordingCloud() async -> Bool {
        if offline || !destinationAPI.cloudAllowed() {
            ChatDiagnostics.shared.record(.cloudWait, api: destinationAPI)
        }
        var wait = 500
        while !Task.isCancelled && (offline || !destinationAPI.cloudAllowed()) {
            do { try await Task.sleep(for: .milliseconds(wait)) } catch { return false }
            wait = min(5000, wait * 2)
        }
        return !Task.isCancelled
    }
}
