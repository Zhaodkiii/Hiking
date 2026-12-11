import Combine
import CoreLocation
import Foundation

enum TrailPhase { case ready, recording, paused }

@MainActor
final class HikingRecordingSession: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    @Published private(set) var phase: TrailPhase = .ready
    @Published var activity = "徒步" { didSet { savePreferences() } }
    @Published private(set) var publishedReference: HikingPublishedReference?
    var mapReferenceID: String? { publishedReference?.versionId ?? referenceRecordID }
    @Published private(set) var referenceRecordID: String?
    @Published private(set) var referenceSegments: [[CLLocationCoordinate2D]] = [] {
        didSet {
            referenceDeviation = HikingReferenceDeviation(segments: referenceSegments)
            deviationStatus = referenceDeviation.hasReference ? .waiting : nil
        }
    }
    @Published private(set) var deviationStatus: HikingReferenceDeviation.Status?
    @Published private(set) var waypoints: [HikingWaypoint] = []
    @Published private(set) var records: [HikingSavedRecord] = []
    @Published private(set) var location: CLLocation?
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
            guard let state = try store.syncActivityState(recordID: header.id) else { return true }
            return store.isCloudVisible(to: state.ownerID)
        } catch { return false }
    }
    var lastActivity: String? {
        records.first.map { "\($0.activity) · \($0.seconds / 60) 分 \($0.seconds % 60) 秒" }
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
    private var header: HikingTrackHeader?
    private var preparedPlan: HikingPlanRecordingContext?
    private var runStart: ContinuousClock.Instant?
    private var baselineSeconds = 0.0
    private var acceptFrom = Date.distantFuture
    @Published private(set) var recoveredCheckpoint: Date?
    var needsLocationSettings: Bool { [.denied, .restricted].contains(manager.authorizationStatus) }
    private var referenceDeviation = HikingReferenceDeviation()
    private var lastReliableFix: CLLocation?
    private var previous: CLLocation?
    private var altitudeAnchor: Double?
    private var checkpointTask: Task<Void, Never>?
    private var pending: Request?
    private enum Request { case map, start, resume }

    private var elapsed: Double {
        guard let runStart else { return baselineSeconds }
        let d = runStart.duration(to: .now).components
        return baselineSeconds + Double(d.seconds) + Double(d.attoseconds) * 1e-18
    }

    init(locationManager: CLLocationManager = CLLocationManager(), storeDirectory: URL? = nil) {
        manager = locationManager
        liveActivity = HikingLiveActivityCoordinator(enabled: storeDirectory == nil)
        super.init()
        manager.delegate = self
        manager.activityType = .fitness
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
        do {
            let database = try HikingTrackStore(directory: storeDirectory)
            store = database
            records = try database.records()
            if let open = try database.unfinished() {
                activity = open.activity
                publishedReference = open.publishedReference
                referenceSegments = open.publishedReference?.geometry.lines ?? []
                referenceRecordID = open.referenceID
                if let ref = open.referenceID { referenceSegments = try database.segments(for: ref) }
                segments = try database.segments(for: open.id)
                elevationProfile = try database.elevationProfile(for: open.id)
                waypoints = try database.waypoints(for: open.id)
                recoveredCheckpoint = try database.lastCheckpoint(for: open.id)
                header = open
                baselineSeconds = open.seconds
                updateMetrics(open)
                phase = .paused
                locationMessage = "上次活动已恢复。继续记录将开启新轨迹段。"
            }
            liveActivity.restore(header)
        } catch { store = nil; storageError(error) }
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
        let authorized = [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus)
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
        guard !monitoringLocation, pending == nil else { return }
        request(.map)
    }

    func start() { guard phase == .ready else { return }; request(.start) }
    func resume() { guard phase == .paused else { return }; request(.resume) }

    private func request(_ action: Request) {
        guard store != nil || action == .map else { locationMessage = "本地轨迹库无法打开，请检查可用空间并重新打开应用。"; return }
        pending = action
        switch manager.authorizationStatus {
        case .notDetermined:
            locationMessage = "请允许定位，以显示位置和记录轨迹。"
            manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse: activateRequest()
        default: permissionDenied()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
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
        if phase == .recording { pause() }
        location = nil
        updateLocationMonitoring()
        locationMessage = "定位权限不可用。请在系统设置中为 Hiking 开启使用期间定位。"
    }

    private func activateRequest() {
        guard let action = pending else { return }
        pending = nil
        locationMessage = manager.accuracyAuthorization == .reducedAccuracy
            ? "当前只允许大致位置。请在系统设置中开启精确位置以记录步道。" : "等待定位信号…"
        if action == .map {
            if mapVisible { updateLocationMonitoring() }
            else { manager.requestLocation() }
            return
        }
        guard let store else { return }
        var h = header ?? HikingTrackHeader(activity: activity, referenceID: referenceRecordID,
                                            publishedReference: publishedReference, plan: preparedPlan)
        if action == .resume { h.segment += 1 }
        do {
            try store.save(h, updateReference: action == .start)
            if action == .start { preparedPlan = nil; segments = []; baselineSeconds = 0; updateMetrics(h) }
            recoveredCheckpoint = nil
            header = h
            lastReliableFix = nil
            previous = nil
            altitudeAnchor = nil
            runStart = .now
            acceptFrom = Date()
            referenceDeviation.resetObservations()
            deviationStatus = referenceDeviation.hasReference ? .waiting : nil
            phase = .recording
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

    func pause() {
        pending = nil
        guard phase == .recording, var h = header else { return }
        baselineSeconds = elapsed
        runStart = nil
        checkpointTask?.cancel()
        checkpointTask = nil
        #if !targetEnvironment(macCatalyst)
        manager.allowsBackgroundLocationUpdates = false
        #endif
        phase = .paused
        updateLocationMonitoring()
        h.seconds = baselineSeconds
        liveActivity.update(h, running: false, elapsed: baselineSeconds, transition: true)
        header = h
        do { try store?.save(h) } catch { storageError(error) }
    }

    @discardableResult func finish(atLastCheckpoint: Bool = false) -> HikingSavedRecord? {
        guard phase == .paused, canShowActiveActivity, var h = header, let store else { return nil }
        h.seconds = baselineSeconds
        h.activity = activity
        h.endedAt = atLastCheckpoint ? recoveredCheckpoint ?? Date() : Date()
        do {
            try store.save(h)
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
        } catch { storageError(error); return nil }
    }

    func discardUntrackedActivity() -> Bool {
        guard phase == .paused, segments.isEmpty, let header, let store else { return false }
        do {
            try store.delete(header.id, discardUntracked: true)
            liveActivity.finish(header)
            clearSession()
            return true
        } catch { storageError(error); return false }
    }

    private func clearSession() {
        pending = nil
        preparedPlan = nil
        recoveredCheckpoint = nil
        lastReliableFix = nil
        header = nil
        baselineSeconds = 0
        phase = .ready
        previous = nil
        altitudeAnchor = nil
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

    func selectReference(_ record: HikingSavedRecord?) {
        guard let store else { return }
        do {
            let path = try record.map { try store.segments(for: $0.id) } ?? []
            if record != nil && !path.contains(where: { $0.count >= 2 }) {
                locationMessage = "这次活动没有可连成路线的轨迹段。"
                return
            }
            if var h = header {
                h.referenceID = record?.id
                h.publishedReference = nil
                h.seconds = elapsed
                try store.save(h, updateCheckpoint: phase == .recording, updateReference: true)
                header = h
            }
            referenceSegments = path
            referenceRecordID = record?.id
            publishedReference = nil
            if phase == .ready { preparedPlan = nil }
        } catch { storageError(error) }
    }

    func selectPublishedReference(_ route: HikingPublishedRoute) -> Bool {
        guard canShowActiveActivity, let store, route.demo != true, let geometry = route.geometry,
              geometry.lines.contains(where: { $0.count >= 2 }) else { return false }
        let selected = HikingPublishedReference(id: route.id, versionId: route.versionId,
                                                versionNo: route.versionNo, title: route.title, geometry: geometry)
        do {
            if var h = header {
                h.referenceID = nil
                h.publishedReference = selected
                h.seconds = elapsed
                try store.save(h, updateCheckpoint: phase == .recording, updateReference: true)
                header = h
            }
            referenceRecordID = nil
            publishedReference = selected
            referenceSegments = geometry.lines
            if phase == .ready { preparedPlan = nil }
            return true
        } catch {
            storageError(error)
            return false
        }
    }

    func prepareForPlan(_ plan: HikingPlanRecordingContext, route: HikingPublishedRoute?) -> Bool {
        guard phase == .ready, store != nil else { return false }
        if let route, UUID(uuidString: route.versionId) == plan.versionID,
           selectPublishedReference(route) {
            preparedPlan = plan
            return true
        }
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

    func addWaypoint(title: String, note: String, symbol: String, location: CLLocation, photo: Data?) throws {
        guard let store, let header, canResume else { throw HikingWaypointError.inactive }
        let point = try store.addWaypoint(to: header.id, title: title, note: note, symbol: symbol, location: location, photo: photo)
        waypoints.append(point)
    }

    func waypoints(for record: HikingSavedRecord) -> [HikingWaypoint] {
        do { return try store?.waypoints(for: record.id) ?? [] } catch { storageError(error); return [] }
    }

    func segments(for record: HikingSavedRecord) -> [[CLLocationCoordinate2D]] {
        do { return try store?.segments(for: record.id) ?? [] } catch { storageError(error); return [] }
    }

    @discardableResult func delete(_ record: HikingSavedRecord) -> Bool {
        guard let store else { return false }
        do {
            try store.delete(record.id)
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

    func reloadVisibleRecords() {
        guard let store else { return }
        do { records = try store.records() } catch { storageError(error) }
    }

    private func checkpoint() {
        guard var h = header else { return }
        liveActivity.update(h, running: true, elapsed: elapsed, transition: false)
        guard elapsed - h.seconds >= 14 else { return }
        h.seconds = elapsed
        do { try store?.save(h); header = h } catch { pause(); storageError(error) }
    }

    private func savePreferences() {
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
        let now = Date()
        let usable = locations.filter {
            CLLocationCoordinate2DIsValid($0.coordinate) && $0.horizontalAccuracy >= 0 &&
            $0.timestamp <= now.addingTimeInterval(2)
        }.sorted { $0.timestamp < $1.timestamp }
        if let latest = usable.last, now.timeIntervalSince(latest.timestamp) < 30,
           location.map({ latest.timestamp >= $0.timestamp }) ?? true {
            location = latest
            locationMessage = latest.horizontalAccuracy > 50 ? "定位精度较低，暂不写入轨迹。" : nil
        }
        guard phase == .recording, var h = header, let store else { return }
        if referenceDeviation.hasReference {
            for fix in usable where fix.timestamp >= acceptFrom {
                referenceDeviation.observe(fix, now: now, precise: manager.accuracyAuthorization == .fullAccuracy)
            }
            if deviationStatus != referenceDeviation.status { deviationStatus = referenceDeviation.status }
        }
        var observation = lastReliableFix
        var last = previous
        var anchor = altitudeAnchor
        var accepted: [(Int, CLLocation)] = []
        for point in usable where point.timestamp >= acceptFrom && point.horizontalAccuracy <= 50 {
            if let observation, point.timestamp <= observation.timestamp { continue }
            let observedInterval = observation.map { point.timestamp.timeIntervalSince($0.timestamp) }
            observation = point
            if let last {
                let dt = point.timestamp.timeIntervalSince(last.timestamp)
                guard dt > 0 else { continue }
                let delta = point.distance(from: last)
                if dt > 120 {
                    h.segment += 1
                    anchor = nil
                } else {
                    // Small jitter from stationary fixes must not accumulate into walking distance.
                    let noise = max(3, min(12, min(last.horizontalAccuracy, point.horizontalAccuracy) * 0.5))
                    guard delta >= noise, delta / dt < 15 else { continue }
                    h.distance += delta
                    if let observedInterval, observedInterval <= 30, delta / dt >= 0.3, h.movingSeconds != nil {
                        h.movingSeconds? += observedInterval
                    }
                }
            }
            if point.verticalAccuracy >= 0, point.verticalAccuracy <= 15 {
                if let base = anchor {
                    let change = point.altitude - base
                    if abs(change) >= 3 {
                        h.ascent += max(change, 0)
                        h.descent += max(-change, 0)
                        anchor = point.altitude
                    }
                } else { anchor = point.altitude }
            }
            accepted.append((h.segment, point))
            last = point
        }
        // Keep a bounded recovery checkpoint even during periods with stationary or rejected fixes.
        lastReliableFix = observation
        guard !accepted.isEmpty || elapsed - h.seconds >= 15 else { return }
        h.seconds = elapsed
        do {
            try store.save(h, fixes: accepted)
            var existingSegment: Int? = previous == nil ? nil : header?.segment
            for (segment, point) in accepted {
                if segment != existingSegment || segments.isEmpty { segments.append([]); existingSegment = segment }
                segments[segments.count - 1].append(point.coordinate)
                elevationProfile.append(point, segment: segment)
            }
            header = h
            previous = last
            altitudeAnchor = anchor
            updateMetrics(h)
            liveActivity.update(h, running: true, elapsed: elapsed, transition: false)
        } catch {
            pause()
            storageError(error)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let cause = error as? CLError, cause.code == .denied { permissionDenied(); return }
        locationMessage = "定位信号暂不可用，正在等待下一次定位。"
    }

    private func updateMetrics(_ h: HikingTrackHeader) {
        distanceMeters = h.distance
        ascentMeters = h.ascent
        descentMeters = h.descent
    }

    private func storageError(_ error: Error) {
        locationMessage = "本地轨迹存储失败：\(error.localizedDescription)"
    }
}
