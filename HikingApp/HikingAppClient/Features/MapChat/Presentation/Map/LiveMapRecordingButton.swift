import SwiftUI

extension HikingRecordingSession {
    /// Prepare the recording screen without starting GPS or changing an existing activity.
    func prepareMapRecording(route: HikingPublishedRoute?, planID: String? = nil,
                             load: (String) async throws -> HikingPublishedRoute) async throws {
        try Task.checkCancellation()
        guard !canResume else { return }
        let plan = planID.flatMap(UUID.init(uuidString:))
        guard planID == nil || plan != nil else { throw ChatFailure.protocolMismatch }
        guard let route else {
            if let plan {
                guard prepareForPlan(.init(planID: plan, versionID: nil), route: nil) else {
                    throw TrackStoreError(message: L10n.ui("请先结束当前活动，或检查本机记录库是否可用。"))
                }
                return
            }
            if mapReferenceID != nil || chatPlanID != nil { try applySavedReference(nil) }
            return
        }
        let full = try await load(route.versionId)
        try Task.checkCancellation()
        guard !canResume else { return }
        let invalidRoute = TrackStoreError(message: L10n.ui("无法使用这条参考线路，请检查版本、权限和本机空间。"))
        guard full.id == route.id, full.versionId == route.versionId else { throw invalidRoute }
        let selected: Bool
        if let plan {
            guard let version = UUID(uuidString: full.versionId) else { throw ChatFailure.protocolMismatch }
            selected = prepareForPlan(.init(planID: plan, versionID: version), route: full, requireRoute: true)
        } else {
            selected = selectPublishedReference(full)
        }
        guard selected else { throw invalidRoute }
    }
}

struct LiveMapRecordingButton: View {
    let route: HikingPublishedRoute?
    var channel: RecordingLiveSession.EntryChannel?
    var commentsEnabled = true
    @EnvironmentObject private var session: HikingRecordingSession
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.placeOpenRecording) private var openRecording
    private enum Request { case current, free }
    @State private var request: Request?
    private var preparing: Bool { request != nil }
    @State private var failure: String?

    private var label: String {
        switch session.phase {
        case .recording: L10n.ui("返回徒步记录")
        case .paused: L10n.ui("查看已暂停的徒步记录")
        case .ready: route.map { L10n.ui("使用“{1}”记录徒步", "\($0.title)") } ?? L10n.ui("自由记录徒步")
        }
    }

    var body: some View {
        Button { request = .current } label: {
            Group {
                if preparing {
                    ProgressView().tint(Color.outingGreen)
                } else {
                    Image(systemName: "figure.hiking")
                        .font(.system(size: 25, weight: .semibold))
                        .foregroundStyle(session.canResume ? Color.white : Color(red: 0.02, green: 0.25, blue: 0.14))
                }
            }
            .frame(width: 52, height: 52)
            .background(session.canResume ? Color.outingGreen : Color(red: 0.57, green: 1, blue: 0.43), in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.85), lineWidth: 1))
            .overlay(alignment: .topTrailing) {
                if session.canResume {
                    Circle().fill(session.phase == .paused ? Color.orange : Color.red)
                        .frame(width: 12, height: 12)
                        .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                        .padding(2)
                }
            }
            .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(preparing)
        .accessibilityLabel(label)
        .accessibilityIdentifier("live.recordHike")
        .padding(.trailing, 11)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .task(id: request) {
            guard let request else { return }
            defer { self.request = nil }
            do {
                let account = runtime.destinationAPI.accountID
                let planID: String?
                if case .team(let id) = channel { planID = id } else { planID = nil }
                try await session.prepareMapRecording(route: request == .free ? nil : route, planID: planID) { version in
                    if planID != nil {
                        return try await TrailTeamSession.verifiedRoute(version, destinationID: route?.destinationId,
                                                                         api: runtime.destinationAPI)
                    }
                    return try await runtime.destinationAPI.routeForFollowing(versionID: version)
                }
                try Task.checkCancellation()
                guard account == runtime.destinationAPI.accountID else { throw CancellationError() }
                let live = session.liveInteraction
                if !session.canResume, let channel, let account {
                    live.mapEntry = .init(account: account, channel: channel, comments: commentsEnabled)
                } else if session.canResume, !live.joined, runtime.activeRoom != nil {
                    // Release the hidden page so the current recording can restore its own channel.
                    runtime.close()
                }
                openRecording()
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
        .alert(L10n.ui("无法准备徒步记录"), isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button(L10n.ui("重试")) { request = .current }
            if route != nil {
                Button(L10n.ui("自由记录")) { request = .free }
            }
            Button(L10n.ui("取消"), role: .cancel) {}
        } message: { Text(failure ?? "") }
    }
}
