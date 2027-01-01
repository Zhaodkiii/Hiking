import Combine
import CoreLocation
import Foundation
import UIKit

enum TrailPhase { case ready, recording, paused }

@MainActor
final class HikingRecordingSession: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    static let shared: HikingRecordingSession = {
        let recovery = RecordingRecovery(defaults: .standard,
            supported: CLLocationManager.significantLocationChangeMonitoringAvailable(),
            inBackground: { UIApplication.shared.applicationState == .background })
        let session = HikingRecordingSession(backgroundWrites: true, recovery: recovery,
            initialOwner: RecordingRecovery.hasArmedDraft ? SessionSnapshotStore.recordingOwner() : nil)
        session.foregroundObserver = NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak session] _ in
                MainActor.assumeIsolated {
                    session?.cancelPendingWake()
                    session?.motionAccess.refresh()
                }
            }
        return session
    }()

    private let recovery: RecordingRecovery?
    private var foregroundObserver: AnyCancellable?
    private var waitingForWake = false
    private var significantMonitoring = false
    @Published private(set) var resumedAfterInterruption = false
    var supportsRecovery: Bool { recovery?.supported == true }
    var autoResumeEnabled: Bool { recovery?.enabled == true && recordingPermissions.canStart }
    @Published private var requestedAlways = false
    var needsAlwaysSettings: Bool {
        manager.authorizationStatus == .denied ||
            (manager.authorizationStatus == .authorizedWhenInUse && (requestedAlways || recovery?.triedAlways == true))
    }

    func requestRecordingAuthorization() {
        guard manager.authorizationStatus == .authorizedWhenInUse,
              !requestedAlways, !needsAlwaysSettings else { return }
        requestedAlways = true
        recovery?.triedAlways = true
        manager.requestAlwaysAuthorization()
    }

    func setAutoResume(_ enabled: Bool) {
        guard let recovery, recovery.supported, !enabled || recordingPermissions.canStart else { return }
        recovery.enabled = enabled
        objectWillChange.send()
        updateRecoveryMonitoring()
    }

    private func updateRecoveryMonitoring() {
        guard let recovery else { return }
        let id = (phase == .recording || waitingForWake) &&
            recovery.supported && autoResumeEnabled ? header?.id : nil
        if id == nil { waitingForWake = false }
        if recovery.armedID != id { recovery.armedID = id }
        guard significantMonitoring != (id != nil) else { return }
        significantMonitoring = id != nil
        if significantMonitoring { manager.startMonitoringSignificantLocationChanges() }
        else { manager.stopMonitoringSignificantLocationChanges() }
    }

    func cancelPendingWake() {
        guard waitingForWake else { return }
        waitingForWake = false
        updateRecoveryMonitoring()
    }

    private func prepareBackgroundWake() {
        guard let recovery, recovery.armedID != nil else { return }
        // The service can survive the process that started it.
        significantMonitoring = true
        // Scene state may still be inactive during didFinishLaunching. Require
        // a background state at delivery, and cancel on foreground entry.
        if pauseReason == .interrupted, autoResumeEnabled, canShowActiveActivity,
           let id = header?.id, let date = recoveredCheckpoint,
           recovery.eligible(id: id, checkpoint: date, now: .now) {
            waitingForWake = true
            manager.startMonitoringSignificantLocationChanges()
        } else {
            updateRecoveryMonitoring()
        }
    }

    private func resumeOnWake(_ fix: CLLocation, now: Date) {
        guard waitingForWake else { return }
        guard let recovery, recovery.inBackground(), autoResumeEnabled,
              phase == .paused, pauseReason == .interrupted, canShowActiveActivity,
              let id = header?.id, let date = recoveredCheckpoint,
              recovery.eligible(id: id, checkpoint: date, now: now) else {
            cancelPendingWake()
            return
        }
        guard fix.timestamp > date, now.timeIntervalSince(fix.timestamp) < 30 else { return }
        waitingForWake = false
        resume()
        if phase == .recording { acceptFrom = min(fix.timestamp, now) }
        else { updateRecoveryMonitoring() }
    }

    let liveInteraction = RecordingLiveSession()
    @Published private(set) var phase: TrailPhase = .ready {
        didSet {
            if phase != .recording {
                motionSampler = nil
                liveInteraction.team.stopSharing()
            }
        }
    }
    @Published var activity = "徒步" { didSet { savePreferences() } }
    @Published private(set) var publishedReference: HikingPublishedReference?
    var mapReferenceID: String? { publishedReference?.versionId ?? referenceRecordID }
    @Published private(set) var referenceRecordID: String?
    @Published private(set) var referenceReversed = false
    private var referenceMarkers: [HikingReferenceMarker] = []
    private var referencePath = HikingReferencePath()
    private var referenceProgress: HikingReferencePath.Progress?
    private var changingDirection = false
    @Published private var lostFix = false
    private var referenceExpiry: Task<Void, Never>?
    private var referenceRevocation: AnyCancellable?
    @Published private(set) var referenceSegments: [[CLLocationCoordinate2D]] = [] {
        didSet {
            if referenceSegments.isEmpty {
                referenceMarkers = []
                referenceReversed = false
            }
            referencePath = HikingReferencePath(lines: referenceSegments, markers: referenceMarkers)
            referenceProgress = location.flatMap { referencePath.progress(at: $0) }
            scheduleReferenceExpiry()
            if changingDirection { return }
            referenceDeviation = HikingReferenceDeviation(segments: referenceSegments)
            if phase == .recording, let fix = reliableRecordingFix(at: .now) {
                referenceDeviation.observe(fix, now: .now, precise: true)
            }
            deviationStatus = referenceDeviation.hasReference ? referenceDeviation.status : nil
        }
    }
    @Published private(set) var deviationStatus: HikingReferenceDeviation.Status?
    @Published private(set) var waypoints: [HikingWaypoint] = []
    @Published var historyImportIssues: [String] = []
    @Published private(set) var records: [HikingSavedRecord] = []
    @Published private(set) var location: CLLocation?
    @Published private(set) var mapAuthorization: CLAuthorizationStatus
    @Published private(set) var heading: CLLocationDirection?
    @Published private(set) var locationMessage: String?
    @Published private(set) var segments: [[CLLocationCoordinate2D]] = []
    @Published private(set) var distanceMeters = 0.0
    @Published private(set) var ascentMeters = 0.0
    @Published private(set) var descentMeters = 0.0
    private(set) var elevationProfile = HikingElevationProfile()
    var canResume: Bool { phase != .ready }
    var canShowActiveActivity: Bool {
        guard let header, let store else { return true }
        do {
            guard try store.ownsOpenDraft(header.id) else { return false }
            try store.requireVisibleRecord(header.id)
            return true
        } catch { return false }
    }
    var lastActivity: String? {
        records.first.map { L10n.ui("{1} · {2} 分 {3} 秒", "\($0.activity)", "\($0.seconds / 60)", "\($0.seconds % 60)") }
    }
    var seconds: Int { Int(elapsed) }
    var speedMetersPerSecond: Double? {
        guard phase == .recording, let location, location.speed >= 0,
              abs(location.timestamp.timeIntervalSinceNow) <= 30 else { return nil }
        return location.speed
    }
    var altitudeMeters: Double? {
        guard let location, location.verticalAccuracy >= 0 else { return nil }
        return location.altitude
    }

    private let liveActivity: HikingLiveActivityCoordinator
    private let manager: CLLocationManager
    private var mapVisible = false
    private var followsHeading = false
    private var monitoringLocation = false
    private var monitoringHeading = false
    private(set) var store: HikingTrackStore?
    var activitySyncDidChange: (() -> Void)?
    var livePhotoDidSave: (() -> Void)?
    private var header: HikingTrackHeader?
    var liveRecordID: String? { header?.id }
    let broadcast = HikingBroadcast()
    private var currentCrew: CrewReplaySync?
    func crew(for id: String, api: HikingOSSBackend) -> CrewReplaySync? {
        guard let store else { return nil }
        if let currentCrew, currentCrew.localID == id, currentCrew.api.accountID == api.accountID,
           currentCrew.api.baseURL == api.baseURL { return currentCrew }
        let result = CrewReplaySync(id: id, api: api, root: store.directory)
        if id == liveRecordID { currentCrew = result }
        return result
    }
    var recordingCrew: CrewReplaySync? {
        guard let id = liveRecordID, let context = broadcast.context,
              (try? context.sourceAccount()) == context.accountID else { return nil }
        return crew(for: id, api: context.api)
    }
    #if DEBUG
    @Published private(set) var debugPlayback: DebugTrailPlayback?
    private var debugTask: Task<Void, Never>?

    var debugTeamRouteVersion: String? {
        guard let team = liveInteraction.team.team, team.lifecycle == "active" else { return nil }
        return team.routeVersionId
    }

    var canPlayTeamTrail: Bool {
        guard let version = debugTeamRouteVersion, let reference = publishedReference,
              !referenceReversed, !referenceSegments.isEmpty else { return false }
        return reference.versionId == (liveInteraction.team.team?.teamOnly == true ? "team-" + version : version)
    }

    func playDebugTrail(speed: Int, profile: [[HikingPublishedRoute.ElevationSample]]? = nil) {
        guard phase == .recording, canPlayTeamTrail, header != nil else { return }
        if let run = debugPlayback {
            if run.progress >= 1 { pause() } else { debugPlayback?.speed = speed }
            return
        }
        guard let run = DebugTrailPlayback(lines: referenceSegments, reference: mapReferenceID, speed: speed,
                                           profile: profile ?? publishedReference?.elevationProfile ?? []) else {
            locationMessage = "请先选择可用的参考线路"
            return
        }
        finishPendingWrite()
        if filter.previous != nil {
            header?.segment += 1
            filter = HikingFixFilter(firstReason: "resume")
        }
        debugPlayback = run
        debugStep(seconds: 0)
        debugTask = Task { @MainActor [weak self] in
            var last = Date()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, let run = self.debugPlayback else { return }
                let now = Date()
                defer { last = now }
                guard self.phase == .recording else { continue }
                guard self.canPlayTeamTrail, self.mapReferenceID == run.reference else {
                    self.stopDebugTrail()
                    return
                }
                if run.progress >= 1 {
                    // Keep the last normal team fix visible for a polling cycle before pause closes the lease.
                    if self.liveInteraction.team.sharing && now.timeIntervalSince(self.location?.timestamp ?? now) < 6 {
                        continue
                    }
                    self.pause()
                    self.locationMessage = "已到达终点，可结束并保存记录"
                    return
                }
                self.debugStep(seconds: min(2, now.timeIntervalSince(last)))
            }
        }
    }

    private func debugStep(seconds: Double) {
        guard var run = debugPlayback, var h = header, let store else { return }
        var coordinates = run.advance(seconds: seconds)
        // Resume with the last simulated fix so the first moving leg isn't lost.
        if seconds > 0, filter.previous == nil, let anchor = location {
            run.breaks = Set(run.breaks.map { $0 + 1 })
            coordinates.insert(.init(coordinate: anchor.coordinate,
                                     altitude: anchor.verticalAccuracy >= 0 ? anchor.altitude : nil), at: 0)
        }
        let stamp = Date()
        let fixes = coordinates.enumerated().map { i, coordinate in
            CLLocation(coordinate: coordinate.coordinate, altitude: coordinate.altitude ?? 0,
                       horizontalAccuracy: 4, verticalAccuracy: coordinate.altitude == nil ? -1 : 1,
                       course: -1, speed: 1, timestamp: stamp.addingTimeInterval(
                        -seconds * Double(coordinates.count-1-i) / Double(coordinates.count)))
        }
        guard let latest = fixes.last else { return }
        var candidate = filter
        let batch = candidate.playback(fixes, breaks: run.breaks, header: &h)
        h.seconds = elapsed
        do {
            try store.save(h, fixes: batch.fixes, segmentReasons: batch.reasons, counts: batch.counts)
        } catch { pause(reason: .storageError); storageError(error); return }
        debugPlayback = run
        location = latest
        lostFix = false
        locationMessage = nil
        liveInteraction.team.updateLocation(latest)
        referenceProgress = referencePath.progress(at: latest)
        deviationStatus = .onRoute
        publish(h, candidate, batch)
        if run.progress >= 1 && !liveInteraction.team.sharing {
            debugTask?.cancel()
            debugTask = nil
            pause()
            locationMessage = "已到达终点，可结束并保存记录"
        }
    }

    func stopDebugTrail() {
        if phase == .recording { pause() }
        clearDebugTrail()
    }

    private func clearDebugTrail() {
        debugTask?.cancel()
        debugTask = nil
        debugPlayback = nil
    }
    #endif

    #if DEBUG
    @Published private(set) var debugRecord: HikingSavedRecord?
    var debugTargetID: String? {
        guard phase == .recording, debugPlayback == nil, chatPlanID == nil,
              liveInteraction.team.team == nil, !liveInteraction.joined,
              liveInteraction.sharing.request == nil, !broadcast.isPublic, !broadcast.isTeam else { return nil }
        return debugRecord?.id ?? header?.id
    }

    func replaceRecording(with source: HikingRecordingSession, target: String) throws {
        guard let record = source.records.first, let imported = source.store else { throw HikingImportError.empty }
        let lines = try imported.segments(for: record.id)
        let markers = try imported.waypoints(for: record.id)
        let profile = try imported.elevationProfile(for: record.id)
        finishPendingWrite()
        guard debugTargetID == target, canShowActiveActivity, failedBatch == nil, let store else {
            throw TrackStoreError(message: "当前记录已改变，请重新选择文件。")
        }
        // Only retire this exact open draft once the isolated replacement is fully readable.
        if let current = header {
            try store.removeDebugDraft(current.id)
            liveActivity.finish(current)
        }
        checkpointTask?.cancel()
        checkpointTask = nil
        motionSampler = nil
        runStart = nil
        #if !targetEnvironment(macCatalyst)
        manager.allowsBackgroundLocationUpdates = false
        #endif
        clearSession(finished: false)
        debugRecord = record
        baselineSeconds = Double(record.seconds)
        distanceMeters = record.distanceMeters
        ascentMeters = record.ascentMeters
        descentMeters = record.descentMeters
        elevationProfile = profile
        segments = lines
        waypoints = markers
        pointCount = lines.reduce(0) { $0 + $1.count }
        location = nil
        phase = .recording
        updateLocationMonitoring()
    }
    #endif

    var usingTestTrack: Bool {
        #if DEBUG
        debugRecord != nil
        #else
        false
        #endif
    }
    var chatPlanID: String? { (header?.plan ?? preparedPlan)?.planID.uuidString.lowercased() }
    private var preparedPlan: HikingPlanRecordingContext?
    private var runStart: ContinuousClock.Instant?
    private var baselineSeconds = 0.0
    private var acceptFrom = Date.distantFuture
    @Published private(set) var recoveredCheckpoint: Date?
    private(set) var restoredOnLaunch = false
    var pauseReason: HikingPauseReason? { header?.pauseReason }
    private var pendingRecovery = false

    func consumeLaunchRecovery() -> Bool {
        guard pendingRecovery, phase == .paused, canShowActiveActivity else { return false }
        cancelPendingWake()
        pendingRecovery = false
        return true
    }

    func dismissLaunchRecovery() {
        cancelPendingWake()
        pendingRecovery = false
    }
    let motionAccess: RecordingMotionAccess

    private func recheckRecordingAccess() {
        if !usingTestTrack && phase == .recording && !recordingPermissions.canStart {
            pause(reason: .permissionDenied)
        }
        objectWillChange.send()
    }

    var recordingPermissions: RecordingPermissions {
        RecordingPermissions(location: manager.authorizationStatus,
                             motionAllowed: motionAccess.permitsRecording,
                             precise: manager.accuracyAuthorization == .fullAccuracy,
                             liveActivities: liveActivity.activitiesAllowed)
    }

    var needsLocationSettings: Bool { [.denied, .restricted].contains(manager.authorizationStatus) }
    private var referenceDeviation = HikingReferenceDeviation()
    private var writer: HikingRecordingWriter?
    private var pendingWrite: (id: UUID, complete: () -> Void)?
    private let usesMotionSensors: Bool
    private var motionSampler: HikingMotionSampler?
    private var filter = HikingFixFilter()
    private var failedBatch: (HikingTrackHeader, HikingFixFilter, HikingFixFilter.Batch)?
    private(set) var pointCount = 0
    @Published var recordsDiagnostics = false
    private var journal: HikingFixJournal?
    @Published private(set) var capacityNotice: String?
    private var checkpointTask: Task<Void, Never>?
    private var pending: Request?
    private enum Request { case map, start, resume }

    private var elapsed: Double {
        guard let runStart else { return baselineSeconds }
        let d = runStart.duration(to: .now).components
        return baselineSeconds + Double(d.seconds) + Double(d.attoseconds) * 1e-18
    }

    init(locationManager: CLLocationManager = CLLocationManager(), storeDirectory: URL? = nil, backgroundWrites: Bool = false,
         recovery: RecordingRecovery? = nil, initialOwner: Int64? = nil,
         motionAccess: RecordingMotionAccess? = nil) {
        self.recovery = recovery
        usesMotionSensors = storeDirectory == nil
        #if DEBUG
        // Isolated test stores simulate both GPS and motion without using device sensors.
        self.motionAccess = motionAccess ?? (storeDirectory == nil
            ? RecordingMotionAccess() : RecordingMotionAccess(readStatus: { .allowed }))
        #else
        self.motionAccess = RecordingMotionAccess()
        #endif
        manager = locationManager
        mapAuthorization = locationManager.authorizationStatus
        liveActivity = HikingLiveActivityCoordinator(enabled: storeDirectory == nil)
        super.init()
        liveInteraction.team.recorder = self
        self.motionAccess.onRefresh = { [weak self] in self?.recheckRecordingAccess() }
        if storeDirectory == nil { HikingOfflineRouteStore.shared.recording = self }
        referenceRevocation = NotificationCenter.default.publisher(for: .hikingRouteAccessRevoked)
            .sink { [weak self] notification in
                guard let id = notification.object as? UUID else { return }
                MainActor.assumeIsolated { self?.revokeReference(id) }
            }
        manager.delegate = self
        manager.activityType = .fitness
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
        do {
            let database = try HikingTrackStore(directory: storeDirectory)
            database.setCloudVisibility(owner: initialOwner)
            store = database
            if backgroundWrites { writer = HikingRecordingWriter(directory: database.directory) }
            records = try database.records()
            try restoreDraft(from: database)
            if let publishedReference, let id = blockedReference(publishedReference) {
                revokeReference(id)
            }
            liveActivity.restore(canShowActiveActivity ? header : nil)
            prepareBackgroundWake()
        } catch { store = nil; storageError(error) }
    }

    private func restoreDraft(from database: HikingTrackStore) throws {
        guard let open = try database.recoverUnfinished() else { return }
        activity = open.activity
        publishedReference = open.publishedReference
        referenceRecordID = open.referenceID
        referenceReversed = open.referenceReversed
        referenceMarkers = open.publishedReference?.markers ?? []
        var lines = open.publishedReference?.geometry.lines ?? []
        if let ref = open.referenceID {
            lines = try database.segments(for: ref)
            referenceMarkers = (try? database.waypoints(for: ref).map {
                HikingReferenceMarker($0.title, at: $0.coordinate)
            }) ?? []
        }
        referenceSegments = HikingReferencePath.oriented(lines, reversed: referenceReversed)
        segments = try database.segments(for: open.id)
        pointCount = segments.reduce(0) { $0 + $1.count }
        elevationProfile = try database.elevationProfile(for: open.id)
        waypoints = try database.waypoints(for: open.id)
        recoveredCheckpoint = try database.lastCheckpoint(for: open.id)
        restoredOnLaunch = true
        pendingRecovery = true
        header = open
        baselineSeconds = open.seconds
        updateMetrics(open)
        phase = .paused
    }

    func setMapVisible(_ visible: Bool) {
        mapVisible = visible
        updateLocationMonitoring()
    }

    func setHeadingFollow(_ follow: Bool) {
        followsHeading = follow
        updateLocationMonitoring()
    }

    private func updateLocationMonitoring() {
        updateRecoveryMonitoring()
        let authorized = !usingTestTrack && [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus)
        let needsLocation = authorized && (phase == .recording || mapVisible)
        if needsLocation != monitoringLocation {
            monitoringLocation = needsLocation
            if needsLocation { manager.startUpdatingLocation() }
            else { manager.stopUpdatingLocation() }
        }

        let needsHeading = authorized && mapVisible && followsHeading && CLLocationManager.headingAvailable()
        if needsHeading != monitoringHeading {
            monitoringHeading = needsHeading
            if needsHeading { manager.startUpdatingHeading() }
            else {
                manager.stopUpdatingHeading()
                heading = nil
            }
        }
    }

    func requestMapLocation() {
        guard !usingTestTrack, !monitoringLocation, pending == nil else { return }
        request(.map)
    }

    func start() { guard phase == .ready else { return }; request(.start) }
    func resume() {
        guard phase == .paused, canShowActiveActivity else { return }
        if usingTestTrack { phase = .recording; return }
        #if DEBUG
        if debugPlayback?.progress == 1 { clearDebugTrail() }
        #endif
        request(.resume)
    }

    private func request(_ action: Request) {
        guard store != nil || action == .map else { locationMessage = L10n.ui("本地轨迹库无法打开，请检查可用空间并重新打开应用。"); return }
        guard action == .map || recordingPermissions.canStart else {
            locationMessage = manager.authorizationStatus == .authorizedAlways
                ? L10n.ui("请开启「运动与健身」权限后再记录。")
                : L10n.ui("请将定位权限设为「始终允许」后再记录。")
            return
        }
        pending = action
        switch manager.authorizationStatus {
        case .notDetermined:
            locationMessage = L10n.ui("请允许定位，以显示位置和记录轨迹。")
            manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse: activateRequest()
        default: permissionDenied()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        mapAuthorization = manager.authorizationStatus
        guard !usingTestTrack else { return }
        if mapAuthorization == .notDetermined { requestedAlways = false }
        if phase == .recording && !recordingPermissions.canStart {
            pause(reason: .permissionDenied)
        }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: activateRequest()
        case .denied, .restricted:
            if phase == .recording || pending != nil || mapVisible { permissionDenied() }
        default: break
        }
        updateLocationMonitoring()
    }

    private func permissionDenied() {
        pending = nil
        if phase == .recording { pause(reason: .permissionDenied) }
        location = nil
        updateLocationMonitoring()
        locationMessage = L10n.ui("请将定位权限设为「始终允许」后再记录。")
    }

    private func activateRequest() {
        guard let action = pending else { return }
        pending = nil
        locationMessage = manager.accuracyAuthorization == .reducedAccuracy
            ? L10n.ui("当前只允许大致位置。请在系统设置中开启精确位置以记录步道。") : L10n.ui("等待定位信号…")
        if action == .map {
            if mapVisible { updateLocationMonitoring() }
            else { manager.requestLocation() }
            return
        }
        guard recordingPermissions.canStart, let store else { return }
        guard retryFailedBatch() else { return }
        var h = header ?? HikingTrackHeader(activity: activity, referenceID: referenceRecordID,
                                            publishedReference: publishedReference, referenceReversed: referenceReversed,
                                            plan: preparedPlan)
        if action == .resume {
            guard canShowActiveActivity else { return }
            h.segment += 1
        }
        h.pauseReason = nil
        do {
            try store.save(h, updateReference: action == .start)
            if action == .start { preparedPlan = nil; segments = []; baselineSeconds = 0; updateMetrics(h) }
            let reason = action == .start ? "start" : restoredOnLaunch && pauseReason == .interrupted ? "app_recovered" : "resume"
            resumedAfterInterruption = reason == "app_recovered"
            waitingForWake = false
            filter = HikingFixFilter(firstReason: reason)
            if action == .start, recordsDiagnostics {
                journal = HikingFixJournal(directory: store.directory, activity: h.id)
            }
            recoveredCheckpoint = nil
            pendingRecovery = false
            restoredOnLaunch = false
            header = h
            runStart = .now
            acceptFrom = Date()
            referenceDeviation.resetObservations()
            deviationStatus = referenceDeviation.hasReference ? .waiting : nil
            phase = .recording
            if usesMotionSensors { motionSampler = HikingMotionSampler(start: acceptFrom) }
            liveActivity.update(h, running: true, elapsed: elapsed, transition: true)
            #if !targetEnvironment(macCatalyst)
            manager.allowsBackgroundLocationUpdates = true
            manager.showsBackgroundLocationIndicator = true
            #endif
            updateLocationMonitoring()
            checkpointTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                    guard let self, self.phase == .recording else { return }
                    self.checkpoint()
                }
            }
        } catch { storageError(error) }
    }

    func pause() { pause(reason: .user) }

    private func pause(reason: HikingPauseReason) {
        if usingTestTrack { phase = .paused; return }
        finishPendingWrite()
        pending = nil
        guard phase == .recording, var h = header else { return }
        baselineSeconds = elapsed
        runStart = nil
        checkpointTask?.cancel()
        checkpointTask = nil
        #if !targetEnvironment(macCatalyst)
        manager.allowsBackgroundLocationUpdates = false
        #endif
        h.pauseReason = reason
        h.seconds = baselineSeconds
        header = h
        phase = .paused
        updateLocationMonitoring()
        liveActivity.update(h, running: false, elapsed: baselineSeconds, transition: true)
        if failedBatch != nil {
            // The failed samples remain in memory. Persist the last committed metrics only.
            do { try store?.save(h) } catch { storageError(error) }
            return
        }
        filter.stop(segment: h.segment)
        do {
            try store?.save(h, counts: filter.pendingCounts)
            filter.acknowledgeCounts()
        } catch {
            header?.pauseReason = .storageError
            storageError(error)
        }
    }

    /// Stop the clock, drain queued GPS writes and commit locally before waking sync.
    /// A failed commit keeps the same paused activity available for retry or recovery.
    @discardableResult func finish() -> HikingSavedRecord? {
        guard canResume, canShowActiveActivity else { return nil }
        #if DEBUG
        if let debugRecord {
            clearSession(finished: false)
            updateLocationMonitoring()
            return debugRecord
        }
        #endif
        if phase == .recording { pause() }
        guard phase == .paused, retryFailedBatch(), var h = header, let store else { return nil }
        h.seconds = baselineSeconds
        h.activity = activity
        h.endedAt = recoveredCheckpoint ?? Date()
        do {
            try store.save(h, counts: filter.pendingCounts)
            recordingCrew?.finish()
            liveActivity.finish(h)
            let saved = (try? store.records(matching: h.id).first) ?? HikingSavedRecord(id: h.id, activity: h.activity, startedAt: h.startedAt,
                endedAt: h.endedAt ?? Date(), seconds: Int(h.seconds), distanceMeters: h.distance,
                ascentMeters: h.ascent, descentMeters: h.descent, pointCount: segments.reduce(0) { $0 + $1.count },
                hasElevation: !elevationProfile.samples.isEmpty)
            clearSession()
            if let history = try? store.records() { records = history }
            else { records.insert(saved, at: 0) }
            activitySyncDidChange?()
            return saved
        } catch {
            header?.pauseReason = .storageError
            storageError(error)
            return nil
        }
    }

    var canDiscardUntrackedActivity: Bool {
        guard phase == .paused, canShowActiveActivity, failedBatch == nil, let header, let store else { return false }
        return segments.isEmpty || (try? store.hasOnlyImportedPoints(header.id)) == true
    }

    func discardUntrackedActivity() -> Bool {
        guard canDiscardUntrackedActivity, let header, let store else { return false }
        do {
            try store.delete(header.id, discardUntracked: true)
            recordingCrew?.revoke()
            liveActivity.finish(header)
            clearSession()
            return true
        } catch { storageError(error); return false }
    }

    private func clearSession(finished: Bool = true) {
        cancelPendingWake()
        resumedAfterInterruption = false
        broadcast.clearTeamPreference(self)
        broadcast.stop()
        #if DEBUG
        clearDebugTrail()
        debugRecord = nil
        #endif
        if finished { liveInteraction.team.finishActivity() }
        liveInteraction.endSession()
        pending = nil
        preparedPlan = nil
        recoveredCheckpoint = nil
        pendingRecovery = false
        restoredOnLaunch = false
        filter = HikingFixFilter()
        failedBatch = nil
        pointCount = 0
        capacityNotice = nil
        journal = nil
        unlocatedPhotoID = nil
        recordsDiagnostics = false
        header = nil
        baselineSeconds = 0
        phase = .ready
        segments = []
        waypoints = []
        elevationProfile = HikingElevationProfile()
        referenceRecordID = nil
        publishedReference = nil
        referenceSegments = []
        distanceMeters = 0
        ascentMeters = 0
        descentMeters = 0
        locationMessage = nil
    }

    private func blockedReference(_ reference: HikingPublishedReference) -> UUID? {
        let server = AppEnvironment.current.apiBaseURL
        if let id = UUID(uuidString: reference.id), HikingRouteAccess.isBlocked(routeID: id, server: server) { return id }
        if let id = UUID(uuidString: reference.versionId), HikingRouteAccess.isBlocked(versionID: id, server: server) { return id }
        return nil
    }

    private func revokeReference(_ routeID: UUID) {
        guard let current = publishedReference,
              UUID(uuidString: current.id) == routeID || UUID(uuidString: current.versionId) == routeID else { return }
        finishPendingWrite()
        // Never terminate the user's own activity if its public reference is withdrawn.
        do {
            try saveReference(recordID: nil, published: nil, reversed: false)
        } catch {
            // Even a temporarily locked store must not keep a revoked reference on screen.
            header?.publishedReference = nil
            header?.referenceReversed = false
            publishedReference = nil
        }
        referenceSegments = []
        locationMessage = phase == .recording ? L10n.ui("参考内容已不可用，正在继续记录。") : L10n.ui("参考内容已不可用。")
    }

    func selectReference(_ record: HikingSavedRecord?) {
        do { try applySavedReference(record) }
        catch { locationMessage = error.localizedDescription }
    }

    func applySavedReference(_ record: HikingSavedRecord?, reversed: Bool = false) throws {
        finishPendingWrite()
        guard let store, canShowActiveActivity else { throw TrackStoreError(message: L10n.ui("当前活动不可用。")) }
        if let record, try store.records(matching: record.id).isEmpty {
            throw TrackStoreError(message: L10n.ui("记录已删除或当前账号无权使用。"))
        }
        let path = try record.map { try store.segments(for: $0.id) } ?? []
        guard record == nil || HikingReferencePath.isUsable(path) else {
            throw TrackStoreError(message: L10n.ui("这次活动没有可连成路线的轨迹段。"))
        }
        let markers = try record.map { try store.waypoints(for: $0.id) } ?? []
        try saveReference(recordID: record?.id, published: nil, reversed: record != nil && reversed)
        referenceMarkers = markers.map { HikingReferenceMarker($0.title, at: $0.coordinate) }
        referenceSegments = HikingReferencePath.oriented(path, reversed: referenceReversed)
    }

    private func saveReference(recordID: String?, published: HikingPublishedReference?, reversed: Bool) throws {
        guard let store, canShowActiveActivity else { throw TrackStoreError(message: L10n.ui("当前活动不可用。")) }
        if var h = header {
            h.referenceID = recordID
            h.publishedReference = published
            h.referenceReversed = reversed
            h.seconds = elapsed
            try store.save(h, updateCheckpoint: phase == .recording, updateReference: true)
            header = h
        }
        referenceRecordID = recordID
        publishedReference = published
        referenceReversed = reversed
        if phase == .ready { preparedPlan = nil }
    }

    func reverseReference() throws {
        finishPendingWrite()
        guard mapReferenceID != nil else { throw TrackStoreError(message: L10n.ui("请先选择线路。")) }
        try saveReference(recordID: referenceRecordID, published: publishedReference, reversed: !referenceReversed)
        changingDirection = true
        defer { changingDirection = false }
        referenceSegments = HikingReferencePath.oriented(referenceSegments, reversed: true)
    }

    func selectPublishedReference(_ route: HikingPublishedRoute, reversed: Bool = false) -> Bool {
        guard canShowActiveActivity, route.geometryObject == nil, route.demo != true, let geometry = route.geometry,
              geometry.hasValidReferenceGeometry else { return false }
        // A private team track must never be resolved or broadcast as a public version.
        var selected = HikingPublishedReference(id: route.id, versionId: route.teamOnly == true ? "team-" + route.versionId : route.versionId,
                                                versionNo: route.versionNo, title: route.title, geometry: geometry,
                                                markers: route.waypoints?.compactMap { point in
                                                    point.location.map { HikingReferenceMarker(point.name, at: $0) }
                                                })
        #if DEBUG
        selected.elevationProfile = route.elevationProfile
        #endif
        do {
            try selectGPXReference(selected, reversed: reversed)
            return true
        } catch {
            storageError(error)
            return false
        }
    }

    func selectGPXReference(_ reference: HikingPublishedReference, reversed: Bool = false) throws {
        finishPendingWrite()
        if blockedReference(reference) != nil {
            throw HikingOfflineRouteError.unavailable
        }
        guard reference.geometry.hasValidReferenceGeometry else { throw TrackStoreError(message: L10n.ui("无法设置这条参考线路。")) }
        try saveReference(recordID: nil, published: reference, reversed: reversed)
        referenceMarkers = reference.markers ?? []
        referenceSegments = HikingReferencePath.oriented(reference.geometry.lines, reversed: reversed)
    }

    var recordingRouteName: String {
        if let publishedReference { return publishedReference.title }
        guard let record = records.first(where: { $0.id == referenceRecordID }) else { return L10n.ui("参考线路") }
        return record.activity + " · " + record.startedAt.formatted(.dateTime.month().day())
    }

    // The map and the chat dock also need to refresh when Core Location goes silent.
    private func scheduleReferenceExpiry() {
        referenceExpiry?.cancel()
        referenceExpiry = nil
        guard !referenceSegments.isEmpty, let stamp = location?.timestamp, !lostFix else { return }
        let delay = max(0, 12 + stamp.timeIntervalSinceNow)
        referenceExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled, let self, self.location?.timestamp == stamp else { return }
            self.lostFix = true
            self.referenceProgress = nil
        }
    }

    private var hasPreciseLocation: Bool {
        !lostFix && !needsLocationSettings && manager.accuracyAuthorization == .fullAccuracy
    }

    func photoWaypointFix(at now: Date = .now) -> CLLocation? {
        guard hasPreciseLocation else { return nil }
        return try? HikingWaypointFix.validated(location, at: now)
    }

    func reliableRecordingFix(at now: Date) -> CLLocation? {
        guard hasPreciseLocation,
              let location, (0...30).contains(location.horizontalAccuracy),
              (-2...12).contains(now.timeIntervalSince(location.timestamp)) else { return nil }
        return location
    }

    func recordingRouteOffCourse(at now: Date) -> Bool {
        guard phase == .recording, reliableRecordingFix(at: now) != nil,
              case .offRoute = deviationStatus else { return false }
        return true
    }

    var offRouteProjection: CLLocationCoordinate2D? {
        recordingRouteOffCourse(at: .now) ? referenceDeviation.nearest : nil
    }

    func recordingRouteProgress(at now: Date) -> HikingReferencePath.Progress? {
        guard phase == .recording, reliableRecordingFix(at: now) != nil, deviationStatus == .onRoute else { return nil }
        return referenceProgress
    }

    func recordingRouteMarker(at now: Date) -> HikingReferenceMarker? {
        recordingRouteProgress(at: now)?.marker
    }

    func continueFromGPX(_ imported: HikingTrackHeader) throws {
        guard phase == .ready, let store, let open = try store.unfinished(), open.id == imported.id else {
            throw TrackStoreError(message: L10n.ui("请先结束当前活动。"))
        }
        let path = try store.segments(for: open.id)
        let profile = try store.elevationProfile(for: open.id)
        let markers = try store.waypoints(for: open.id)
        clearSession()
        activity = open.activity
        header = open
        baselineSeconds = open.seconds
        segments = path
        pointCount = path.reduce(0) { $0 + $1.count }
        elevationProfile = profile
        waypoints = markers
        updateMetrics(open)
        phase = .paused
        locationMessage = L10n.ui("已保留导入的线路，继续记录将开启新轨迹段。")
    }

    func prepareForPlan(_ plan: HikingPlanRecordingContext, route: HikingPublishedRoute?, requireRoute: Bool = false) -> Bool {
        guard phase == .ready, store != nil else { return false }
        if let route, UUID(uuidString: route.versionId) == plan.versionID,
           selectPublishedReference(route) {
            preparedPlan = plan
            return true
        }
        guard !requireRoute else { return false }
        referenceRecordID = nil
        publishedReference = nil
        referenceSegments = []
        preparedPlan = plan
        return true
    }

    func clearPreparedPlan() {
        guard phase == .ready, preparedPlan != nil else { return }
        selectReference(nil)
    }

    @Published private(set) var unlocatedPhotoID: UUID?

    var unlocatedPhotoThumbnail: URL? {
        guard let header, let id = unlocatedPhotoID else { return nil }
        return store?.photoURL(id, recordID: header.id, thumbnail: true)
    }

    /// Freeze at shutter press, before decoding or writing the photo. A missing,
    /// stale, paused or uncommitted fix must never prevent saving the picture.
    func photoCapture(at time: Date) -> HikingPhotoCapture? {
        finishPendingWrite()
        guard let header, canResume, canShowActiveActivity else { return nil }
        var position: HikingPhotoCapture.Position?
        if phase == .recording, let store,
           let location = photoWaypointFix(at: time),
           let sample = try? HikingWaypointFix.validated(filter.previous, at: time),
           sample.timestamp <= time, location.distance(from: sample) <= 20,
           let segmentID = try? store.captureSegmentID(hike: header.id, segment: header.segment, sampledAt: sample.timestamp) {
            position = .init(segmentID: segmentID, offsetMM: Int((filter.photoOffsetMeters * 1_000).rounded()))
        }
        return .init(hike: header.id, capturedAt: time, position: position)
    }

    func saveUnlocatedPhoto(_ data: Data, capture: HikingPhotoCapture? = nil, markup: HikingPhotoMarkup? = nil, note: String = "") async throws {
        guard let store, let header, canResume, canShowActiveActivity else { throw HikingWaypointError.inactive }
        let id = UUID()
        guard let folder = store.photoFolder(for: header.id)?.appendingPathComponent(id.uuidString) else {
            throw HikingReviewError.unavailable
        }
        store.pendingPhotos.insert(id)
        defer { store.pendingPhotos.remove(id) }
        do {
            try await HikingReviewPhotos.write(data, into: folder)
            try markup?.write(to: folder.appendingPathComponent("edits"))
            if !note.isEmpty {
                try Data(note.utf8).write(to: folder.appendingPathComponent("caption.txt"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            guard self.header?.id == header.id, canResume, canShowActiveActivity else { throw HikingWaypointError.inactive }
            try store.appendUnlocatedPhoto(id, hike: header.id, capture: capture)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        unlocatedPhotoID = id
        livePhotoDidSave?()
    }

    func addWaypoint(title: String, note: String, symbol: String, location: CLLocation, photo: Data?, photoDigest: String? = nil, capture: HikingPhotoCapture? = nil, distanceAtCapture: Double? = nil, markup: HikingPhotoMarkup? = nil, additionalPhotos: [HikingWaypointAttachment] = []) throws {
        guard let store, let header, canResume, canShowActiveActivity else { throw HikingWaypointError.inactive }
        let point = try store.addWaypoint(to: header.id, title: title, note: note, symbol: symbol, location: location, photo: photo, photoDigest: photoDigest, capture: capture, distance: distanceAtCapture ?? distanceMeters, markup: markup, additionalPhotos: additionalPhotos)
        waypoints.append(point)
        if photo != nil { livePhotoDidSave?() }
    }

    func changeWaypoint(id: String, edits: (title: String, note: String)?) throws {
        guard let store, let header, canResume, canShowActiveActivity,
              let index = waypoints.firstIndex(where: { $0.id == id }) else { throw HikingWaypointError.inactive }
        try store.changeWaypoint(hike: header.id, id: id, edits: edits)
        if let edits {
            waypoints[index].title = edits.title
            waypoints[index].note = edits.note
        } else {
            waypoints.remove(at: index)
        }
    }

    func waypoints(for record: HikingSavedRecord) -> [HikingWaypoint] {
        do { try store?.requireVisibleRecord(record.id); return try store?.waypoints(for: record.id) ?? [] } catch { storageError(error); return [] }
    }

    func segments(for record: HikingSavedRecord) -> [[CLLocationCoordinate2D]] {
        do { try store?.requireVisibleRecord(record.id); return try store?.segments(for: record.id) ?? [] } catch { storageError(error); return [] }
    }

    @discardableResult func delete(_ record: HikingSavedRecord) -> Bool {
        guard let store else { return false }
        do {
            try store.delete(record.id)
            if let context = broadcast.context {
                crew(for: record.id, api: context.api)?.revoke()
            }
            if referenceRecordID == record.id {
                referenceRecordID = nil
                referenceSegments = []
                header?.referenceID = nil
            }
            records = try store.records()
            activitySyncDidChange?()
            return true
        } catch { storageError(error); return false }
    }

    /// A change of network authorization for the same person must not pause GPS.
    /// On a real account transition, drain the writer before hiding the draft.
    func bindActivityOwner(_ owner: Int64?) {
        guard let store else { records = []; return }
        if store.cloudVisibilityOwner != owner {
            cancelPendingWake()
            currentCrew?.invalidate()
            currentCrew = nil
            broadcast.stop()
            pending = nil
            if phase == .recording { pause() }
            records = []
            liveActivity.restore(nil)
            liveInteraction.endSession()
            // Never drop a failed batch. If storage is still unavailable keep
            // this in-memory draft locked until its owner can retry.
            if let current = header, canShowActiveActivity {
                do {
                    guard retryFailedBatch() else {
                        store.setCloudVisibility(owner: owner)
                        reloadVisibleRecords()
                        return
                    }
                    if current.pauseReason == .storageError, let header {
                        try store.save(header, counts: filter.pendingCounts, updateCheckpoint: false)
                    }
                } catch {
                    store.setCloudVisibility(owner: owner)
                    reloadVisibleRecords()
                    storageError(error)
                    return
                }
            } else if header != nil {
                store.setCloudVisibility(owner: owner)
                pendingRecovery = canShowActiveActivity
                reloadVisibleRecords()
                return
            }
            clearSession(finished: false)
            activity = "徒步"
            store.setCloudVisibility(owner: owner)
            do { try restoreDraft(from: store) }
            catch {
                clearSession(finished: false)
                storageError(error)
            }
        }
        reloadVisibleRecords()
    }

    func reloadVisibleRecords() {
        guard let store else { return }
        do { records = try store.records() } catch { records = []; storageError(error) }
    }

    private func checkpoint() {
        finishPendingWrite()
        guard phase == .recording, var h = header else { return }
        if let sync = recordingCrew, sync.active { sync.tick() }
        liveActivity.update(h, running: true, elapsed: elapsed, transition: false)
        guard elapsed - h.seconds >= 14 else { return }
        h.seconds = elapsed
        do { try store?.save(h); header = h } catch { pause(reason: .storageError); storageError(error) }
    }

    private func savePreferences() {
        finishPendingWrite()
        guard var h = header else { return }
        h.activity = activity
        h.referenceID = referenceRecordID
        h.seconds = elapsed
        do { try store?.save(h, updateCheckpoint: phase == .recording); header = h } catch { storageError(error) }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard monitoringHeading, newHeading.headingAccuracy >= 0 else { return }
        heading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard !usingTestTrack else { return }
        #if DEBUG
        guard debugPlayback == nil else { return }
        #endif
        finishPendingWrite()
        let now = Date()
        let usable = locations.filter {
            CLLocationCoordinate2DIsValid($0.coordinate) && $0.horizontalAccuracy >= 0 &&
            $0.timestamp <= now.addingTimeInterval(2)
        }.sorted { $0.timestamp < $1.timestamp }
        if phase == .recording && !recordingPermissions.canStart {
            pause(reason: .permissionDenied)
            return
        }
        if waitingForWake, let latest = usable.last { resumeOnWake(latest, now: now) }
        if let latest = usable.last, now.timeIntervalSince(latest.timestamp) < 30,
           location.map({ latest.timestamp >= $0.timestamp }) ?? true {
            if lostFix { lostFix = false }
            location = latest
            if phase == .recording { liveInteraction.team.updateLocation(latest) }
            referenceProgress = referencePath.progress(at: latest)
            scheduleReferenceExpiry()
            locationMessage = latest.horizontalAccuracy > 50 ? L10n.ui("定位精度较低，暂不写入轨迹。") : nil
        }
        guard phase == .recording, recordingPermissions.canStart, var h = header, let store else { return }
        if referenceDeviation.hasReference {
            for fix in usable where fix.timestamp >= acceptFrom {
                referenceDeviation.observe(fix, now: now, precise: manager.accuracyAuthorization == .fullAccuracy)
            }
            if deviationStatus != referenceDeviation.status { deviationStatus = referenceDeviation.status }
        }
        var candidate = filter
        let motion = motionSampler?.evidence(at: locations.map(\.timestamp)) ?? [:]
        let batch = candidate.ingest(locations, from: acceptFrom, now: now, header: &h, motion: motion)
        guard !batch.fixes.isEmpty || elapsed - h.seconds >= 15 else {
            filter = candidate
            journal?.record(locations, decisions: batch.decisions, segment: h.segment, outcome: "observed", at: now, motion: motion, runStart: acceptFrom)
            return
        }
        h.seconds = elapsed
        if let writer {
            let token = UUID()
            let samples = TrackSamples(id: h.id, fixes: batch.fixes, segmentReasons: batch.reasons,
                                       counts: candidate.pendingCounts)
            let update = HikingRecordingWriter.Update(samples: samples, meters: h.distance,
                ascent: h.ascent, descent: h.descent, seconds: h.seconds, moving: h.movingSeconds,
                segment: h.segment, checkpoint: now.timeIntervalSince1970)
            pendingWrite = (token, { [weak self] in
                self?.commitResult(h, candidate, batch, locations: locations, motion: motion, at: now) {
                    try writer.waitForCommit()
                }
            })
            writer.submit(update) { [weak self] in
                guard self?.pendingWrite?.id == token else { return }
                self?.finishPendingWrite()
            }
        } else {
            commitResult(h, candidate, batch, locations: locations, motion: motion, at: now) {
                try store.save(h, fixes: batch.fixes, segmentReasons: batch.reasons, counts: candidate.pendingCounts)
            }
        }
    }

    private func finishPendingWrite() {
        let write = pendingWrite
        pendingWrite = nil
        write?.complete()
    }

    private func commitResult(_ h: HikingTrackHeader, _ candidate: HikingFixFilter,
                              _ batch: HikingFixFilter.Batch, locations: [CLLocation],
                              motion: [Date: HikingMotionEvidence], at now: Date,
                              persist: () throws -> Void) {
        do {
            try persist()
            publish(h, candidate, batch)
            journal?.record(locations, decisions: batch.decisions, segment: h.segment, outcome: "committed", at: now, motion: motion, runStart: acceptFrom)
        } catch {
            failedBatch = (h, candidate, batch)
            journal?.record(locations, decisions: batch.decisions, segment: h.segment, outcome: "failed", at: now, motion: motion, runStart: acceptFrom)
            pause(reason: .storageError)
            storageError(error)
        }
    }

    private func publish(_ h: HikingTrackHeader, _ candidate: HikingFixFilter, _ batch: HikingFixFilter.Batch) {
        var existingSegment = filter.previous == nil ? nil : header?.segment
        for (segment, point) in batch.fixes {
            if segment != existingSegment || segments.isEmpty {
                segments.append([])
                existingSegment = segment
            }
            segments[segments.count - 1].append(point.coordinate)
            elevationProfile.append(point, segment: segment)
        }
        pointCount += batch.fixes.count
        if pointCount >= 140_000 || segments.count >= 3_600 {
            capacityNotice = L10n.ui("轨迹接近单文件同步上限，请适时结束保存并分次记录。")
        }
        header = h
        filter = candidate
        filter.acknowledgeCounts()
        updateMetrics(h)
        liveActivity.update(h, running: phase == .recording, elapsed: elapsed, transition: false)
    }

    private func retryFailedBatch() -> Bool {
        guard let (snapshot, candidate, batch) = failedBatch else { return true }
        guard let store, var h = header else { return false }
        h.distance = snapshot.distance
        h.ascent = snapshot.ascent
        h.descent = snapshot.descent
        h.movingSeconds = snapshot.movingSeconds
        h.segment = snapshot.segment
        do {
            try store.save(h, fixes: batch.fixes, segmentReasons: batch.reasons, counts: candidate.pendingCounts)
            publish(h, candidate, batch)
            journal?.record([], decisions: batch.decisions, segment: h.segment, outcome: "retried", at: Date())
            failedBatch = nil
            return true
        } catch {
            storageError(error)
            return false
        }
    }

    func clearDiagnostics() {
        recordsDiagnostics = false
        journal = nil
        if let id = header?.id, let store { HikingFixJournal.clear(in: store.directory, activity: id) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard !usingTestTrack else { return }
        if let cause = error as? CLError, cause.code == .denied {
            cancelPendingWake()
            permissionDenied()
            return
        }
        referenceExpiry?.cancel()
        lostFix = true
        locationMessage = L10n.ui("定位信号暂不可用，正在等待下一次定位。")
    }

    private func updateMetrics(_ h: HikingTrackHeader) {
        distanceMeters = h.distance
        ascentMeters = h.ascent
        descentMeters = h.descent
    }

    private func storageError(_ error: Error) {
        locationMessage = L10n.ui("本地轨迹存储失败：{1}", "\(error.localizedDescription)")
    }
}
