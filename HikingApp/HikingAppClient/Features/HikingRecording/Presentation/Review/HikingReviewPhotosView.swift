import PhotosUI
import SwiftUI

struct HikingReviewPhotosView: View {
    let session: HikingRecordingSession
    let record: HikingSavedRecord
    @Binding var review: HikingReview
    @Binding var isImporting: Bool
    let onImport: () -> Bool

    @State private var selection: [PhotosPickerItem] = []
    @State private var failures: [PhotoFailure] = []
    @State private var remaining = 0
    @State private var importTask: Task<Void, Never>?

    private struct PhotoFailure: Identifiable {
        let id = UUID()
        let item: PhotosPickerItem
        let reason: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if review.photoIDs.isEmpty {
                picker(expanded: true)
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 8) {
                        picker(expanded: false)
                        ForEach(review.photoIDs, id: \.self) { id in
                            thumbnail(id)
                        }
                    }
                }.scrollIndicators(.hidden)
            }
            if isImporting {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(L10n.ui("正在导入照片，剩余 {1} 张", "\(remaining)")).font(.footnote)
                    Button(L10n.ui("取消导入")) { importTask?.cancel() }.font(.footnote)
                }
            }
            ForEach(failures) { failure in
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.ui("照片导入失败：{1}", "\(failure.reason)")).font(.footnote).foregroundStyle(.secondary)
                    HStack {
                        Button(L10n.ui("重试")) {
                            failures.removeAll { $0.id == failure.id }
                            beginImport([failure.item])
                        }.disabled(isImporting)
                        Button(L10n.ui("移除")) { failures.removeAll { $0.id == failure.id } }
                    }.font(.subheadline).buttonStyle(.bordered)
                }
            }
        }
        .onChange(of: selection) { _, items in
            guard !items.isEmpty else { return }
            selection.removeAll()
            beginImport(items)
        }
    }

    private func picker(expanded: Bool) -> some View {
        PhotosPicker(selection: $selection, selectionBehavior: .ordered, matching: .images) {
            Image(systemName: "plus").font(.title3)
                .frame(minWidth: expanded ? nil : 64, maxWidth: expanded ? .infinity : nil)
                .frame(height: expanded ? 44 : 82)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: expanded ? 22 : 9))
        }.disabled(isImporting).accessibilityLabel(L10n.ui("添加照片")).accessibilityIdentifier("review.photoPicker")
    }

    private func thumbnail(_ id: UUID) -> some View {
        let isCover = review.effectiveCoverID == id
        return VStack(spacing: 2) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let url = session.photoURL(id, for: record, thumbnail: true) {
                        HikingWaypointThumbnail(url: url)
                    } else {
                        Image(systemName: "photo.badge.exclamationmark").frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }.frame(width: 94, height: 82).background(.quaternary).clipShape(RoundedRectangle(cornerRadius: 9))
                Button {
                    review.photoIDs.removeAll { $0 == id }
                    if review.coverID == id { review.coverID = review.photoIDs.first }
                    _ = onImport()
                } label: {
                    Image(systemName: "xmark").font(.caption.weight(.bold)).frame(width: 25, height: 25)
                        .background(.white.opacity(0.94), in: Circle())
                        .frame(width: 44, height: 44, alignment: .topTrailing).padding(3)
                }.accessibilityLabel(L10n.ui("移除照片")).accessibilityIdentifier("review.remove.\(id)")
            }
            Button {
                review.coverID = id
                _ = onImport()
            } label: {
                Text(isCover ? L10n.ui("封面") : L10n.ui("设为封面")).font(.caption.weight(.medium))
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .foregroundStyle(isCover ? Color.white : Color.primary)
                    .background(isCover ? Color.black : Color.clear, in: Capsule())
                    .frame(minWidth: 82, minHeight: 44)
            }.disabled(isCover).accessibilityIdentifier("review.cover.\(id)")
        }.buttonStyle(.plain)
    }

    private func beginImport(_ items: [PhotosPickerItem]) {
        guard !isImporting else { return }
        isImporting = true
        remaining = items.count
        importTask = Task { @MainActor in
            defer { isImporting = false; remaining = 0; importTask = nil }
            for item in items {
                guard !Task.isCancelled else { break }
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else {
                        throw HikingReviewError.unreadablePhoto
                    }
                    try Task.checkCancellation()
                    let id = try await session.importPhoto(data, for: record)
                    review.photoIDs.append(id)
                    if review.coverID == nil { review.coverID = id }
                    _ = onImport()
                } catch {
                    guard !Task.isCancelled else { break }
                    failures.append(PhotoFailure(item: item, reason: error.localizedDescription))
                }
                remaining -= 1
            }
        }
    }
}
