import AVFoundation
import CoreLocation
import PhotosUI
import SwiftUI

enum HikingWaypointMode: String, Identifiable {
    case camera, conditions
    var id: Self { self }
}

enum WaypointMarkers {
    // Keep SF Symbol identifiers for stored waypoints and existing map renderers.
    typealias Option = (name: String, symbol: String, emoji: String)
    static let options: [Option] = [
        ("路标", "flag.fill", "🚩"), ("积水", "water.waves", "💧"),
        ("危险", "exclamationmark.triangle", "⚠️"), ("障碍物", "road.lanes", "🪵"),
        ("营地", "tent.fill", "⛺️"), ("水源", "spigot.fill", "⛲️"),
        ("风景", "mountain.2.fill", "🌄"), ("野生动物", "pawprint", "🦌"),
        ("泥泞", "drop", "🥾"), ("积雪", "snowflake", "❄️"),
        ("结冰", "thermometer.snowflake", "🧊"), ("植被茂密", "leaf", "🌿"),
        ("有毒植物", "allergens", "☠️"), ("侵蚀", "mountain.2", "🪨"),
        ("野花", "camera.macro", "🌼"), ("蚊虫", "ant", "🦟"), ("秋叶", "leaf.fill", "🍁")
    ]
}

struct HikingWaypointComposer: View {
    @ObservedObject var session: HikingRecordingSession
    let mode: HikingWaypointMode
    var onAnchor: ((CLLocation) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var selected = Set<String>()
    @State private var placeName = ""
    @State private var note = ""
    @State private var cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var captureID: UUID?
    @State private var cameraID = UUID()
    @State private var galleryOpen = false
    @State private var galleryItems: [PhotosPickerItem] = []
    @State private var photos: [Shot] = []
    @State private var index = 0
    @State private var reviewing = false
    @State private var mediaOpen = false
    @State private var allConditions = false
    @State private var editingCaption = false
    @State private var confirmLeaving = false
    @State private var confirmDelete = false
    @State private var processing = false
    @Environment(\.appFeedback) private var feedback
    @Environment(\.hikingActivityCloudSync) private var photoCloud
    @State private var anchor: CLLocation?
    @State private var distance: Double?
    @State private var shutter: HikingPhotoCapture?
    @State private var pendingFix: CLLocation?
    @State private var pendingDistance: Double?

    private struct Shot: Identifiable {
        let id = UUID()
        var draft: HikingWaypointPhotoDraft
        var capture: HikingPhotoCapture?
    }

    @State private var pickingPhotos = false
    @State private var editingNote = false
    @State private var expanded = false
    @Environment(\.dynamicTypeSize) private var typeSize
    static let markerHeight: CGFloat = 506

    private let ink = Color(red: 0.087, green: 0.115, blue: 0.078)
    private let lime = Color(red: 0.57, green: 1, blue: 0.43)
    private var remaining: Int { HikingWaypointAttachment.limit - photos.count }
    private var trimmedName: String { placeName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSaveCondition: Bool { !selected.isEmpty || !trimmedName.isEmpty }
    private var canUseCamera: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera) && cameraStatus == .authorized
    }

