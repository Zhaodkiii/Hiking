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

    var body: some View {
        Form {
            Section("所属地点") {
                Text(destination.name)
            }
            Section("线路轨迹") {
                Button("选择 GeoJSON 文件", systemImage: "doc.badge.plus") { importing = true }
                if let fileName { Text(fileName).foregroundStyle(.secondary) }
                if let track {
                    HikingDestinationMapPreview(geometry: nil, line: track.geometry)
                    Text("\(track.coordinates.count) 个轨迹段").foregroundStyle(.secondary)
                }
            }
            Section("公开资料") {
                TextField("线路名称", text: $title)
                TextField("线路说明", text: $description, axis: .vertical)
                Picker("难度", selection: $difficulty) {
                    ForEach(HikingRouteDifficulty.allCases) { Text($0.title).tag($0) }
                }
                Picker("走法", selection: $routeType) {
                    Text("往返").tag("out_and_back")
                    Text("环线").tag("loop")
                    Text("穿越").tag("point_to_point")
                }
                TextField("预计分钟数（选填）", value: $minutes, format: .number)
                    .keyboardType(.numberPad)
                TextField("累计爬升（米，选填）", value: $ascent, format: .number)
                    .keyboardType(.numberPad)
                Toggle("完整线路", isOn: $complete)
                TextField("归属确认依据", text: $reason, axis: .vertical)
            }
            .disabled(sending || response != nil)
            if let error { Text(error).foregroundStyle(.red) }
            if let response {
                NavigationLink {
                    HikingPublishedRouteView(api: api, initial: response)
                } label: {
                    Label("已发布 · 查看第 \(response.versionNo) 版", systemImage: "checkmark.circle")
                }
            } else {
                Button("确认归属并发布") { confirming = true }
                    .disabled(request == nil || sending)
            }
        }
        .navigationTitle("录入公开线路")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, UTType(filenameExtension: "geojson") ?? .json]) {
            do {
                let file = try $0.get()
                track = try HikingRouteGeoJSON.read(file)
                fileName = file.lastPathComponent
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
        .confirmationDialog("发布到「\(destination.name)」？", isPresented: $confirming, titleVisibility: .visible) {
            Button("公开线路") { Task { await publish() } }
            Button("继续编辑", role: .cancel) {}
        } message: {
            Text("发布后，用户可在此地点查看轨迹和线路资料。请确认文件可公开使用。")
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
