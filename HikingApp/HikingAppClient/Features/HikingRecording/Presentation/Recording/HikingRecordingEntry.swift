import SwiftUI

struct HikingRecordingEntry: View {
    @ObservedObject var session: HikingRecordingSession
    let onOpen: () -> Void

    var body: some View {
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
                    Label("本地徒步记录", systemImage: "clock.arrow.circlepath")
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
