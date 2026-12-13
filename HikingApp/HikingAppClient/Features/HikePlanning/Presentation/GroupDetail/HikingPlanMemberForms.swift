import SwiftUI

struct HikingPlanApplicationForm: View {
    let api: DestinationAPI
    let plan: HikingPlan
    let refreshing: Bool
    let onSubmitted: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    @State private var agrees = false
    @State private var sending = false
    @State private var error: String?
    @State private var key = UUID().uuidString

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HikingPlanTripHeading(icon: "figure.hiking", eyebrow: plan.destinationName ?? "出发计划",
                                          title: plan.displayTitle,
                                          detail: HikingPlanMemberLabels.schedule(plan.startsAt, in: plan.timezone)
                                              + " 出发 · 第 \(plan.itineraryRevision) 版")
                }
                if let requirements = plan.requirements, !requirements.isEmpty {
                    Section("报名要求") { Text(requirements) }
                }
                if !refreshing {
                    Section("留言 · 选填") {
                        TextField("例如，说明相关经验或准备情况", text: $note, axis: .vertical)
                            .lineLimit(3...6)
                        Text("\(note.count)/300")
                            .font(.caption)
                            .foregroundStyle(note.count > 300 ? .red : .secondary)
                    }
                }
                Section {
                    Toggle("我已阅读行程与报名要求", isOn: $agrees)
                    if let error { Text(error).foregroundStyle(.red) }
                } footer: {
                    Text(plan.autoAccept == true ? "提交后直接加入队伍。" : "发起人同意后获得席位。集合详情会在加入后显示。")
                }
            }
            .scrollContentBackground(.hidden)
            .background(HikingHomeColor.paper)
            .tint(HikingHomeColor.ink)
            .navigationTitle(refreshing ? "更新报名" : "报名参加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(sending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sending ? "提交中…" : "提交") { Task { await submit() } }
                        .disabled(!agrees || note.count > 300 || sending)
                        .accessibilityIdentifier("hiking.plan.submitApplication")
                }
            }
        }
        .interactiveDismissDisabled(sending)
        .onChange(of: note) { key = UUID().uuidString }
    }

    private func submit() async {
        sending = true
        error = nil
        defer { sending = false }
        do {
            if refreshing {
                try await api.changePlanApplication(plan.id, action: "refresh", itineraryRevision: plan.itineraryRevision, key: key)
            } else {
                try await api.applyForPlan(plan.id, itineraryRevision: plan.itineraryRevision,
                                           note: note.trimmingCharacters(in: .whitespacesAndNewlines), key: key)
            }
            await onSubmitted()
            dismiss()
        } catch {
            self.error = HikingPlanMemberLabels.message(error)
            if case DestinationAPIError.http(409, _) = error { await onSubmitted() }
        }
    }
}

struct HikingPlanReportForm: View {
    let api: DestinationAPI
    let planID: String

    @Environment(\.dismiss) private var dismiss
    @State private var category = "other"
    @State private var detail = ""
    @State private var key = UUID().uuidString
    @State private var sending = false
    @State private var confirmed = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if confirmed {
                    Label("举报已提交", systemImage: "checkmark.circle")
                } else {
                    Section("举报原因") {
                        Picker("类型", selection: $category) {
                            Text("不安全的行程").tag("safety")
                            Text("垃圾内容").tag("spam")
                            Text("骚扰").tag("harassment")
                            Text("不实信息").tag("misleading")
                            Text("其他").tag("other")
                        }
                        TextField("补充情况", text: $detail, axis: .vertical).lineLimit(3...8)
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(HikingHomeColor.paper)
            .tint(HikingHomeColor.ink)
            .navigationTitle("举报计划")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(confirmed ? "完成" : "取消") { dismiss() }.disabled(sending)
                }
                if !confirmed {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(sending ? "提交中…" : "提交") { Task { await submit() } }
                            .disabled(sending || detail.count > 1000)
                    }
                }
            }
        }
        .interactiveDismissDisabled(sending)
        .onChange(of: category) { key = UUID().uuidString }
        .onChange(of: detail) { key = UUID().uuidString }
    }

    private func submit() async {
        sending = true
        error = nil
        defer { sending = false }
        do {
            try await api.submitPlanReport(planID, category: category, detail: detail, key: key)
            confirmed = true
        } catch {
            self.error = HikingPlanMemberLabels.message(error)
        }
    }
}
