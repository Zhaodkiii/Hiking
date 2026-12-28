import SwiftUI

private extension HikingCacheCategory {
    var label: String {
        switch self {
        case .image: L10n.ui("图片")
        case .resource: L10n.ui("线路浏览与解析")
        case .tile: L10n.ui("在线地图")
        case .api: L10n.ui("公开页面")
        }
    }
}

@MainActor @Observable
final class HikingStorageManager {
    static let shared = HikingStorageManager()
    private let cache: HikingCache
    private(set) var sizes = [HikingCacheCategory:Int64]()
    private(set) var scanning = false
    private(set) var running = false
    private(set) var status: String?
    private(set) var completed = 0
    private(set) var total = 0
    private var task: Task<Void,Never>?

    init(cache: HikingCache = .shared) { self.cache = cache }

    func scan() async {
        guard !scanning, !running else { return }
        scanning = true
        defer { scanning = false }
        var found = [HikingCacheCategory:Int64]()
        for category in HikingCacheCategory.allCases {
            found[category] = try? await cache.usage(category)
        }
        sizes = found
    }

    func clear(_ selected: Set<HikingCacheCategory>) {
        guard !running, !scanning, !selected.isEmpty else { return }
        running = true
        completed = 0
        total = selected.count
        status = nil
        task = Task {
            var removed: Int64 = 0
            var failures: [String] = []
            for category in HikingCacheCategory.allCases where selected.contains(category) {
                if Task.isCancelled { break }
                if category == .api { HikingDiscoveryReader.shared.reset() }
                if category == .resource && cache === HikingCache.shared {
                    HikingGeometryResources.shared.reset()
                    await HikingPublicCatalog.shared.clear()
                }
                if category == .image { AvatarUploadPreview.shared.clear(); NotificationCenter.default.post(name:.hikingCacheDidClear,object:nil) }
                do { removed += try await cache.clear(category) }
                catch { failures.append(category.label) }
                completed += 1
                await Task.yield()
            }
            var result = completed < total ? L10n.ui("已停止，") : ""
            result += L10n.ui("已移除 ") + removed.formatted(.byteCount(style:.file)) + L10n.ui(" 缓存数据")
            if !failures.isEmpty { result += L10n.ui("。未清理：") + failures.joined(separator:"、") }
            status = result
            running = false
            task = nil
            await scan()
        }
    }

    func stop() { task?.cancel() }
}

struct HikingStorageView: View {
    let api: DestinationAPI
    let pendingCount: Int
    @State private var model = HikingStorageManager.shared
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var selected = Set(HikingCacheCategory.allCases)
    @State private var confirmed = false
    @State private var downloads: Int64?
    @State private var metrics = HikingCacheMetrics()

    private var selectedBytes: Int64 { selected.reduce(0) { $0 + (model.sizes[$1] ?? 0) } }
    private func size(_ value: Int64) -> String { value.formatted(.byteCount(style:.file)) }

    var body: some View {
        List {
            Section {
                ForEach(HikingCacheCategory.allCases, id:\.self) { category in
                    Button {
                        if !selected.insert(category).inserted { selected.remove(category) }
                    } label: {
                        HStack {
                            Image(systemName:selected.contains(category) ? "checkmark.circle.fill" : "circle")
                                .accessibilityHidden(true)
                            let layout = textSize.isAccessibilitySize
                                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                : AnyLayout(HStackLayout())
                            layout {
                                Text(category.label).foregroundStyle(Color.primary).multilineTextAlignment(.leading)
                                if !textSize.isAccessibilitySize { Spacer() }
                                Text(model.sizes[category].map(size) ?? (model.scanning ? L10n.ui("计算中") : L10n.ui("暂不可用")))
                                    .foregroundStyle(Color.secondary).monospacedDigit()
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(minHeight:44).contentShape(Rectangle())
                    }
                    .disabled(model.running || model.scanning || model.sizes[category] == nil)
                    .accessibilityLabel(category.label)
                    .accessibilityValue((model.sizes[category].map(size) ?? L10n.ui("暂不可用")) +
                        (selected.contains(category) ? L10n.ui("，已选择") : L10n.ui("，未选择")))
                }
                if model.running {
                    ProgressView(value:Double(model.completed),total:Double(model.total))
                    Button(L10n.ui("停止清理")) { model.stop() }
                } else {
                    Button(role: .destructive) {
                        confirmed = true
                    } label: {
                        let layout = textSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                            : AnyLayout(HStackLayout())
                        layout {
                            Text(L10n.ui("清理所选缓存"))
                            Text(size(selectedBytes)).monospacedDigit().fixedSize(horizontal: true, vertical: false)
                        }.frame(minHeight: 44)
                    }
                        .disabled(model.scanning || selectedBytes == 0)
                        .accessibilityIdentifier("storage.clear")
                }
                if let status = model.status { Text(status).font(.footnote).foregroundStyle(.secondary) }
            } header: {
                Text(L10n.ui("可清理缓存"))
            } footer: {
                Text(L10n.ui("只统计本应用管理的可再下载内容。清理后，再次浏览可能消耗流量。实际可用空间由系统计算。"))
            }
            Section {
                NavigationLink {
                    HikingSavedRoutesView(api:api).settingsSurface()
                } label: {
                    SettingRow(icon: "map", title: L10n.ui("离线线路与底图"), detail: downloads.map(size) ?? L10n.ui("计算中"))
                }
                SettingRow(icon: "icloud.and.arrow.up", title: L10n.ui("待同步任务"), detail: L10n.ui("{1} 项", "\(pendingCount)"))
            } header: {
                Text(L10n.ui("保留在本机"))
            } footer: {
                Text(L10n.ui("清理缓存不会删除徒步记录、原始照片、导入文件、待传任务或离线下载。离线包和底图请单独管理。"))
            }
            #if DEBUG
            Section(L10n.ui("本次运行 · 诊断")) {
                LabeledContent(L10n.ui("缓存读取命中 / 未命中"),value:"\(metrics.hits) / \(metrics.misses)")
                LabeledContent(L10n.ui("网络传输 / 条件命中"),value:"\(metrics.network) / \(metrics.validated)")
                LabeledContent(L10n.ui("合并请求 / 修复请求"),value:"\(metrics.coalesced) / \(metrics.repaired)")
                LabeledContent(L10n.ui("写入 / 拒绝写入"),value:"\(metrics.writes) / \(metrics.rejected)")
            }
            #endif
        }
        .navigationTitle(L10n.ui("存储空间"))
        .settingsSurface()
        .task { await refresh() }
        .refreshable { await refresh() }
        .confirmationDialog(L10n.ui("清理所选缓存？"),isPresented:$confirmed,titleVisibility:.visible) {
            Button(L10n.ui("清理 {1} 缓存", "\(size(selectedBytes))"),role:.destructive) { model.clear(selected.intersection(model.sizes.keys)) }
            Button(L10n.ui("取消"),role:.cancel) {}
        } message: {
            Text(L10n.ui("将移除本机所选的公共缓存。已下载线路、离线底图、活动记录、原图和待上传内容都会保留。"))
        }
    }

    private func refresh() async {
        await model.scan()
        metrics = await HikingCache.shared.metrics
        downloads = await HikingOfflineRouteStore.shared.storageBytes(server:api.baseURL)
    }
}
