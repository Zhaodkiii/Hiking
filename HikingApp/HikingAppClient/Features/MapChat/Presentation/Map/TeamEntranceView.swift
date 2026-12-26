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

    var body: some View {
        List {
            if !session.items.isEmpty {
                Section {
                    ForEach(session.items) { item in
                        entry(title: item.title, detail: item.summaryLine) {
                            open(item.id)
                        }.accessibilityIdentifier("team.enter.\(item.id)")
                    }
                }
            }
            Section {
                Button("扫码加入", systemImage: "qrcode.viewfinder") { scan() }
                    .accessibilityIdentifier("team.scan")
                Button("输入队伍码", systemImage: "number") { code = ""; codeInput = true }
                    .accessibilityIdentifier("team.code")
                Button("发起队伍", systemImage: "plus") {
                    perform(switchTeam: true) { create() }
                }
                    .accessibilityIdentifier("team.create")
            } footer: {
                Text("选择计划后，可在地图上开启位置共享。")
            }
            if let directoryError {
                Section {
                    Text(directoryError).font(.footnote)
                    Button("重新加载") { Task { await load() } }
                }
            }
        }
        .disabled(busy)
        .overlay { if busy { ProgressView().padding().background(.regularMaterial, in: .circle) } }
        .interactiveDismissDisabled(busy)
        .navigationTitle("加入队伍")
        .navigationDestination(isPresented: $codeInput) {
            TeamCodeEntry(session: session, initial: code, busy: busy) { open($0) }
                .id(code)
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
        Text("进入新队后将停止原队共享。已有跟线、记录和原队成员关系保留。")
    }

    private func entry(title: String, detail: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Image(systemName: "person.2.fill")
                VStack(alignment: .leading) {
                    Text(title).foregroundStyle(.primary)
                    if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer()
                Text("进入")
            }
        }
    }

    private func load() async {
        do { try await session.list(); directoryError = nil }
        catch { if !Task.isCancelled { directoryError = error.localizedDescription } }
    }

    private func open(_ id: String) { perform(switchTeam: session.team?.id != id) { try await enter(id); completed() } }

    private func perform(switchTeam: Bool, action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        if recordingMode, switchTeam, session.team != nil {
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
