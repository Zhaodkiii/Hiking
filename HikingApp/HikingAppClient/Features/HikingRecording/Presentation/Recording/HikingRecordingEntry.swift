import SwiftUI

struct HikingRecordingEntry: View {
    @ObservedObject var session: HikingRecordingSession
    @Environment(\.hikingActivityCloudSync) private var cloudSync
    @Environment(\.hikingPlanningActions) private var planning
    let onOpen: () -> Void

    @Binding var library: Bool
    let librarySearch: String
    let openPreview: (HikingLibraryPreview) -> Void
    @Environment(\.destinationAPI) private var api
    var body: some View {
        VStack(spacing:0) {
            Picker("徒步记录",selection:$library) {
                Text("我的活动").tag(false)
                Text("我的线路").tag(true)
            }.pickerStyle(.segmented).padding(.horizontal,18).padding(.vertical,10)
            if library {
                HikingGPXLibraryView(session: session, onOpenRecording: onOpen, embeddedSearch: librarySearch,
                                     openPreview: openPreview)
                    .id(api?.accountID)
            } else { activities }
        }.background(Color(uiColor:.systemGroupedBackground))
    }
    private var activities: some View {
        List {
            Section {
                Button(action: onOpen) {
                    HStack(spacing: 16) {
                        Image(systemName: "figure.hiking")
                            .font(.title2.bold())
                            .frame(width: 48, height: 48)
                            .foregroundStyle(.black)
                            .background(Color(red: 0.57, green: 1, blue: 0.43), in: Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(session.canResume ? "返回当前活动" : "进入记录地图")
                                .font(.headline)
                            Text("离线可用")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("recording.enter")
            }
            Section {
                NavigationLink {
                    HikingHistoryView(session: session, onOpenRecording: onOpen)
                } label: {
                    Label("全部活动", systemImage: "clock.arrow.circlepath")
                }
                if let api = planning.api, api.accountID != nil {
                    NavigationLink {
                        HikingMyPlansView(api: api, onStart: planning.start, onSignIn: planning.signIn)
                    } label: {
                        Label("我的计划", systemImage: "calendar")
                    }
                }
                if let cloudSync {
                    NavigationLink {
                        HikingCloudSyncSettings(cloud: cloudSync)
                    } label: {
                        Label("徒步云同步", systemImage: "icloud")
                    }
                    .accessibilityIdentifier("hiking.sync.settings")
                }
                NavigationLink {
                    HikingLocationPrivacyView()
                } label: {
                    Label("定位与隐私", systemImage: "hand.raised")
                }
            }
            if let latest = session.records.first {
                Section("上次活动") {
                    NavigationLink {
                        HikingSavedActivityView(session: session, record: latest, onOpenRecording: onOpen)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(latest.activity).font(.headline)
                            Text(latest.startedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("history.latest")
                }
            }
        }
    }
}
