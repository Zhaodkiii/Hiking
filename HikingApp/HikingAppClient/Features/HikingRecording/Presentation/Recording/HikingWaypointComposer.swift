import AVFoundation
import CoreLocation
import PhotosUI
import SwiftUI

enum HikingWaypointMode: String, Identifiable {
    case camera, conditions
    var id: Self { self }
}

struct HikingWaypointComposer: View {
    @ObservedObject var session: HikingRecordingSession
    let mode: HikingWaypointMode
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var selected = Set<String>()
    @State private var placeName = ""
    @State private var note = ""
    @State private var cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var captureID: UUID?
    @State private var cameraID = UUID()
    @State private var galleryOpen = false
    @State private var galleryItem: PhotosPickerItem?
    @State private var frozenLocation: CLLocation?
    @State private var shutter: HikingPhotoCapture?
    @State private var pendingPhoto: HikingWaypointPhotoDraft?
    @State private var frozenDistance: Double?
    @State private var discardPhoto = false
    @State private var preview: UIImage?
    @State private var processing = false
    @State private var message: String?
    @State private var markerPhoto: PhotosPickerItem?
    @State private var markerDraft: HikingWaypointPhotoDraft?
    private var markerData: Data? { markerDraft?.photo }
    private var hasConditionChanges: Bool {
        markerDraft != nil || !note.isEmpty || !placeName.isEmpty || !selected.isEmpty
    }
    @State private var confirmLeavingMarker = false

