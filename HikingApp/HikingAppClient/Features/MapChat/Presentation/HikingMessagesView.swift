import SwiftUI

struct HikingMessagesView: View {
    let planning: HikingPlanningActions
    let signIn: () -> Void

    private enum Category: String, CaseIterable {
        case all = "全部", destination = "地点", team = "队伍", direct = "私聊"

        var title: String {
            switch self {
            case .all: "暂无对话"
            case .destination: "暂无地点群聊"
            case .team: "暂无队伍群聊"
            case .direct: "暂无私聊"
            }
        }
    }

    @State private var category = Category.all

    var body: some View {
        List {
            if let api = planning.api, api.accountID != nil {
                Section {
                    NavigationLink {
                        HikingPlanNoticesView(api: api, onStart: planning.start, onSignIn: signIn)
                    } label: {
                        Label("行程通知", systemImage: "bell")
                    }
                    .accessibilityIdentifier("messages.planNotices")
                }
                Section {
                    Picker("会话类型", selection: $category) {
                        ForEach(Category.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowSeparator(.hidden)
                    ContentUnavailableView(category.title, systemImage: "bubble.left.and.bubble.right",
                                           description: Text("聊天服务尚未开放"))
                }
            } else {
                ContentUnavailableView {
                    Label("登录后查看消息", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text("查看行程通知和同行申请进展。")
                } actions: {
                    Button("登录", action: signIn).buttonStyle(.borderedProminent)
                }
            }
        }
        .navigationTitle("消息")
        .navigationBarTitleDisplayMode(.large)
        .accessibilityIdentifier("messages.inbox")
    }
}
