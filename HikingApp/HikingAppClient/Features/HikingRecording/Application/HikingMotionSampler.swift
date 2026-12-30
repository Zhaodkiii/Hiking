import Combine
import CoreMotion
import Foundation

/// Keep a short history for delayed GPS batches. Never apply a future sensor
/// reading to an earlier fix, or treat unavailable steps as zero steps.
struct HikingMotionTimeline {
    let start: Date
    private var steps: [(Date, Int)] = []
    private var heights: [(Date, Double)] = []

    init(start: Date) { self.start = start }

    mutating func record(steps count: Int, at date: Date) {
        guard date >= start, count >= 0 else { return }
        if let last = steps.last, date <= last.0 || count < last.1 { return }
        steps.append((date, count))
        if steps.count > 120 { steps.removeFirst() }
    }

    mutating func record(relativeAltitude value: Double, at date: Date) {
        guard date >= start, value.isFinite, date > (heights.last?.0 ?? .distantPast) else { return }
        heights.append((date, value))
        if heights.count > 120 { heights.removeFirst() }
    }

    func evidence(at date: Date) -> HikingMotionEvidence? {
        let count = steps.last { (0...3).contains(date.timeIntervalSince($0.0)) }?.1
        let height = heights.last { (0...2).contains(date.timeIntervalSince($0.0)) }?.1
        guard count != nil || height != nil else { return nil }
        return HikingMotionEvidence(steps: count, relativeAltitude: height)
    }
}

/// Each run owns separate sensors and buffers. Late callbacks from the previous
/// run cannot cross pause, permission loss, storage failure or an account change.
@MainActor
final class HikingMotionSampler {
    private var timeline: HikingMotionTimeline
    #if os(iOS) && !targetEnvironment(macCatalyst)
    private let pedometer = CMPedometer()
    private let altimeter = CMAltimeter()
    #endif

    init(start: Date) {
        timeline = HikingMotionTimeline(start: start)
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if CMPedometer.isStepCountingAvailable(), Self.canStart(CMPedometer.authorizationStatus()) {
            // Core Motion delivers steps on its own queue. Keep the callback off MainActor.
            pedometer.startUpdates(from: start) { @Sendable [weak self] data, error in
                guard error == nil, let data else { return }
                let count = data.numberOfSteps.intValue
                let date = data.endDate
                Task { @MainActor [weak self] in
                    self?.timeline.record(steps: count, at: date)
                }
            }
        }
        if CMAltimeter.isRelativeAltitudeAvailable(), Self.canStart(CMAltimeter.authorizationStatus()) {
            altimeter.startRelativeAltitudeUpdates(to: .main, withHandler: Self.altitudeHandler { [weak self] height, date in
                self?.timeline.record(relativeAltitude: height, at: date)
            })
        }
        #endif
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    // Core Motion may deliver a denial on com.apple.CoreMotion.tcc even
    // when .main was requested. Only hop to MainActor for valid samples.
    nonisolated static func altitudeHandler(
        _ receive: @escaping @MainActor @Sendable (Double, Date) -> Void
    ) -> @Sendable (CMAltitudeData?, Error?) -> Void {
        { data, error in
            guard error == nil, let data else { return }
            let height = data.relativeAltitude.doubleValue
            let date = Date().addingTimeInterval(data.timestamp - ProcessInfo.processInfo.systemUptime)
            Task { @MainActor in receive(height, date) }
        }
    }

    static func canStart(_ status: CMAuthorizationStatus) -> Bool {
        status == .authorized
    }

    isolated deinit {
        pedometer.stopUpdates()
        altimeter.stopRelativeAltitudeUpdates()
    }
    #endif

    func evidence(at dates: [Date]) -> [Date: HikingMotionEvidence] {
        var result: [Date: HikingMotionEvidence] = [:]
        for date in dates {
            result[date] = timeline.evidence(at: date)
        }
        return result
    }
}

/// Permission requests belong to the explicit button, never the recording timer.
@MainActor
final class RecordingMotionAccess: ObservableObject {
    enum Status { case unavailable, requestable, denied, allowed }
    private let readStatus: @MainActor () -> Status
    var status: Status { readStatus() }
    var permitsRecording: Bool { status == .allowed || status == .unavailable }
    var onRefresh: (() -> Void)?

    init(readStatus: @escaping @MainActor () -> Status = RecordingMotionAccess.systemStatus) {
        self.readStatus = readStatus
    }
    func refresh() {
        if status != .requestable { stop() }
        objectWillChange.send()
        onRefresh?()
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    private let pedometer = CMPedometer()
    private let altimeter = CMAltimeter()
    private var requesting = false

    static func systemStatus() -> Status {
        let grant: CMAuthorizationStatus
        if CMPedometer.isStepCountingAvailable() {
            grant = CMPedometer.authorizationStatus()
        } else if CMAltimeter.isRelativeAltitudeAvailable() {
            grant = CMAltimeter.authorizationStatus()
        } else { return .unavailable }
        switch grant {
        case .authorized: return .allowed
        case .notDetermined: return .requestable
        case .denied, .restricted: return .denied
        @unknown default: return .denied
        }
    }

    func request() {
        guard !requesting, status == .requestable else { return }
        requesting = true
        // Discard the probe. The recording session owns all actual samples.
        let done: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in
                self?.stop()
                self?.refresh()
            }
        }
        if CMPedometer.isStepCountingAvailable() {
            pedometer.startUpdates(from: Date()) { @Sendable _, _ in done() }
        } else {
            altimeter.startRelativeAltitudeUpdates(to: .main) { @Sendable _, _ in done() }
        }
    }

    func stop() {
        guard requesting else { return }
        requesting = false
        pedometer.stopUpdates()
        altimeter.stopRelativeAltitudeUpdates()
    }
    #else
    func request() {}
    static func systemStatus() -> Status { .unavailable }
    func stop() {}
    #endif
}
