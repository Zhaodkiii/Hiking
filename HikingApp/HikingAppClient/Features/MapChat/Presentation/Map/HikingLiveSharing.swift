import CoreLocation
import SwiftUI

/// Public rooms can only publish an approximate cell. Precise sharing stays inside a team.
struct HikingLiveSharing: View {
    let sharing: ChatPublicShare
    let allowed: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @State private var minutes = 0
    @State private var permission = CLLocationManager().authorizationStatus

    private var denied: Bool { permission == .denied || permission == .restricted }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("共享范围", selection: $minutes) {
                        Text("不共享").tag(0)
                        ForEach([15, 30, 60], id: \.self) { value in
                            Text("共享大致位置 · \(value) 分钟").tag(value)
                                .disabled(!allowed || denied)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } footer: {
                    Text("现场群聊成员（包括场外用户）可以看到你的头像和约 200–300 米的所在片区。进入全屏群聊时继续共享，退出现场或切到后台时停止。")
                }
                if denied {
                    Section("定位未开启") {
                        Text("仍可查看线路和聊天。")
                        Button("打开设置") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    }
                } else if !allowed {
                    Label("当前地点暂不支持位置共享", systemImage: "location.slash")
                }
            }
            .navigationTitle("共享我的位置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", role: .confirm) {
                        if minutes == 0 { sharing.stop() }
                        else if allowed && !denied && (sharing.request == nil || sharing.minutes != minutes) {
                            sharing.start(minutes: minutes)
                        }
                        dismiss()
                    }
                }
            }
        }
        .tint(Color.outingGreen)
        .onAppear { minutes = sharing.request == nil ? 0 : sharing.minutes }
        .onChange(of: phase) { _, value in
            if value == .active { permission = CLLocationManager().authorizationStatus }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
