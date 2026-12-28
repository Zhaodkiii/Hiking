import Vision
import AVFoundation
import SwiftUI
import VisionKit

struct TeamEntranceView: View {
    let session: TrailTeamSession
    let enter: (String) async throws -> Void
    let prefilledCode: String?
    let create: () -> Void
    let completed: () -> Void
    var recordingMode = true
    @Environment(ChatRuntime.self) private var runtime
    @State private var busy = false
    @State private var failure: String?
    @State private var directoryError: String?
    @State private var scanner = false
    @State private var cameraProblem = false
    @Environment(\.openURL) private var openURL
    @State private var codeInput = false
    @State private var code = ""
    @State private var switching = false
    @State private var openedCode: String?
    @State private var pendingAction: (() -> Void)?

    var live: RecordingLiveSession? = nil
    @State private var nearby = false
    @State private var inspecting: NearbyTeam?
    @Environment(\.dismiss) private var dismiss
    @State private var closing = false

    private var plans: [PlanLiveSnapshot] {
        guard live != nil, let current = session.team,
              !session.items.contains(where: { $0.id == current.id }) else { return session.items }
        return [current] + session.items
    }

    var body: some View {
        VStack(spacing: 10) {
            if let live {
                HStack(spacing: 2) {
                    Text(live.teamOnMap ? "切换队伍" : "加入队伍").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if !live.explicitlyOff {
                        Menu {
                            Button("关闭全部互动", systemImage: "power", role: .destructive) { closing = true }
                        } label: { TeamPanelIcon(symbol: "ellipsis") }
                        .accessibilityLabel("更多互动操作")
                    }
                    Button { dismiss() } label: { TeamPanelIcon(symbol: "xmark") }
                        .accessibilityLabel(live.teamOnMap ? "返回队伍" : "关闭").accessibilityIdentifier("team.panel.close")
                }.padding(.top, 22).confirmInteractionOff(live, isPresented: $closing)
                Picker("队伍来源", selection: $nearby) {
                    Text("我的计划").tag(false)
                    Text("附近队伍").tag(true)
                }.pickerStyle(.segmented)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    if nearby, let live {
                        TeamDiscoveryToggle(live: live).padding(.vertical, 10)
                        if live.discoverTeams {
                            if session.nearby.isEmpty {
                                Text(session.nearbyStatus).foregroundStyle(.secondary).padding(.vertical, 24)
                            }
                            ForEach(session.nearby) { item in
                                Divider()
                                Button { inspecting = item } label: {
                                    entry(item.title, "\(item.leaderName) · \(item.count)/\(item.maxPeople) 人", item.pending ? "已申请" : "查看")
                                }.buttonStyle(.plain)
                            }
                        }
                    } else {
                        ForEach(plans) { item in
                            Button { open(item.id) } label: {
                                entry(item.title, [item.departureLabel, "\(item.members.count)/\(item.maxPeople) 人",
                                    item.requests.isEmpty ? "" : "\(item.requests.count) 条申请"]
                                    .filter { !$0.isEmpty }.joined(separator: "　·　"),
                                      live?.teamOnMap == true && session.team?.id == item.id ? "当前" : "进入")
                            }.buttonStyle(.plain).accessibilityIdentifier("team.enter.\(item.id)")
                            if item.id != plans.last?.id { Divider().padding(.leading, 58) }
                        }
                        if let directoryError {
                            Text(directoryError).font(.footnote).foregroundStyle(.secondary)
                            Button("重新加载") { Task { await load() } }.frame(minHeight: 44)
                        } else if plans.isEmpty {
                            ContentUnavailableView("暂无进行中的计划", systemImage: "person.2", description: Text("扫码加入，或发起自己的队伍。"))
                        }
                    }
                }
            }.scrollBounceBehavior(.basedOnSize)
            HStack(spacing: 0) {
                quick("扫码", "qrcode.viewfinder", action: scan).accessibilityIdentifier("team.scan")
                Divider().frame(height: 19)
                quick("队伍码", "number") { code = ""; codeInput = true }.accessibilityIdentifier("team.code")
                Divider().frame(height: 19)
                quick("发起队伍", "plus") { perform(switchTeam: true) { create() } }
                    .accessibilityIdentifier("team.create")
            }
            .background(Color.outingGreen.opacity(0.055), in: .rect(cornerRadius: 16))
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 20)
        .disabled(busy)
        .overlay { if busy { ProgressView().padding().background(.regularMaterial, in: .circle) } }
        .interactiveDismissDisabled(busy)
        .navigationTitle("加入队伍")
        .toolbar(live == nil ? .visible : .hidden, for: .navigationBar)
        .navigationDestination(isPresented: Binding(get: { inspecting != nil }, set: { if !$0 { inspecting = nil } })) {
            if let inspecting, let live {
                ScrollView {
                    NearbyTeamCard(completed: { self.inspecting = nil; completed() }, team: inspecting, live: live).padding()
                }.navigationTitle("附近队伍").toolbar(.visible, for: .navigationBar)
            }
        }
        .navigationDestination(isPresented: $codeInput) {
            TeamCodeEntry(session: session, initial: code, busy: busy) { open($0) }
                .id(code)
                .toolbar(.visible, for: .navigationBar)
                .teamProblem($failure)
                .alert("切换队伍？", isPresented: $switching, actions: switchButtons, message: switchMessage)
        }
        .fullScreenCover(isPresented: $scanner) {
            NavigationStack {
                TeamScanner { result in
                    scanner = false
                    if let result { code = result; codeInput = true }
                    else { failure = "无法读取队伍码，请直接输入六位数字。" }
                }
                .navigationTitle("扫描队伍二维码")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消", role: .cancel) { scanner = false }
                    }
                }
            }
        }
        .alert("相机不可用", isPresented: $cameraProblem) {
            Button("输入队伍码") { code = ""; codeInput = true }
            if AVCaptureDevice.authorizationStatus(for: .video) == .denied {
                Button("打开设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("可以请队长分享六位队伍码，无需相机权限。") }
        .teamProblem($failure)
        .alert("切换队伍？", isPresented: $switching, actions: switchButtons, message: switchMessage)
        .task(id: prefilledCode) {
            session.bind(runtime, recording: recordingMode)
            if let prefilledCode, let digits = TeamInviteLink.extract(prefilledCode), digits != openedCode {
                openedCode = digits
                code = digits
                codeInput = true
            }
            await load()
        }
        .onChange(of: codeInput) { _, shown in if !shown { Task { await load() } } }
        .refreshable { await load() }
    }

    @ViewBuilder private func switchButtons() -> some View {
        Button("切换队伍") { pendingAction?(); pendingAction = nil }
        Button("取消", role: .cancel) { pendingAction = nil }
    }

    private func switchMessage() -> some View {
        Text(live?.inPlace == true ? "进入队伍后将切换聊天并停止地点位置共享，记录和跟线保留。" : "进入新队后将停止原队共享。已有跟线、记录和原队成员关系保留。")
    }

    private func quick(_ text: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).foregroundStyle(Color.outingGreen)
                Text(text).lineLimit(1).minimumScaleFactor(0.8)
            }.font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, minHeight: 54)
        }.buttonStyle(.plain)
    }

    private func entry(_ title: String, _ detail: String, _ action: String) -> some View {
        HStack(spacing: 12) {
            TeamPlanThumbnail(name: title)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.body.weight(.semibold)).lineLimit(2)
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 2)
            Text(action).font(.subheadline.weight(.medium)).foregroundStyle(Color.outingGreen)
        }.frame(minHeight: 77).contentShape(Rectangle())
    }

    private func load() async {
        do { try await session.list(); directoryError = nil }
        catch { if !Task.isCancelled { directoryError = error.localizedDescription } }
    }

    private func open(_ id: String) {
        perform(switchTeam: live?.inPlace == true || session.team?.id != id) {
            if session.team?.id != id || live?.teamOnMap != true { try await enter(id) }
            codeInput = false
            completed()
        }
    }

    private func perform(switchTeam: Bool, action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        if recordingMode, switchTeam, session.team != nil || live?.inPlace == true {
            pendingAction = { perform(switchTeam: false, action: action) }
            switching = true
            return
        }
        busy = true
        Task {
            defer { busy = false }
            do { try await action() }
            catch { failure = error.localizedDescription }
        }
    }

    private func scan() {
        Task {
            guard DataScannerViewController.isSupported,
                  await AVCaptureDevice.requestAccess(for: .video),
                  DataScannerViewController.isAvailable else {
                cameraProblem = true
                return
            }
            scanner = true
        }
    }
}

