import SwiftUI

extension HikingRecordingSession {
    /// Prepare the recording screen without starting GPS or changing an existing activity.
    func prepareMapRecording(route: HikingPublishedRoute?,
                             load: (String) async throws -> HikingPublishedRoute) async throws {
        try Task.checkCancellation()
        guard !canResume else { return }
        guard let route else {
            if mapReferenceID != nil || chatPlanID != nil { try applySavedReference(nil) }
            return
        }
        let full = try await load(route.versionId)
        try Task.checkCancellation()
        guard !canResume else { return }
        guard full.id == route.id, full.versionId == route.versionId,
              selectPublishedReference(full) else {
            throw TrackStoreError(message: "无法使用这条参考线路，请检查版本、权限和本机空间。")
        }
    }
}

private extension EnvironmentValues {
    @Entry var recordingZoomSource: Binding<Namespace.ID?>? = nil
}

private enum RecordingZoomSource { case button }

private struct RecordingCover<Page: View>: ViewModifier {
    @Binding var isPresented: Bool
    let onDismiss: () -> Void
    @ViewBuilder let page: () -> Page
    @State private var source: Namespace.ID?

    func body(content: Content) -> some View {
        content
            .environment(\.recordingZoomSource, $source)
            // Capture the source when constructing the cover, including its first presentation.
            .fullScreenCover(isPresented: $isPresented, onDismiss: {
                // Keep the same source through the entire reverse transition.
                source = nil
                onDismiss()
            }) { [source] in
                page()
                    .interactiveDismissDisabled(source != nil)
                    .modifier(NativeZoomTransition(sourceID: RecordingZoomSource.button, namespace: source))
            }
    }
}

extension View {
    func recordingCover<Page: View>(isPresented: Binding<Bool>, onDismiss: @escaping () -> Void,
                                    @ViewBuilder content: @escaping () -> Page) -> some View {
        modifier(RecordingCover(isPresented: isPresented, onDismiss: onDismiss, page: content))
    }
}

struct LiveMapRecordingButton: View {
    let route: HikingPublishedRoute?
    let zoom: Namespace.ID
    @Environment(\.recordingZoomSource) private var zoomSource
    @EnvironmentObject private var session: HikingRecordingSession
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.placeOpenRecording) private var openRecording
    private enum Request { case current, free }
    @State private var request: Request?
    private var preparing: Bool { request != nil }
    @State private var failure: String?

    private var label: String {
        switch session.phase {
        case .recording: "返回徒步记录"
        case .paused: "查看已暂停的徒步记录"
        case .ready: route.map { "使用“\($0.title)”记录徒步" } ?? "自由记录徒步"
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
        .matchedTransitionSource(id: RecordingZoomSource.button, in: zoom) { source in
            source.clipShape(.rect(cornerRadius: 26, style: .circular))
        }
        .padding(.trailing, 11)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .task(id: request) {
            guard let request else { return }
            defer { self.request = nil }
            do {
                try await session.prepareMapRecording(route: request == .free ? nil : route) { version in
                    try await runtime.destinationAPI.routeForFollowing(versionID: version)
                }
                try Task.checkCancellation()
                zoomSource?.wrappedValue = zoom
                openRecording()
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
        .alert("无法准备徒步记录", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("重试") { request = .current }
            if route != nil {
                Button("自由记录") { request = .free }
            }
            Button("取消", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }
}
