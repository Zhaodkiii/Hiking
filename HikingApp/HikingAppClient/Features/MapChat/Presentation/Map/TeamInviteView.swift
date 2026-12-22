import CoreImage.CIFilterBuiltins
import SwiftUI

nonisolated enum TeamInviteLink {
    static func string(_ code: String) -> String { "hiking://team/\(code)" }

    static func code(from url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "hiking", parts.host?.lowercased() == "team",
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil, parts.path.hasPrefix("/") else { return nil }
        return digits(String(parts.path.dropFirst()))
    }

    private static func digits(_ text: String) -> String? {
        text.count == 6 && text.allSatisfy { $0.isASCII && $0.isNumber } ? text : nil
    }

    static func extract(_ text: String) -> String? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let raw = digits(input) { return raw }
        if input.hasPrefix("hiking-team:") { return digits(String(input.dropFirst("hiking-team:".count))) }
        let links = input.split(whereSeparator: { $0.isWhitespace }).compactMap { token -> String? in
            guard token.lowercased().hasPrefix("hiking://"), let url = URL(string: String(token)) else { return nil }
            return code(from: url)
        }
        return links.count == 1 ? links.first : nil
    }
}

struct TeamInviteView: View {
    let session: TrailTeamSession
    let value: PlanLiveSnapshot
    @State private var problem: String?
    @State private var busy = false
    @State private var replacing = false
    @State private var revoking = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Text(value.title).font(.title2.bold())
                if value.isLeader {
                    TimelineView(.periodic(from: .now, by: 10)) { clock in
                        if let code = value.code, let expires = ChatDate.parse(value.codeExpiresAt), expires > clock.date {
                            VStack(spacing: 12) {
                                TeamQR(code: code).equatable()
                                Text(code).font(.largeTitle.monospacedDigit().bold()).tracking(4)
                                    .textSelection(.enabled).accessibilityLabel(code.map(String.init).joined(separator: " "))
                                    .accessibilityIdentifier("team.invite.code")
                                Text("队长同意后加入 · \(expires.formatted(date: .omitted, time: .shortened)) 前有效")
                                    .font(.subheadline).foregroundStyle(.secondary)
                                ShareLink(item: "邀请你加入「\(value.title)」\n\(TeamInviteLink.string(code))\n队伍码 \(code) · \(expires.formatted(date: .abbreviated, time: .shortened)) 前有效") {
                                    Label("分享邀请", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                                }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                                HStack(spacing: 30) {
                                    Button("换一个码") { replacing = true }
                                    Button("撤销邀请", role: .destructive) { revoking = true }
                                }.frame(minHeight: 44)
                            }
                        } else {
                            Text(value.code == nil ? "当前没有生效的队伍码" : "队伍码已过期").foregroundStyle(.secondary)
                            Button("获取队伍码") { act("refresh_code") }.buttonStyle(.borderedProminent)
                        }
                    }
                    if !value.requests.isEmpty {
                        Divider()
                        Text("申请加入 · \(value.requests.count)").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(value.requests) { request in
                            HStack {
                                Text(request.name)
                                Spacer()
                                Button("拒绝") { act("reject", id: request.id) }.buttonStyle(.bordered)
                                Button("同意") { act("approve", id: request.id) }.buttonStyle(.borderedProminent)
                                    .accessibilityIdentifier("team.approve.\(request.id)")
                            }
                        }
                    }
                } else {
                    Text("仅队长可发出邀请。").foregroundStyle(.secondary)
                }
            }.padding(24)
        }
        .disabled(busy)
        .navigationTitle("邀请队友")
        .overlay { if busy { ProgressView() } }
        .alert("更换后旧码将失效", isPresented: $replacing) {
            Button("更换") { act("refresh_code") }
            Button("取消", role: .cancel) {}
        }
        .alert("撤销后此码将失效", isPresented: $revoking) {
            Button("撤销邀请", role: .destructive) { act("revoke_code") }
            Button("取消", role: .cancel) {}
        }
        .teamProblem($problem)
    }

    private func act(_ action: String, id: String? = nil) {
        guard !busy, session.team?.id == value.id else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await session.act(action, targetId: id) }
            catch { problem = error.localizedDescription }
        }
    }
}

private struct TeamQR: View, Equatable {
    let code: String

    private var image: CGImage? {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(TeamInviteLink.string(code).utf8)
        guard let result = generator.outputImage else { return nil }
        return CIContext().createCGImage(result, from: result.extent)
    }

    var body: some View {
        if let image {
            Image(decorative: image, scale: 1)
                .interpolation(.none).resizable().scaledToFit()
                .frame(maxWidth: 204).padding(24)
                .background(.white, in: .rect(cornerRadius: 18))
                .accessibilityHidden(true)
        }
    }
}
