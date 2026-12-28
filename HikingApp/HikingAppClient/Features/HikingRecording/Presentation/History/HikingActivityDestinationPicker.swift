import CoreLocation
import SwiftUI
import MapKit

struct HikingActivityDestinationPicker: View {
    @Environment(\.destinationAPI) private var api
    @Environment(\.dismiss) private var dismiss
    let segments: [[CLLocationCoordinate2D]]
    let current: HikingActivityDestination?
    var forPublication = false
    let save: (HikingActivityDestination) throws -> Void

    @State private var query = ""
    @State private var matches: [HikingDestinationCandidates.Match] = []
    @State private var results: [HikingDestination] = []
    @State private var nextCursor: String?
    @State private var loading = false
    @State private var lookedUp = false
    @State private var lookupRequest: UUID?
    @State private var error: String?
    @State private var confirmation = false
    @State private var proposal = false

    var body: some View {
        NavigationStack {
            List {
                if !segments.isEmpty {
                    Section(L10n.ui("根据轨迹推荐")) {
                        if api?.accountID != nil {
                            Button(L10n.ui("查找轨迹经过的地点")) { confirmation = true }.disabled(loading)
                        } else {
                            Text(L10n.ui("登录后可根据轨迹查找地点，也可以手动搜索。"))
                                .foregroundStyle(.secondary)
                        }
                        ForEach(matches) { match in
                            pick(match.destination, subtitle: matchSubtitle(match))
                        }
                        if lookedUp && matches.isEmpty {
                            Text(L10n.ui("没有匹配的地点。你可以手动选择或提交新地点。"))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Section(L10n.ui("已公开地点")) {
                    ForEach(results) { pick($0, subtitle: $0.regionCode) }
                    if let nextCursor {
                        Button(L10n.ui("加载更多")) { Task { await search(cursor: nextCursor) } }.disabled(loading)
                    }
                    if results.isEmpty && !loading && error == nil {
                        Text(L10n.ui("没有找到地点")).foregroundStyle(.secondary)
                    }
                }
                if loading { ProgressView() }
                if let error {
                    Section {
                        Text(error).foregroundStyle(.secondary)
                        Button(L10n.ui("重新加载地点")) { Task { await search() } }.disabled(loading)
                    }
                }
                Section {
                    if api?.accountID != nil {
                        Button(L10n.ui("提交新地点")) { proposal = true }
                    }
                    if !forPublication { Button(current?.id == nil ? L10n.ui("跳过") : L10n.ui("取消归类")) { commit(.skipped) } }
                }
            }
            .searchable(text: $query, prompt: L10n.ui("搜索地点或别名"))
            .navigationTitle(forPublication ? L10n.ui("选择地点并继续发布") : L10n.ui("归类到地点"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("关闭")) { dismiss() } }
            }
            .confirmationDialog(L10n.ui("查找轨迹经过的地点？"), isPresented: $confirmation, titleVisibility: .visible) {
                Button(L10n.ui("查找并预填")) { lookupRequest = UUID() }
                Button(L10n.ui("取消"), role: .cancel) {}
            } message: {
                Text(L10n.ui("Hiking 服务将使用这次活动的轨迹坐标计算候选地点。"))
            }
            .sheet(isPresented: $proposal) { HikingActivityDestinationProposal() }
            .task(id: lookupRequest) {
                if lookupRequest != nil { await lookup() }
            }
            .task(id: query) {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                await search()
            }
        }
    }

    private func pick(_ destination: HikingDestination, subtitle: String) -> some View {
        Button {
            commit(.init(id: destination.id, name: destination.name))
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(destination.name).font(.headline)
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                if current?.id == destination.id { Image(systemName: "checkmark") }
            }
        }
    }

    private func matchSubtitle(_ match: HikingDestinationCandidates.Match) -> String {
        let ratio = match.coverageRatio.map { L10n.ui(" · 覆盖 {1}", "\($0.formatted(.percent.precision(.fractionLength(0))))") } ?? ""
        return match.destination.regionCode + ratio
    }

    private func search(cursor: String? = nil) async {
        guard let api else { return }
        let term = query
        if cursor == nil { nextCursor = nil }
        loading = true
        error = nil
        defer { if query == term && !Task.isCancelled { loading = false } }
        do {
            let page = try await api.destinations(query: term, cursor: cursor)
            guard query == term, !Task.isCancelled else { return }
            if cursor == nil { results = page.items } else { results += page.items }
            nextCursor = page.nextCursor
        } catch {
            guard query == term, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    private func lookup() async {
        guard let api else { return }
        loading = true
        defer { loading = false }
        do {
            let (coordinates, sampled) = try matchingCoordinates()
            let response = try await api.candidates(segments: coordinates)
            try Task.checkCancellation()
            matches = response.items
            lookedUp = true
            if !sampled, current == nil,
               let suggested = matches.first(where: { $0.id == response.suggestedDestinationId }) {
                try save(.init(id: suggested.destination.id, name: suggested.destination.name, assignment: .auto))
                dismiss()
            }
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func matchingCoordinates() throws -> ([[CLLocationCoordinate2D]], Bool) {
        // Manual suggestions only. Keep both ends of every recorded segment.
        let reduced = segments.map { segment -> [CLLocationCoordinate2D] in
            guard segment.count > 2 else { return segment }
            var kept = [segment[0]]
            var accumulated = 0.0
            for i in 1..<segment.count {
                accumulated += MKMapPoint(segment[i - 1]).distance(to: MKMapPoint(segment[i]))
                if accumulated >= 500 || i == segment.count - 1 {
                    kept.append(segment[i])
                    accumulated = 0
                }
            }
            return kept
        }
        let budget = 12_000
        let count = reduced.reduce(0) { $0 + $1.count }
        guard count > budget else {
            return (reduced, count < segments.reduce(0) { $0 + $1.count })
        }
        let minimum = segments.reduce(0) { $0 + min($1.count, 2) }
        guard minimum <= budget else { throw TrackWithTooManySegments() }
        let ratio = Double(budget - minimum) / Double(count - minimum)
        let sampled = reduced.map { segment in
            guard segment.count > 2 else { return segment }
            let kept = 2 + Int(Double(segment.count - 2) * ratio)
            return (0..<kept).map { index in
                segment[index * (segment.count - 1) / (kept - 1)]
            }
        }
        return (sampled, true)
    }

    private struct TrackWithTooManySegments: LocalizedError {
        var errorDescription: String? { L10n.ui("轨迹分段较多，请手动搜索目的地。") }
    }

    private func commit(_ assignment: HikingActivityDestination) {
        do {
            try save(assignment)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct HikingActivityDestinationProposal: View {
    @Environment(\.destinationAPI) private var api
    @Environment(\.dismiss) private var dismiss
    @State private var fields = HikingDestinationFields()
    @State private var sending = false
    @State private var submitted = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField(L10n.ui("地点名称"), text: $fields.name)
                TextField(L10n.ui("地区代码（如 360300）"), text: $fields.regionCode)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if let error { Text(error).foregroundStyle(.secondary) }
                if submitted { Label(L10n.ui("已提交，待管理员确认"), systemImage: "checkmark.circle") }
            }
            .navigationTitle(L10n.ui("提交新地点"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("完成")) { dismiss() } }
                if !submitted {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.ui("提交")) { Task { await submit() } }
                            .disabled(sending || fields.name.trimmingCharacters(in: .whitespaces).isEmpty
                                      || fields.regionCode.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
    }

    private func submit() async {
        guard let api else { return }
        sending = true
        defer { sending = false }
        do {
            _ = try await api.submit(fields)
            submitted = true
        } catch {
            self.error = error.localizedDescription
        }
    }
}