    private static let options = [
        ("障碍物", "road.lanes"), ("野生动物", "pawprint"), ("植被茂密", "leaf"),
        ("有毒植物", "allergens"), ("积水", "water.waves"), ("侵蚀", "mountain.2"),
        ("泥泞", "drop"), ("野花", "camera.macro"), ("蚊虫", "ant"),
        ("秋叶", "leaf.fill"), ("积雪", "snowflake"), ("结冰", "thermometer.snowflake")
    ]
    private var trimmedName: String { placeName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSaveCondition: Bool { !selected.isEmpty || !trimmedName.isEmpty }
    private let ink = Color(red: 0.087, green: 0.115, blue: 0.078)
    private var canUseCamera: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera) && cameraStatus == .authorized
    }

    var body: some View {
        Group {
            if mode == .conditions { conditions }
            else if let pendingPhoto { photoReview(pendingPhoto) }
            else { cameraView }
        }
        .interactiveDismissDisabled(processing || pendingPhoto != nil || hasConditionChanges)
        .confirmationDialog("放弃这个标记？", isPresented: $confirmLeavingMarker, titleVisibility: .visible) {
            if markerDraft != nil { Button("放弃标记，保留照片") { keepPhotoWithoutMarker() } }
            Button("放弃更改", role: .destructive) { dismiss() }
            Button("继续编辑", role: .cancel) {}
        } message: {
            Text("放弃更改会丢失未保存的内容。")
        }
        .alert("地点标记", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            if pendingPhoto != nil { Button("重试保存") { persistPhoto() } }
            Button("好") { message = nil }
        } message: { Text(message ?? "") }
        .onAppear {
            if session.location == nil { session.requestMapLocation() }
        }
        .task(id: markerPhoto) {
            guard let markerPhoto else { markerDraft = nil; return }
            processing = true
            defer { processing = false }
            do {
                let data = try await markerPhoto.loadTransferable(type: Data.self)
                try Task.checkCancellation()
                guard let data else { throw HikingReviewError.unreadablePhoto }
                markerDraft = HikingWaypointPhotoDraft(data)
            } catch is CancellationError {
            } catch { self.markerPhoto = nil; message = error.localizedDescription }
        }
        .task(id: scene) {
            guard mode == .camera, scene == .active, UIImagePickerController.isSourceTypeAvailable(.camera) else { return }
            cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)
            if cameraStatus == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .video)
                cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)
            }
        }
    }

    private var conditions: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("报告当前路况").font(.title2.bold())
                    Text("在当前位置添加标记").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    if hasConditionChanges { confirmLeavingMarker = true }
                    else { dismiss() }
                } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44).background(.quaternary, in: Circle())
                }.accessibilityLabel("关闭").disabled(processing)
            }
            ScrollView {
                WaypointChipLayout(spacing: 7) {
                    ForEach(Self.options, id: \.0) { name, icon in
                        Button {
                            if selected.contains(name) { selected.remove(name) } else { selected.insert(name) }
                        } label: {
                            Label(name, systemImage: icon).font(.subheadline.weight(.medium)).fixedSize()
                                .padding(.horizontal, 11).frame(minHeight: 44)
                                .background(selected.contains(name) ? ink.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 11))
                                .overlay(RoundedRectangle(cornerRadius: 11).stroke(selected.contains(name) ? ink : .gray.opacity(0.35), lineWidth: selected.contains(name) ? 2 : 1))
                        }.accessibilityAddTraits(selected.contains(name) ? .isSelected : [])
                            .accessibilityIdentifier("waypoint.condition.\(icon)")
                    }
                }.padding(2)
                VStack(alignment: .leading, spacing: 8) {
                    TextField("地点名称，例如岔路口", text: $placeName)
                        .accessibilityIdentifier("waypoint.name")
                    TextField("备注（选填）", text: $note, axis: .vertical)
                        .lineLimit(1...4).accessibilityIdentifier("waypoint.note")
                }.textFieldStyle(.roundedBorder).padding(.vertical, 8)
                HStack {
                    let photoLabel = markerData == nil ? "添加照片" : "更换照片"
                    PhotosPicker(selection: $markerPhoto, matching: .images) {
                        Label(photoLabel, systemImage: "photo")
                    }.disabled(processing)
                    if processing { ProgressView() }
                    if markerData != nil {
                        Button("移除照片", role: .destructive) { markerPhoto = nil; markerDraft = nil }
                            .disabled(processing)
                    }
                    Spacer()
                }.frame(minHeight: 44)
                if markerDraft != nil {
                    HikingWaypointMarkupTools(draft: $markerDraft).disabled(processing)
                }
                if let warning = session.locationMessage {
                    Text(warning).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Button {
                guard let fix = captureLocation() else { return }
                let items = Self.options.filter { selected.contains($0.0) }
                let labels = items.map(\.0).joined(separator: "、")
                let title = trimmedName.isEmpty ? labels : trimmedName
                let details = [trimmedName.isEmpty ? "" : labels, note.trimmingCharacters(in: .whitespacesAndNewlines)]
                    .filter { !$0.isEmpty }.joined(separator: "\n")
                do {
                    try session.addWaypoint(title: title, note: details, symbol: items.first?.1 ?? "mappin", location: fix, photo: markerData, markup: markerDraft?.markup)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    dismiss()
                } catch { message = error.localizedDescription }
            } label: {
                Text("保存").font(.headline).foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 48)
                    .background(canSaveCondition ? ink : .gray, in: Capsule())
            }.disabled(!canSaveCondition || processing).accessibilityIdentifier("waypoint.saveConditions")
        }.buttonStyle(.plain).foregroundStyle(ink).padding(20).padding(.top, 8)
    }

    private func keepPhotoWithoutMarker() {
        guard !processing, let data = markerData else { return }
        processing = true
        Task {
            defer { processing = false }
            do {
                // A gallery selection has no verified track position. Do not invent a
                // marker or attach the location of the user closing the editor.
                try await session.saveUnlocatedPhoto(data, markup: markerDraft?.markup, note: note)
                markerDraft = nil
                markerPhoto = nil
                dismiss()
            } catch {
                message = "未能保存照片，请检查存储空间后重试。"
            }
        }
    }

    private var cameraView: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if canUseCamera {
                HikingWaypointCamera(
                    busy: processing,
                    beginCapture: beginCapture,
                    onPhoto: { [id = cameraID] image in
                        if id == cameraID { receivePhoto(image) }
                    },
                    onFailure: { [id = cameraID] reason in
                        if id == cameraID { resetCamera(reason) }
                    }
                )
                .id(cameraID)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "camera").font(.largeTitle)
                    Text(UIImagePickerController.isSourceTypeAvailable(.camera) ? "需要相机权限" : "此设备没有可用相机").font(.headline)
                    Text("也可以从相册添加到本次徒步。").font(.subheadline)
                    if cameraStatus == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
                        Link("打开系统设置", destination: url).buttonStyle(.bordered)
                    }
                }.multilineTextAlignment(.center).padding()
            }
            VStack {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44).background(.black.opacity(0.55), in: Circle())
                    }.accessibilityLabel("关闭相机").disabled(processing)
                    Spacer()
                }
                Spacer()
                if !processing {
                    HStack {
                        Button {
                            shutter = nil
                            frozenLocation = nil
                            galleryOpen = true
                        } label: {
                            Image(systemName: "photo.on.rectangle").frame(width: 48, height: 48)
                                .background(.black.opacity(0.45), in: Circle())
                        }.accessibilityLabel("从相册添加活动照片").accessibilityIdentifier("waypoint.gallery")
                        Spacer()
                        if session.photoWaypointFix() == nil {
                            Text("暂无定位，将保存到活动相册").font(.caption)
                                .padding(8).background(.black.opacity(0.5), in: Capsule())
                        }
                    }.frame(height: 72).disabled(processing)
                }
            }.padding(20)
            if processing { ProgressView().tint(.white).padding().background(.black.opacity(0.6), in: Circle()) }
        }.foregroundStyle(.white).buttonStyle(.plain).statusBarHidden()
        .task(id: captureID) {
            // AVFoundation 中断时可能没有图片回调，避免快门和关闭按钮一直锁定。
            guard let id = captureID else { return }
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, captureID == id else { return }
            resetCamera("拍照超时，请重新拍摄。")
        }
        .photosPicker(isPresented: $galleryOpen, selection: $galleryItem, matching: .images)
        .onChange(of: galleryItem) { _, item in
            guard let item else { return }
            processing = true
            Task {
                defer { processing = false; galleryItem = nil }
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else {
                        throw HikingReviewError.unreadablePhoto
                    }
                    pendingPhoto = HikingWaypointPhotoDraft(data)
                } catch { message = error.localizedDescription }
            }
        }
    }

    private func captureLocation() -> CLLocation? {
        do {
            return try HikingWaypointFix.validated(session.location)
        } catch {
            session.requestMapLocation()
            message = error.localizedDescription
            return nil
        }
    }

    private func beginCapture() -> Bool {
        guard !processing, pendingPhoto == nil else { return false }
        let now = Date()
        guard let capture = session.photoCapture(at: now) else {
            message = "当前徒步无法保存照片，请核对账号和记录状态。"
            return false
        }
        frozenDistance = session.distanceMeters
        shutter = capture
        frozenLocation = session.photoWaypointFix(at: now)
        captureID = UUID()
        processing = true
        return true
    }

    private func resetCamera(_ reason: String) {
        if captureID != nil {
            captureID = nil
            processing = false
            frozenLocation = nil
            shutter = nil
        }
        cameraID = UUID()
        message = reason
    }

    private func receivePhoto(_ image: UIImage) {
        guard captureID != nil else { return }
        captureID = nil
        processing = false
        guard let data = image.jpegData(compressionQuality: 0.88) else {
            message = "没有收到可保存的照片，请重新拍摄。"
            return
        }
        pendingPhoto = HikingWaypointPhotoDraft(data)
    }

    private func photoReview(_ draft: HikingWaypointPhotoDraft) -> some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    ZStack {
                        Color.black
                        if let preview {
                            Image(uiImage: preview).resizable().scaledToFit()
                        } else { ProgressView().tint(.white) }
                    }
                    .frame(height: 300).clipShape(.rect(cornerRadius: 16))
                    .task(id: draft.photo) {
                        let result = await HikingImageDecoder.shared.image(draft.photo, pixels: 1280)
                        guard !Task.isCancelled else { return }
                        preview = result
                        if result == nil { message = "无法读取这张照片，请重新选择。" }
                    }
                    HikingWaypointMarkupTools(draft: $pendingPhoto)
                    if frozenLocation != nil {
                        TextField("标记名称，例如岔路口", text: $placeName)
                    }
                    TextField("补充说明，例如左侧落石，请绕行", text: $note, axis: .vertical)
                        .lineLimit(2...5).accessibilityIdentifier("waypoint.photoNote")
                    Label(frozenLocation == nil ? "仅保存到活动相册，不添加地图位置" : "已锁定拍摄位置 · 默认仅自己可见",
                          systemImage: frozenLocation == nil ? "photo" : "mappin.and.ellipse")
                        .font(.footnote).foregroundStyle(.secondary)
                }.textFieldStyle(.roundedBorder).padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("沿途照片").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { discardPhoto = true }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(frozenLocation == nil ? "保存照片" : "保存标记", action: persistPhoto)
                        .disabled(preview == nil).accessibilityIdentifier("waypoint.savePhoto")
                }
            }
            .confirmationDialog("放弃未保存的照片和标注？", isPresented: $discardPhoto, titleVisibility: .visible) {
                Button("放弃并返回相机", role: .destructive) {
                    pendingPhoto = nil
                    preview = nil
                    frozenLocation = nil
                    frozenDistance = nil
                    shutter = nil
                    note = ""
                    placeName = ""
                    cameraID = UUID()
                }
                Button("继续编辑", role: .cancel) {}
            }
        }
        .disabled(processing)
        .overlay { if processing { ProgressView() } }
    }

    private func persistPhoto() {
        guard !processing, let draft = pendingPhoto else { return }
        let photo = draft.photo
        let caption = note.trimmingCharacters(in: .whitespacesAndNewlines)
        processing = true
        Task {
            defer { processing = false }
            do {
                if let fix = frozenLocation {
                    let digest = await HikingReviewPhotos.digest(photo)
                    try session.addWaypoint(title: trimmedName.isEmpty ? "地点照片" : trimmedName, note: caption,
                                            symbol: "camera.fill", location: fix, photo: photo, photoDigest: digest,
                                            capture: shutter, distanceAtCapture: frozenDistance, markup: draft.markup)
                } else {
                    try await session.saveUnlocatedPhoto(photo, capture: shutter, markup: draft.markup, note: caption)
                }
                frozenLocation = nil
                shutter = nil
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
            } catch { message = "未能保存照片。请检查存储空间后重试。" }
        }
    }
}

private struct WaypointChipLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? 320, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let positions = arrange(width: bounds.width, subviews: subviews).positions
        for (view, position) in zip(subviews, positions) {
            view.place(at: CGPoint(x: bounds.minX + position.x, y: bounds.minY + position.y), anchor: .topLeading, proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, positions: [CGPoint]) {
        var x = CGFloat.zero, y = CGFloat.zero, rowHeight = CGFloat.zero
        var positions = [CGPoint]()
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            positions.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: width, height: y + rowHeight), positions)
    }
}
