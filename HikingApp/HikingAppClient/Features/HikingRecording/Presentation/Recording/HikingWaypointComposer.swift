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
    let waypointPosition: HikingWaypointMapPosition
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var selected = Set<String>()
    @State private var placeName = ""
    @State private var note = ""
    @State private var cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var camera = HikingShutter()
    @State private var galleryOpen = false
    @State private var galleryItem: PhotosPickerItem?
    @State private var frozenLocation: CLLocation?
    @State private var pendingPhoto: Data?
    @State private var processing = false
    @State private var message: String?
    @State private var savedPhotos = 0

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
            if mode == .camera { cameraView } else { conditions }
        }
        .interactiveDismissDisabled(processing || pendingPhoto != nil)
        .alert("地点标记", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            if pendingPhoto != nil { Button("重试保存") { persistPhoto() } }
            Button("好") { message = nil }
        } message: { Text(message ?? "") }
        .onAppear {
            if waypointPosition.location == nil { session.requestMapLocation() }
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
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44).background(.quaternary, in: Circle())
                }.accessibilityLabel("关闭")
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
                    try session.addWaypoint(title: title, note: details, symbol: items.first?.1 ?? "mappin", location: fix, photo: nil)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    dismiss()
                } catch { message = error.localizedDescription }
            } label: {
                Text("保存").font(.headline).foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 48)
                    .background(canSaveCondition ? ink : .gray, in: Capsule())
            }.disabled(!canSaveCondition).accessibilityIdentifier("waypoint.saveConditions")
        }.buttonStyle(.plain).foregroundStyle(ink).padding(20).padding(.top, 8)
    }

    private var cameraView: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if canUseCamera {
                HikingCameraCapture(shutter: camera, onCapture: receivePhoto)
                    .ignoresSafeArea().accessibilityHidden(true)
                GeometryReader { geo in
                    let side = min(geo.size.width * 0.9, geo.size.height * 0.6)
                    Path { p in
                        let rect = CGRect(x: (geo.size.width - side) / 2, y: (geo.size.height - side) / 2,
                                          width: side, height: side)
                        for (x, dx) in [(rect.minX, 1.0), (rect.maxX, -1.0)] {
                            for (y, dy) in [(rect.minY, 1.0), (rect.maxY, -1.0)] {
                                p.move(to: CGPoint(x: x + 20 * dx, y: y))
                                p.addLine(to: CGPoint(x: x, y: y))
                                p.addLine(to: CGPoint(x: x, y: y + 20 * dy))
                            }
                        }
                    }.stroke(.white.opacity(0.75), lineWidth: 2)
                }.allowsHitTesting(false).accessibilityHidden(true)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "camera").font(.largeTitle)
                    Text(UIImagePickerController.isSourceTypeAvailable(.camera) ? "需要相机权限" : "此设备没有可用相机").font(.headline)
                    Text("也可以从相册选择照片，标记到当前位置。").font(.subheadline)
                    if cameraStatus == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
                        Link("打开系统设置", destination: url).buttonStyle(.bordered)
                    }
                }.multilineTextAlignment(.center).padding()
            }
            VStack {
                HStack {
                    Button {
                        if pendingPhoto != nil { message = "照片尚未保存。可重试保存，或丢弃后关闭。" }
                        else { dismiss() }
                    } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44).background(.black.opacity(0.55), in: Circle())
                    }.accessibilityLabel("关闭相机").disabled(processing)
                    Spacer()
                    if savedPhotos > 0 {
                        Label("已保存 \(savedPhotos) 张", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.bold()).padding(8).background(.black.opacity(0.6), in: Capsule())
                    }
                    if canUseCamera && UIImagePickerController.isCameraDeviceAvailable(.front) && UIImagePickerController.isCameraDeviceAvailable(.rear) {
                        Button { camera.flip() } label: {
                            Image(systemName: "camera.rotate").frame(width: 44, height: 44).background(.black.opacity(0.55), in: Circle())
                        }.accessibilityLabel("切换前后摄像头").disabled(processing)
                    }
                }
                Spacer()
                if pendingPhoto != nil {
                    HStack {
                        Button("丢弃这张照片") { pendingPhoto = nil; frozenLocation = nil }
                        Button("重试保存") { persistPhoto() }
                    }.buttonStyle(.borderedProminent)
                } else {
                    ZStack {
                        HStack {
                            Button {
                                guard let fix = captureLocation() else { return }
                                frozenLocation = fix
                                galleryOpen = true
                            } label: {
                                Image(systemName: "photo.on.rectangle").frame(width: 48, height: 48)
                                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
                            }.accessibilityLabel("从相册添加地点照片").accessibilityIdentifier("waypoint.gallery")
                            Spacer()
                        }
                        if canUseCamera {
                            Button {
                                guard let fix = captureLocation() else { return }
                                frozenLocation = fix
                                processing = camera.capture()
                                if !processing { message = "相机尚未准备好，请稍后重试。" }
                            } label: {
                                Circle().fill(.white).padding(5).overlay(Circle().stroke(.white, lineWidth: 3)).frame(width: 70, height: 70)
                            }.accessibilityLabel("拍照并保存地点标记").accessibilityIdentifier("waypoint.shutter")
                        }
                        if processing { ProgressView().tint(.gray) }
                    }.disabled(processing)
                }
            }.padding(20)
        }.foregroundStyle(.white).buttonStyle(.plain)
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
                    pendingPhoto = data
                    persistPhoto()
                } catch { message = error.localizedDescription }
            }
        }
    }

    private func captureLocation() -> CLLocation? {
        do {
            return try HikingWaypointFix.validated(waypointPosition.location)
        } catch {
            session.requestMapLocation()
            message = error.localizedDescription
            return nil
        }
    }

    private func receivePhoto(_ image: UIImage?) {
        processing = false
        guard let data = image?.jpegData(compressionQuality: 0.88) else {
            message = "没有收到可保存的照片，请重新拍摄。"
            return
        }
        pendingPhoto = data
        persistPhoto()
    }

    private func persistPhoto() {
        guard let photo = pendingPhoto, let fix = frozenLocation else { return }
        do {
            try session.addWaypoint(title: "地点照片", note: "", symbol: "camera.fill", location: fix, photo: photo)
            savedPhotos += 1
            frozenLocation = nil
            pendingPhoto = nil
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch { message = error.localizedDescription }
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

private final class HikingShutter {
    weak var picker: UIImagePickerController?
    func flip() {
        guard let picker else { return }
        let other: UIImagePickerController.CameraDevice = picker.cameraDevice == .front ? .rear : .front
        if UIImagePickerController.isCameraDeviceAvailable(other) { picker.cameraDevice = other }
    }
    func capture() -> Bool {
        guard let picker, picker.viewIfLoaded?.window != nil else { return false }
        picker.takePicture()
        return true
    }
}

private struct HikingCameraCapture: UIViewControllerRepresentable {
    let shutter: HikingShutter
    let onCapture: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCapture: onCapture) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.showsCameraControls = false
        picker.delegate = context.coordinator
        shutter.picker = picker
        return picker
    }
    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {
        context.coordinator.onCapture = onCapture
    }
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        var onCapture: (UIImage?) -> Void
        init(onCapture: @escaping (UIImage?) -> Void) { self.onCapture = onCapture }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onCapture(info[.originalImage] as? UIImage)
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onCapture(nil) }
    }
}
