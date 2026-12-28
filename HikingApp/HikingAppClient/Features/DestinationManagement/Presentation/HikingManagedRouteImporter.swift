import SwiftUI
import UniformTypeIdentifiers

struct HikingManagedRouteImporter: View {
    let api: DestinationAPI
    let destination: HikingDestination
    @State private var title = ""
    @State private var description = ""
    @State private var difficulty = HikingRouteDifficulty.moderate
    @State private var routeType = "out_and_back"
    @State private var complete = true
    @State private var minutes: Int?
    @State private var ascent: Int?
    @State private var reason = ""
    @State private var fileName: String?
    @State private var track: HikingRouteGeoJSON?
    @State private var importing = false
    @State private var confirming = false
    @State private var sending = false
    @State private var response: HikingPublishedRoute?
    @State private var error: String?
    @State private var submitted: HikingManagedRouteInput?
    @State private var key = UUID().uuidString

    private var request: HikingManagedRouteInput? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let track, !title.isEmpty, title.count <= 120, !reason.isEmpty, reason.count <= 300,
              description.count <= 4000, minutes.map({ (1...10080).contains($0) }) ?? true,
              ascent.map({ (0...20000).contains($0) }) ?? true else { return nil }
        return HikingManagedRouteInput(
            destinationId: destination.id, title: title, description: description,
            difficulty: difficulty.rawValue, coverage: complete ? "complete" : "partial",
            routeType: routeType, estimatedDurationS: minutes.map { $0 * 60 }, ascentM: ascent,
            segments: track.coordinates, reason: reason
        )
    }

    private var validationMessage: String? {
        if title.count > 120 { return L10n.ui("线路名称最多 120 字。") }
        if description.count > 4000 { return L10n.ui("线路说明最多 4,000 字。") }
        if reason.count > 300 { return L10n.ui("归属确认依据最多 300 字。") }
        if let minutes, !(1...10080).contains(minutes) { return L10n.ui("预计时间须在 1 至 10,080 分钟之间。") }
        if let ascent, !(0...20000).contains(ascent) { return L10n.ui("累计爬升须在 0 至 20,000 米之间。") }
        return nil
    }

    var body: some View {
        Group {
            if let response {
                VStack(spacing: 18) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 52)).foregroundStyle(.green)
                    Text(L10n.ui("线路已发布")).font(.title.bold())
                    Text("\(response.title) · \(destination.name)").foregroundStyle(.secondary)
                    NavigationLink {
                        HikingPublishedRouteView(api: api, initial: response)
                    } label: { Text(L10n.ui("查看公开线路")).padding(.horizontal, 12) }
                    .buttonStyle(.borderedProminent)
                }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Form {
                    Section {
                        if let track {
                            HikingDestinationMapPreview(geometry: destination.geometry, line: track.geometry)
                            if let fileName { Text(fileName).font(.subheadline).foregroundStyle(.secondary) }
                        }
                        Button(track == nil ? L10n.ui("选择 GeoJSON 文件") : L10n.ui("更换轨迹文件"), systemImage: "doc.badge.plus") { importing = true }
                    } header: { Text(L10n.ui("线路轨迹")) } footer: {
                        if track == nil { Text(L10n.ui("选择包含线路轨迹的 GeoJSON 文件，最大 2 MB。")) }
                    }

                    if track != nil {
                        Section(L10n.ui("线路资料")) {
                            TextField(L10n.ui("线路名称"), text: $title)
                            Picker(L10n.ui("难度"), selection: $difficulty) {
                                ForEach(HikingRouteDifficulty.allCases) { Text($0.title).tag($0) }
                            }
                            Picker(L10n.ui("走法"), selection: $routeType) {
                                Text(L10n.ui("往返")).tag("out_and_back")
                                Text(L10n.ui("环线")).tag("loop")
                                Text(L10n.ui("穿越")).tag("point_to_point")
                            }
                            Toggle(L10n.ui("完整线路"), isOn: $complete)
                            DisclosureGroup(L10n.ui("补充线路资料")) {
                                TextField(L10n.ui("线路说明"), text: $description, axis: .vertical)
                                TextField(L10n.ui("预计分钟数（选填）"), value: $minutes, format: .number)
                                    .keyboardType(.numberPad)
                                TextField(L10n.ui("累计爬升（米，选填）"), value: $ascent, format: .number)
                                    .keyboardType(.numberPad)
                            }
                        }
                        Section {
                            TextField(L10n.ui("归属确认依据"), text: $reason, axis: .vertical)
                        } header: { Text(L10n.ui("归属地点 · {1}", "\(destination.name)")) } footer: {
                            Text(L10n.ui("写明判断依据，例如线路经过的地标。"))
                        }
                        if let validationMessage { Text(validationMessage).font(.footnote).foregroundStyle(.red) }
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .disabled(sending)
                .scrollDismissesKeyboard(.immediately)
                .safeAreaInset(edge: .bottom) {
                    if track != nil {
                        Button {
                            confirming = true
                        } label: {
                            Text(sending ? L10n.ui("正在发布…") : L10n.ui("确认归属并发布"))
                                .frame(maxWidth: .infinity).padding(.vertical, 5)
                        }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(request == nil || sending)
                        .padding(.horizontal).padding(.vertical, 8).background(.bar)
                    }
                }
            }
        }
        .navigationTitle(response == nil ? L10n.ui("发布线路") : L10n.ui("发布结果"))
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, UTType(filenameExtension: "geojson") ?? .json]) {
            do {
                let file = try $0.get()
                let previousTitle = fileName.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
                track = try HikingRouteGeoJSON.read(file)
                if title.isEmpty || title == previousTitle {
                    title = file.deletingPathExtension().lastPathComponent
                }
                fileName = file.lastPathComponent
                error = nil
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSUserCancelledError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
        .confirmationDialog(L10n.ui("发布到「{1}」？", "\(destination.name)"), isPresented: $confirming, titleVisibility: .visible) {
            Button(L10n.ui("公开线路")) { Task { await publish() } }
            Button(L10n.ui("继续编辑"), role: .cancel) {}
        } message: {
            Text(L10n.ui("发布后，用户可在此地点查看轨迹和线路资料。请确认文件可公开使用。"))
        }
    }

    private func publish() async {
        guard let request, !sending else { return }
        if submitted != request {
            submitted = request
            key = UUID().uuidString
        }
        sending = true
        defer { sending = false }
        do {
            response = try await api.publishRoute(request, key: key)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
