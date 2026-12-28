import SwiftUI

private struct SavedDestinations: DynamicProperty {
    struct Record: Codable, Identifiable {
        let id: String
        let name: String
    }

    @AppStorage private var data: Data

    init(api: DestinationAPI) {
        let account = api.accountID.map(String.init) ?? "guest"
        _data = AppStorage(wrappedValue: Data(), "hiking.place.saved.\(api.baseURL.absoluteString).\(account)")
    }

    var entries: [Record] {
        (try? JSONDecoder().decode([Record].self, from: data)) ?? []
    }

    func toggle(_ record: Record) {
        var updated = entries
        if updated.contains(where: { $0.id == record.id }) {
            updated.removeAll { $0.id == record.id }
        } else {
            updated.insert(record, at: 0)
        }
        if let value = try? JSONEncoder().encode(updated) {
            data = value
        }
    }
}

struct HikingDestinationDetailBookmark: View {
    private let destination: HikingDestination
    private var bookmarks: SavedDestinations

    init(api: DestinationAPI, destination: HikingDestination) {
        self.destination = destination
        self.bookmarks = SavedDestinations(api: api)
    }

    var body: some View {
        let saved = bookmarks.entries.contains { $0.id == destination.id }
        Button { bookmarks.toggle(.init(id: destination.id, name: destination.name)) } label: {
            Label(saved ? L10n.ui("取消本机收藏") : L10n.ui("收藏到本机"), systemImage: saved ? "heart.fill" : "heart")
        }
        .sensoryFeedback(.selection, trigger: saved)
    }
}

struct HikingDestinationDetailSavedList: View {
    private let api: DestinationAPI
    private let selectRoute: ((HikingPublishedRoute) -> Void)?
    private var bookmarks: SavedDestinations

    init(api: DestinationAPI, selectRoute: ((HikingPublishedRoute) -> Void)?) {
        self.api = api
        self.selectRoute = selectRoute
        self.bookmarks = SavedDestinations(api: api)
    }

    var body: some View {
        List {
            ForEach(bookmarks.entries) { record in
                SavedDestinationRow(api: api, record: record, selectRoute: selectRoute)
                    .swipeActions {
                        Button(L10n.ui("取消收藏"), role: .destructive) { bookmarks.toggle(record) }
                    }
            }
        }
        .listStyle(.plain)
        .navigationTitle(L10n.ui("本机收藏的地点"))
        .overlay {
            if bookmarks.entries.isEmpty {
                ContentUnavailableView(L10n.ui("暂无收藏地点"), systemImage: "bookmark",
                                       description: Text(L10n.ui("在地点详情页轻点收藏按钮，即可保存到本机。")))
            }
        }
    }
}

private struct SavedDestinationRow: View {
    let api: DestinationAPI
    let record: SavedDestinations.Record
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    @State private var destination: HikingDestination?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if let destination {
                NavigationLink {
                    HikingDestinationDetailView(api: api, initial: destination, selectRoute: selectRoute)
                } label: {
                    Text(destination.name)
                }
            } else {
                HStack {
                    Text(record.name)
                    Spacer()
                    if failed {
                        Button(L10n.ui("加载失败，重试")) { attempt += 1 }.font(.footnote)
                    } else {
                        ProgressView()
                    }
                }
            }
        }
        .task(id: attempt) {
            failed = false
            do {
                destination = try await api.destination(record.id)
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
