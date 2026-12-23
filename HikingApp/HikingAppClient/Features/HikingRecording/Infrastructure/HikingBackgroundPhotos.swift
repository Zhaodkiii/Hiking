import Foundation
import UIKit

/// Reconnect to the same system-owned, file-based tasks after suspension or termination.
/// Only opaque task identifiers survive here. The durable source of truth is SQLite;
/// a lost HTTP response is reconciled by calling complete before repeating a PUT.
@MainActor
final class HikingBackgroundPhotos: NSObject, URLSessionTaskDelegate {
    static let shared = HikingBackgroundPhotos()
    nonisolated static let identifier = "hiking.activity.private-photos.v1"
    private var completions: [Int: CheckedContinuation<Void, Error>] = [:]
    private var finishEvents: (() -> Void)?
    private var deliveredEvents = false
    private var backgroundID: UIBackgroundTaskIdentifier = .invalid
    private var budgetTimer: Task<Void, Never>?
    var hasBackgroundBudget: Bool { backgroundID != .invalid }

    /// iOS may suspend the process immediately after delivery of the session events.
    /// Cover verification, revision and publication with one short, expiring assertion.
    private func beginBackgroundBudget() {
        guard backgroundID == .invalid, UIApplication.shared.applicationState != .active else { return }
        backgroundID = UIApplication.shared.beginBackgroundTask(withName: "Finish hiking photo upload") { [weak self] in
            Task { @MainActor in self?.endBackgroundBudget() }
        }
        guard backgroundID != .invalid else { return }
        budgetTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(22)) } catch { return }
            self?.endBackgroundBudget()
        }
    }

    func endBackgroundBudget() {
        budgetTimer?.cancel()
        budgetTimer = nil
        guard backgroundID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundID)
        backgroundID = .invalid
    }

    var needsReconciliation: (() -> Void)?
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.timeoutIntervalForResource = 600
        return URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
    }()

    func reconnect(completion: @escaping () -> Void) {
        beginBackgroundBudget()
        finishEvents = completion
        _ = session
        if deliveredEvents { finish() }
    }

    func put(_ request: URLRequest, file: URL, owner: Int64, id: UUID) async throws {
        let key = "\(owner)/\(id.uuidString)"
        let previous = await session.allTasks.first { $0.taskDescription == key && $0.state == .running }
        try Task.checkCancellation()
        let task = previous ?? session.uploadTask(with: request, fromFile: file)
        guard completions[task.taskIdentifier] == nil else { throw HikingOSSFileError.busy }
        task.taskDescription = key
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                completions[task.taskIdentifier] = continuation
                if task.state == .completed || task.state == .canceling {
                    // A reattached task may have completed between getAllTasks and registration.
                    completions.removeValue(forKey: task.taskIdentifier)?.resume(throwing: HikingOSSFileError.connectionInterrupted)
                } else if previous == nil {
                    task.resume()
                }
            }
        } onCancel: {
            task.cancel()
        }
    }

    func cancelOrphans(owner: Int64, validIDs: Set<UUID>) async {
        let tasks = await session.allTasks
        guard !Task.isCancelled else { return }
        for task in tasks where completions[task.taskIdentifier] == nil {
            guard let parts = task.taskDescription?.split(separator: "/"), parts.count == 2,
                  Int64(parts[0]) == owner, let id = UUID(uuidString: String(parts[1])),
                  validIDs.contains(id) else { task.cancel(); continue }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                                willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                                completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        Task { @MainActor in
            beginBackgroundBudget()
            guard let continuation = completions.removeValue(forKey: task.taskIdentifier) else {
                needsReconciliation?()
                return
            }
            do {
                if let error { throw error }
                guard let response = task.response else { throw HikingOSSFileError.badResponse }
                try HikingOSSFiles.check(response)
                continuation.resume()
            } catch { continuation.resume(throwing: error) }
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            deliveredEvents = true
            finish()
        }
    }

    private func finish() {
        guard let finishEvents else { return }
        self.finishEvents = nil
        deliveredEvents = false
        needsReconciliation?()
        finishEvents()
    }
}

final class HikingTransferAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == HikingBackgroundPhotos.identifier else { completionHandler(); return }
        HikingBackgroundPhotos.shared.reconnect(completion: completionHandler)
    }
}