private struct TeamCodeEntry: View {
    let session: TrailTeamSession
    let initial: String
    let busy: Bool
    let open: (String) -> Void
    @State private var code = ""
    @State private var preview: TrailTeamJoin?
    @State private var working = false
    @State private var errorText: String?
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                TextField("六位队伍码或粘贴邀请链接", text: $code)
                    .font(.title2.monospacedDigit()).keyboardType(.numberPad)
                    .focused($focused)
                    .disabled(preview?.status == "pending" || working)
                    .onChange(of: code) { _, value in
                        if value.isEmpty && errorText != nil { return }
                        if let digits = TeamInviteLink.extract(value) {
                            code = digits
                            if value == digits && !working && !busy { request("preview") }
                        } else if value.count > 6 || !value.allSatisfy({ $0.isASCII && $0.isNumber }) {
                            code = ""
                            errorText = "请粘贴完整的徒步邀请链接，或输入六位数字。"
                            preview = nil
                            return
                        }
                        preview = nil
                        errorText = nil
                    }
                    .accessibilityIdentifier("team.code.field")
                if preview == nil {
                    Button("查看队伍") { request("preview") }.disabled(code.count != 6)
                        .accessibilityIdentifier("team.code.preview")
                }
            }
            if let preview {
                Section(preview.title) {
                    LabeledContent("队长", value: preview.leaderName)
                    LabeledContent("成员", value: "\(preview.count) 人")
                    if let route = preview.routeTitle { LabeledContent("队伍线路", value: route) }
                    if preview.status == "member", let id = preview.planId {
                        Button("已加入 · 进入") { open(id) }.accessibilityIdentifier("team.code.enter")
                    } else if preview.status == "pending" {
                        Label("等待队长同意，可先关闭此页", systemImage: "clock")
                        Button("撤回申请", role: .destructive) { request("withdraw") }
                    } else if preview.status == "rejected" {
                        Text("队长已拒绝本次申请").foregroundStyle(.secondary)
                    } else {
                        Button("申请加入") { request("apply") }.accessibilityIdentifier("team.code.apply")
                    }
                }
            }
            if let explanation = errorText {
                Section {
                    Text(explanation).foregroundStyle(.secondary)
                    if preview?.status == "pending" {
                        Button("重试") { request("status") }
                        Button("输入其他队伍码") { preview = nil; code = ""; errorText = nil; focused = true }
                    }
                }
            }
        }
        .navigationTitle("输入队伍码")
        .disabled(working || busy)
        .overlay { if working || busy { ProgressView() } }
        .onAppear {
            if initial.count == 6 && code.isEmpty { code = initial; request("preview") }
            else { focused = code.isEmpty }
        }
        .task(id: preview?.status == "pending" && errorText == nil) {
            while preview?.status == "pending", errorText == nil {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard !working else { continue }
                do {
                    let status = try await session.join(code: code, action: "status")
                    guard !Task.isCancelled, !working, preview?.status == "pending" else { return }
                    preview = status
                } catch { if !Task.isCancelled { errorText = error.localizedDescription } }
            }
        }
    }

    private func request(_ action: String) {
        guard !working else { return }
        focused = false
        working = true
        Task {
            defer { working = false }
            do {
                let result = try await session.join(code: code, action: action)
                preview = action == "withdraw" ? nil : result
                errorText = nil
            } catch { errorText = error.localizedDescription }
        }
    }
}

private struct TeamScanner: UIViewControllerRepresentable {
    let done: (String?) -> Void

    @MainActor final class Delegate: NSObject, DataScannerViewControllerDelegate {
        var done: ((String?) -> Void)?
        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for item in items {
                guard case .barcode(let barcode) = item, let text = barcode.payloadStringValue,
                      let code = TeamInviteLink.extract(text) else { continue }
                scanner.stopScanning()
                done?(code)
                done = nil
                return
            }
        }
        func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            done?(nil)
            done = nil
        }
    }

    func makeCoordinator() -> Delegate { Delegate() }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])])
        let delegate = context.coordinator
        delegate.done = done
        scanner.delegate = delegate
        Task { @MainActor [weak scanner] in
            do { try scanner?.startScanning() }
            catch { delegate.done?(nil); delegate.done = nil }
        }
        return scanner
    }
    func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Delegate) {
        coordinator.done = nil
        controller.stopScanning()
    }
}
