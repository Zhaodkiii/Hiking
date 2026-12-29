import Combine
import Foundation
import Network

@MainActor
final class NetworkPathMonitor: ObservableObject {
    enum CheckResult { case reachable, offline, restricted, inconclusive }

    @Published private(set) var hasEvaluatedPath = false
    @Published private(set) var isSatisfied = false
    @Published private(set) var hasReachedServer = false
    @Published private(set) var isChecking = false
    @Published private(set) var feedback: CheckResult?

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "hiking.network.path")
    private var didStart = false
    private var pathRevision = 0
    private let probe: () async -> CheckResult

    init(probe: @escaping () async -> CheckResult = { await NetworkPathMonitor.checkServer() }) {
        self.probe = probe
    }

    deinit { monitor.cancel() }

    func start() {
        guard !didStart else { return }
        didStart = true
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                self?.updatePath(connected: path.status == .satisfied)
            }
        }
        monitor.start(queue: queue)
    }

    func updatePath(connected: Bool) {
        pathRevision += 1
        hasEvaluatedPath = true
        isSatisfied = connected
        if connected { feedback = nil }
    }

    // Run independently of NWPathMonitor so pending wireless access cannot block the first request.
    func check(automatic: Bool = false) async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        feedback = nil
        let revision = pathRevision
        let start = ContinuousClock.now
        let result = await probe()
        if !automatic && result != .reachable {
            // Even immediate failures should give a repeated tap visible feedback.
            try? await Task.sleep(until: start + .milliseconds(350), clock: .continuous)
        }
        guard !Task.isCancelled else { return }
        if result == .reachable {
            if revision == pathRevision || isSatisfied {
                hasReachedServer = true
                updatePath(connected: true)
            } else if !isSatisfied && !automatic {
                feedback = .offline
            }
        } else if revision == pathRevision || !isSatisfied {
            if result == .restricted || result == .offline { updatePath(connected: false) }
            if !automatic || result == .restricted || result == .inconclusive { feedback = result }
        }
    }

    private static func checkServer() async -> CheckResult {
        let url = AppEnvironment.current.apiBaseURL.appending(path: "health/")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.httpShouldHandleCookies = false
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            // An HTTP error still proves connectivity. Service availability is handled separately.
            return response is HTTPURLResponse ? .reachable : .inconclusive
        } catch let error as URLError {
            switch error.code {
            case .dataNotAllowed, .internationalRoamingOff: return .restricted
            case .notConnectedToInternet: return .offline
            default: return .inconclusive
            }
        } catch {
            return .inconclusive
        }
    }
}