    var body: some View {
        Group {
            if mode == .conditions {
                conditions
                    .fullScreenCover(isPresented: $mediaOpen) { media }
                    .confirmationDialog(L10n.ui("放弃这个标记？"), isPresented: $confirmLeaving, titleVisibility: .visible) {
                        if !photos.isEmpty {
                            Button(L10n.ui("放弃标记，保留照片")) { save(albumOnly: true) }
                        }
                        Button(L10n.ui("放弃更改"), role: .destructive) { dismiss() }
                        Button(L10n.ui("继续编辑"), role: .cancel) {}
                    }
            } else { media }
        }
        .interactiveDismissDisabled(processing || !photos.isEmpty || canSaveCondition || !note.isEmpty)
        .onChange(of: galleryItems) { _, items in
            guard !items.isEmpty, !processing else { return }
            processing = true
            Task {
                defer { processing = false; galleryItems = [] }
                do {
                    var batch = [Shot]()
                    for item in items.prefix(remaining) {
                        guard let data = try await item.loadTransferable(type: Data.self),
                              await HikingImageDecoder.shared.image(data, pixels: 120) != nil
                        else { throw HikingReviewError.unreadablePhoto }
                        batch.append(Shot(draft: HikingWaypointPhotoDraft(data)))
                    }
                    index = photos.count
                    photos += batch
                    reviewing = true
                    if mode == .conditions && !mediaOpen { expanded = true }
                } catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "recording.waypoint") } }
            }
        }
        .onAppear {
            if session.location == nil { session.requestMapLocation() }
            if mode == .conditions && anchor == nil { lockPositionIfAvailable() }
        }
        .onChange(of: session.location) {
            if mode == .conditions && anchor == nil { lockPositionIfAvailable() }
        }
    }

    private func lockPositionIfAvailable() {
        if let fix = try? HikingWaypointFix.validated(session.location) {
            anchor = fix
            onAnchor?(fix)
            distance = session.distanceMeters
        }
    }

    private var positionLabel: String {
        guard let anchor else { return mode == .conditions ? L10n.ui("等待定位") : L10n.ui("仅保存到活动相册") }
        var parts = [mode == .conditions ? L10n.ui("当前位置") : L10n.ui("拍摄位置")]
        if mode == .camera, let distance { parts.append(RecordingRouteDistance.text(distance)) }
        if (0...15).contains(anchor.verticalAccuracy), anchor.altitude.isFinite {
            parts.append(L10n.ui("海拔 {1} 米", "\(Int(anchor.altitude.rounded()))"))
        }
        return parts.joined(separator: " · ")
    }

    private var conditions: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L10n.ui("添加标记")).font(.title2.bold())
                Spacer()
                Button {
                    if !photos.isEmpty || !note.isEmpty || !placeName.isEmpty || !selected.isEmpty { confirmLeaving = true }
                    else { dismiss() }
                } label: {
                    Image(systemName: "xmark").font(.subheadline.bold()).foregroundStyle(.secondary)
                        .frame(width: 32, height: 32).background(Color(.systemGray6), in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel(L10n.ui("关闭"))
            }
            Label(positionLabel, systemImage: "location.fill").font(.subheadline).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    markerGrid
                    if !photos.isEmpty { strip(dark: false) }
                    if !trimmedName.isEmpty || !note.isEmpty {
                        Button { editingNote = true } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                if !trimmedName.isEmpty { Text(trimmedName).font(.headline) }
                                if !note.isEmpty { Text(note).font(.subheadline).foregroundStyle(.secondary) }
                            }.lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                                .background(Color(.systemGray6), in: .rect(cornerRadius: 12))
                        }
                    }
                    if anchor == nil, let warning = session.locationMessage {
                        Text(warning).font(.footnote).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 12)
            }.scrollBounceBehavior(.basedOnSize)
            Divider()
            markerActions
            Button { save() } label: {
                Text(L10n.ui("保存标记")).font(.headline)
                    .foregroundStyle(canSaveCondition ? Color.white : Color.secondary)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(canSaveCondition ? Color.outingGreen : Color(.systemGray5), in: Capsule())
            }.disabled(!canSaveCondition).accessibilityIdentifier("waypoint.saveConditions")
        }
        .buttonStyle(.plain).padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 8)
        .presentationBackground(Color(.systemBackground))
        .presentationDragIndicator(.visible)
        .presentationDetents([.height(Self.markerHeight), .large], selection: Binding(
            get: { expanded || typeSize.isAccessibilitySize ? .large : .height(Self.markerHeight) },
            set: { expanded = $0 == .large }
        ))
        .disabled(processing).overlay { if processing { ProgressView() } }
        .onChange(of: photos.count) { _, count in if count > 0 { expanded = true } }
        .photosPicker(isPresented: $pickingPhotos, selection: $galleryItems, maxSelectionCount: max(1, remaining),
                      selectionBehavior: .ordered, matching: .images)
        .sheet(isPresented: $editingNote, onDismiss: {
            if !trimmedName.isEmpty || !note.isEmpty { expanded = true }
        }) { markerNote }
    }

    private var markerGrid: some View {
        VStack(spacing: 12) {
            HStack {
                Text(allConditions ? L10n.ui("全部标记") : L10n.ui("常用标记")).font(.headline)
                Spacer()
                Button {
                    withAnimation(.snappy) {
                        allConditions.toggle()
                        expanded = allConditions || !photos.isEmpty || !note.isEmpty || !trimmedName.isEmpty
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(allConditions ? L10n.ui("收起") : L10n.ui("全部"))
                        Image(systemName: allConditions ? "chevron.up" : "chevron.right").font(.caption.bold())
                    }.foregroundStyle(Color.outingGreen).font(.subheadline.bold()).frame(minHeight: 44)
                }
            }
            let columns = typeSize.isAccessibilitySize ? 2 : 4
            let visible = WaypointMarkers.options.prefix(8) + WaypointMarkers.options.dropFirst(8).filter { allConditions || selected.contains($0.name) }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns), spacing: 16) {
                ForEach(visible, id: \.symbol) { item in
                    let on = selected.contains(item.name)
                    Button {
                        if on { selected.remove(item.name) } else { selected.insert(item.name) }
                    } label: {
                        VStack(spacing: 6) {
                            Text(verbatim: item.emoji).font(.system(size: 32))
                                .frame(width: 62, height: 62)
                                .background(on ? Color.outingGreen : Color(.systemGray6), in: Circle())
                                .overlay(alignment: .topTrailing) {
                                    if on {
                                        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                                            .foregroundStyle(Color.outingGreen).frame(width: 20, height: 20)
                                            .background(.white, in: Circle())
                                            .overlay(Circle().stroke(Color.outingGreen, lineWidth: 1))
                                    }
                                }
                            Text(L10n.ui(item.name)).font(.subheadline.weight(on ? .bold : .medium))
                                .foregroundStyle(on ? Color.outingGreen : Color.primary)
                                .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8)
                        }.frame(maxWidth: .infinity).contentShape(Rectangle())
                    }
                    .accessibilityLabel(L10n.ui(item.name))
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityIdentifier("waypoint.condition.\(item.symbol)")
                    .sensoryFeedback(.selection, trigger: on)
                }
            }
        }
    }

    private var markerActions: some View {
        HStack(spacing: 0) {
            Menu {
                Button(L10n.ui("拍摄照片"), systemImage: "camera", action: openCamera)
                Button(L10n.ui("从相册选择"), systemImage: "photo.on.rectangle") { pickingPhotos = true }
            } label: {
                Label(L10n.ui("添加照片"), systemImage: "camera").frame(maxWidth: .infinity, minHeight: 48)
            }.disabled(remaining == 0).accessibilityIdentifier("waypoint.addPhotos")
            Divider().frame(height: 20)
            Button { editingNote = true } label: {
                Label(note.isEmpty && trimmedName.isEmpty ? L10n.ui("添加备注") : L10n.ui("编辑备注"),
                      systemImage: "pencil").frame(maxWidth: .infinity, minHeight: 48)
            }.accessibilityIdentifier("waypoint.addNote")
        }.font(.body.weight(.medium)).foregroundStyle(.primary).padding(.vertical, 6)
    }

    private var markerNote: some View {
        NavigationStack {
            Form {
                TextField(L10n.ui("补充路况或提醒（选填）"), text: $note, axis: .vertical)
                    .lineLimit(3...6).accessibilityIdentifier("waypoint.note")
                TextField(L10n.ui("标记名称（选填）"), text: $placeName).accessibilityIdentifier("waypoint.name")
            }
            .navigationTitle(L10n.ui("备注")).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(L10n.ui("完成")) { editingNote = false } }
        }.presentationDetents([.medium, .large])
    }

    private struct CameraPermissionKey: Equatable {
        let scene: ScenePhase
        let reviewing: Bool
    }

    private var media: some View {
        Group {
            if reviewing && !photos.isEmpty { photoReview }
            else { cameraView }
        }
        .interactiveDismissDisabled()
        .photosPicker(isPresented: $galleryOpen, selection: $galleryItems, maxSelectionCount: max(1, remaining),
                      selectionBehavior: .ordered, matching: .images)
        .task(id: CameraPermissionKey(scene: scene, reviewing: reviewing)) {
            guard scene == .active, UIImagePickerController.isSourceTypeAvailable(.camera) else { return }
            cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)
            if !reviewing && cameraStatus == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .video)
                cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)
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
                    Text(UIImagePickerController.isSourceTypeAvailable(.camera) ? L10n.ui("需要相机权限") : L10n.ui("此设备没有可用相机")).font(.headline)
                    Text(L10n.ui("也可以从相册添加到本次徒步。")).font(.subheadline)
                    if cameraStatus == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
                        Link(L10n.ui("打开系统设置"), destination: url).buttonStyle(.bordered)
                    }
                }.multilineTextAlignment(.center).padding()
            }
            VStack {
                HStack {
                    Button {
                        if !photos.isEmpty { reviewing = true }
                        else if mode == .conditions { mediaOpen = false }
                        else { dismiss() }
                    } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44).background(.black.opacity(0.55), in: Circle())
                    }.accessibilityLabel(L10n.ui("关闭相机")).disabled(processing)
                    Spacer()
                }
                Spacer()
                if !processing {
                    HStack {
                        Button {
                            galleryOpen = true
                        } label: {
                            Image(systemName: "photo.on.rectangle").frame(width: 48, height: 48)
                                .background(.black.opacity(0.45), in: Circle())
                        }.accessibilityLabel(L10n.ui("从相册添加活动照片")).accessibilityIdentifier("waypoint.gallery")
                        Spacer()
                        if mode == .camera && (photos.isEmpty ? session.photoWaypointFix() == nil : anchor == nil) {
                            Text(L10n.ui("暂无定位，将保存到活动相册")).font(.caption)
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
            resetCamera(L10n.ui("拍照超时，请重新拍摄。"))
        }
    }

    private func beginCapture() -> Bool {
        guard !processing, remaining > 0 else { return false }
        let now = Date()
        guard let capture = session.photoCapture(at: now) else {
            feedback.error(L10n.ui("当前徒步无法保存照片，请核对账号和记录状态。"), source: "recording.waypoint")
            return false
        }
        pendingDistance = session.distanceMeters
        shutter = capture
        pendingFix = session.photoWaypointFix(at: now)
        captureID = UUID()
        processing = true
        return true
    }

    private func resetCamera(_ reason: String) {
        captureID = nil
        processing = false
        shutter = nil
        cameraID = UUID()
        feedback.error(reason, source: "recording.waypoint")
    }

    private func receivePhoto(_ image: UIImage) {
        guard captureID != nil else { return }
        captureID = nil
        processing = false
        guard let data = image.jpegData(compressionQuality: 0.88) else {
            resetCamera(L10n.ui("没有收到可保存的照片，请重新拍摄。"))
            return
        }
        if mode == .camera && photos.isEmpty {
            anchor = pendingFix
            distance = pendingDistance
        }
        photos.append(Shot(draft: HikingWaypointPhotoDraft(data), capture: shutter))
        shutter = nil
        index = photos.count - 1
        reviewing = true
    }

    private func openCamera() {
        cameraID = UUID()
        reviewing = false
        if mode == .conditions { mediaOpen = true }
    }

    private func strip(dark: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(Array(photos.enumerated()), id: \.element.id) { offset, shot in
                        Button {
                            index = offset
                            reviewing = true
                            if mode == .conditions { mediaOpen = true }
                        } label: {
                            DraftImage(bytes: shot.draft.photo, thumbnail: true)
                                .frame(width: 74, height: 74).clipShape(.rect(cornerRadius: 14))
                                .overlay {
                                    if dark && offset == index {
                                        RoundedRectangle(cornerRadius: 16).stroke(lime, lineWidth: 2).padding(-2)
                                    }
                                }
                        }.id(offset).accessibilityLabel(L10n.ui("照片 {1}", "\(offset + 1)"))
                    }
                    if remaining > 0 {
                        Button {
                            if dark { galleryOpen = true } else { openCamera() }
                        } label: {
                            Image(systemName: dark ? "plus" : "camera.badge.plus").font(.title2)
                                .frame(width: 74, height: 74)
                                .background(dark ? Color.white.opacity(0.15) : Color(.systemGray6), in: .rect(cornerRadius: 14))
                        }.accessibilityLabel(dark ? L10n.ui("从相册追加") : L10n.ui("拍摄照片"))
                    }
                }.padding(4)
            }.scrollIndicators(.hidden).defaultScrollAnchor(dark ? .center : .leading)
                .onChange(of: index, initial: true) {
                    if dark { proxy.scrollTo(index, anchor: .center) }
                }
        }.frame(height: 84)
    }

    private var currentDraft: Binding<HikingWaypointPhotoDraft?> {
        Binding(get: { photos.indices.contains(index) ? photos[index].draft : nil }, set: {
            if let draft = $0, photos.indices.contains(index) { photos[index].draft = draft }
        })
    }

    private var photoReview: some View {
        VStack(spacing: 12) {
            Text(L10n.ui("照片预览")).font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                .overlay(alignment: .leading) {
                    Button {
                        if mode == .conditions { mediaOpen = false } else { confirmLeaving = true }
                    } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44).background(.white.opacity(0.14), in: Circle())
                    }.accessibilityLabel(L10n.ui("关闭预览"))
                }
                .overlay(alignment: .trailing) {
                    Text("\(index + 1) / \(photos.count)").monospacedDigit()
                }.padding(.horizontal)
            TabView(selection: $index) {
                ForEach(Array(photos.enumerated()), id: \.element.id) { offset, shot in
                    DraftImage(bytes: shot.draft.photo, thumbnail: false).tag(offset)
                }
            }.tabViewStyle(.page(indexDisplayMode: .never))
                .overlay(alignment: .bottomLeading) {
                    Button { editingCaption = true } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Label(trimmedName.isEmpty ? L10n.ui("添加说明") : trimmedName, systemImage: "square.and.pencil")
                                .font(.headline).lineLimit(1)
                            Text(positionLabel).font(.subheadline)
                        }.padding().frame(maxWidth: .infinity, alignment: .leading)
                            .background(LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .top, endPoint: .bottom))
                    }
                }
            strip(dark: true).padding(.horizontal, 12)
            HStack {
                HikingWaypointMarkupTools(draft: currentDraft)
                Button { confirmDelete = true } label: { WaypointTool(title: L10n.ui("删除"), icon: "trash") }
            }.padding(.horizontal)
            HStack(spacing: 12) {
                Button(action: openCamera) {
                    Label(L10n.ui("继续拍摄"), systemImage: "camera").frame(maxWidth: .infinity, minHeight: 52)
                        .background(.white.opacity(0.16), in: Capsule())
                }.disabled(remaining == 0).opacity(remaining == 0 ? 0.4 : 1)
                    .accessibilityIdentifier("waypoint.continue")
                Button {
                    if mode == .conditions { mediaOpen = false }
                    else { save(albumOnly: anchor == nil) }
                } label: {
                    Text(L10n.ui("完成（{1}）", "\(photos.count)")).frame(maxWidth: .infinity, minHeight: 52)
                        .foregroundStyle(ink).background(lime, in: Capsule())
                }.accessibilityIdentifier("waypoint.savePhoto")
            }.font(.headline).padding(.horizontal).padding(.bottom, 8)
        }
        .foregroundStyle(.white).buttonStyle(.plain).background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark).disabled(processing).overlay { if processing { ProgressView().tint(.white) } }
        .confirmationDialog(L10n.ui("删除当前照片？"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(L10n.ui("删除"), role: .destructive) {
                guard photos.indices.contains(index) else { return }
                photos.remove(at: index)
                index = min(index, max(0, photos.count - 1))
                if photos.isEmpty {
                    if mode == .conditions { mediaOpen = false }
                    else { anchor = nil; distance = nil; openCamera() }
                }
            }
        }
        .confirmationDialog(L10n.ui("放弃这组照片及标注？"), isPresented: $confirmLeaving, titleVisibility: .visible) {
            Button(L10n.ui("放弃照片"), role: .destructive) { dismiss() }
            Button(L10n.ui("继续编辑"), role: .cancel) {}
        }
        .sheet(isPresented: $editingCaption) {
            NavigationStack {
                Form {
                    if anchor != nil || mode == .conditions { TextField(L10n.ui("标记名称"), text: $placeName) }
                    TextField(L10n.ui("补充说明"), text: $note, axis: .vertical).lineLimit(2...5)
                        .accessibilityIdentifier("waypoint.photoNote")
                }.navigationTitle(L10n.ui("添加说明")).navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button(L10n.ui("完成")) { editingCaption = false } }
            }.presentationDetents([.medium, .large])
        }
    }

    private func savedMessage(albumOnly: Bool) -> String {
        guard albumOnly || !photos.isEmpty else { return L10n.ui("已保存到活动地图") }
        if let photoCloud, photoCloud.isEnabled, photoCloud.waitingForPhotoNetwork {
            return photoCloud.wifiOnly ? L10n.ui("照片已保存，等待 Wi-Fi") : L10n.ui("照片已保存，等待联网")
        }
        return albumOnly ? L10n.ui("已保存到活动相册") : L10n.ui("照片已保存")
    }

    private func save(albumOnly: Bool = false) {
        guard !processing else { return }
        processing = true
        Task {
            defer { processing = false }
            do {
                let caption = note.trimmingCharacters(in: .whitespacesAndNewlines)
                if albumOnly {
                    // Consume only committed photos so a retry cannot duplicate an earlier success.
                    while let shot = photos.first {
                        try await session.saveUnlocatedPhoto(shot.draft.photo, capture: shot.capture,
                                                            markup: shot.draft.markup, note: caption)
                        photos.removeFirst()
                        index = 0
                    }
                } else {
                    guard let anchor else {
                        session.requestMapLocation()
                        throw HikingWaypointFix.Unavailable.missing
                    }
                    let items = WaypointMarkers.options.filter { selected.contains($0.name) }
                    let labels = items.map { L10n.ui($0.name) }.joined(separator: L10n.usesChinese ? "、" : ", ")
                    let title = trimmedName.isEmpty ? (labels.isEmpty ? L10n.ui("地点照片") : labels) : trimmedName
                    let details = [trimmedName.isEmpty ? "" : labels, caption].filter { !$0.isEmpty }.joined(separator: "\n")
                    var attachments = [HikingWaypointAttachment]()
                    for shot in photos {
                        let bytes = shot.draft.photo
                        attachments.append(.init(data: bytes, digest: await HikingReviewPhotos.digest(bytes),
                                                 capture: shot.capture, markup: shot.draft.markup))
                    }
                    let first = attachments.first
                    try session.addWaypoint(title: title, note: details, symbol: items.first?.symbol ?? (mode == .camera ? "camera.fill" : "mappin"),
                                            location: anchor, photo: first?.data, photoDigest: first?.digest,
                                            capture: first?.capture, distanceAtCapture: distance, markup: first?.markup,
                                            additionalPhotos: Array(attachments.dropFirst()))
                }
                // One confirmation per committed batch. Restoring an old track must never simulate a save.
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                if !session.usingTestTrack {
                    feedback.success(savedMessage(albumOnly: albumOnly), source: "recording.waypoint")
                }
                dismiss()
            } catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "recording.waypoint") } }
        }
    }
}

private struct DraftImage: View {
    let bytes: Data
    let thumbnail: Bool
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        GeometryReader { box in
            ZStack {
                if let image {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: thumbnail ? .fill : .fit)
                } else if failed { Image(systemName: "photo.badge.exclamationmark") }
                else { ProgressView() }
            }.frame(width: box.size.width, height: box.size.height).clipped()
        }.task(id: bytes) {
            let result = await HikingImageDecoder.shared.image(bytes, pixels: thumbnail ? 220 : 1600)
            guard !Task.isCancelled else { return }
            image = result
            failed = result == nil
        }
    }
}
