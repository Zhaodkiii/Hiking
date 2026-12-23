import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct AccountAvatarEntry: View {
    @Environment(\.destinationAPI) private var api
    let owner: Int64
    var compact = false
    var body: some View {
        if let api, api.accountID == owner {
            AvatarControls(api: api, owner: owner, compact: compact).id(owner)
        } else { Image(systemName: "person.crop.circle") }
    }
}

private struct AvatarControls: View {
    @Environment(\.scenePhase) private var phase
    private struct RefreshKey: Equatable {
        let phase: ScenePhase
        let pendingID: String?
    }
    @State private var model: AvatarTransfer
    @State private var choice: PhotosPickerItem?
    @State private var library = false
    @State private var camera = false
    @Namespace private var photoTransition
    @State private var preview = false
    @State private var denied = false
    @State private var localPreview: UIImage?
    @State private var remove = false
    @State private var preparing = false
    @State private var crop: CropInput?
    let compact: Bool

    init(api: DestinationAPI, owner: Int64, compact: Bool) {
        _model = State(initialValue: AvatarTransfer(api: api, owner: owner))
        self.compact = compact
    }

    private var portrait: some View {
        let current = model.state?.current
        let side: CGFloat = compact ? 40 : 80
        return ZStack {
            Circle().fill(.teal.opacity(0.14))
            Image(systemName: "person.fill").font(.system(size: side * 0.45)).foregroundStyle(.teal)
            if !compact, let localPreview, model.progress != nil || model.state?.pending?.uploadId == model.localUploadID && model.localUploadID != nil {
                Image(uiImage: localPreview).resizable().scaledToFill()
            } else {
                AvatarPhoto(url: compact ? current?.smallUrl : current?.largeUrl, owner: model.scope)
            }
        }
        .frame(width: side, height: side).clipShape(Circle())
    }

    var body: some View {
        Group {
            if compact { portrait }
            else {
                VStack(spacing: 8) {
                    if let progress = model.progress {
                        portrait
                        ProgressView(value: progress).frame(maxWidth: 180)
                        Text(progress < 1 ? "正在上传 \(Int(progress * 100))%" : "正在确认上传…")
                            .font(.caption).monospacedDigit()
                        Button("取消上传", role: .cancel) { Task { await model.remove(cancelOnly: true) } }
                    } else if preparing {
                        ProgressView("正在读取照片…")
                    } else {
                        Menu {
                            if model.state?.canUpload == true {
                                Button("从相册选择", systemImage: "photo") { library = true }
                                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                                    Button("拍照", systemImage: "camera") {
                                        Task {
                                            if await AVCaptureDevice.requestAccess(for: .video) { camera = true }
                                            else { denied = true }
                                        }
                                    }
                                }
                            }
                            if model.state?.current?.largeUrl != nil {
                                Button("查看当前头像", systemImage: "person.crop.square") { preview = true }
                            }
                            Button("刷新头像", systemImage: "arrow.clockwise") {
                                Task { model.warning = nil; await model.refresh() }
                            }
                            if model.state?.current != nil {
                                Button("移除头像", systemImage: "trash", role: .destructive) { remove = true }
                            }
                        } label: {
                            VStack(spacing: 5) {
                                portrait.matchedTransitionSource(id: 0, in: photoTransition)
                                Text(model.state?.current == nil ? "设置头像" : "更换头像").font(.subheadline)
                            }
                        }
                        if model.state?.canUpload == false { Text("当前账号暂不可上传头像").font(.caption) }
                        if model.retry { Button("继续上传") { model.resume() } }
                        if let pending = model.state?.pending {
                            Text(pending.state == "allocated" ? "等待上传" : "正在校验图片…").font(.caption)
                            Button("取消本次更换", role: .destructive) { Task { await model.remove(cancelOnly: true) } }
                        } else if model.state?.lastResult?.state == "rejected" {
                            Text("图片校验失败，请重新选择。").font(.caption)
                        } else if model.state?.lastResult?.state == "expired" {
                            Text("上次上传已过期，请重新选择。").font(.caption)
                        }
                    }
                    if let warning = model.warning { Text(warning).font(.caption).foregroundStyle(.secondary) }
                }
                .imagePreviewPresentation(isPresented: $preview, in: photoTransition) {
                    NavigationStack {
                        AvatarPhoto(url: model.state?.current?.largeUrl, owner: model.scope).aspectRatio(1, contentMode: .fit)
                            .clipped().padding().navigationTitle("当前头像").navigationBarTitleDisplayMode(.inline)
                            .toolbar { Button("完成") { preview = false } }
                    }.presentationDetents([.medium, .large])
                }
                .alert("无法使用相机", isPresented: $denied) {
                    Button("打开设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    Button("从相册选择") { library = true }
                    Button("取消", role: .cancel) {}
                } message: { Text("请在系统设置中允许相机访问，或改从相册选择。") }
                .onChange(of: model.state?.avatarRevision) { old, new in
                    if old != nil, old != new, model.state?.current != nil {
                        UIAccessibility.post(notification: .announcement, argument: "头像已更新")
                    }
                }
                .photosPicker(isPresented: $library, selection: $choice, matching: .images)
                .task(id: choice) {
                    guard let choice else { return }
                    preparing = true
                    defer { preparing = false; self.choice = nil }
                    guard let data = try? await choice.loadTransferable(type: Data.self),
                          let image = await CropInput.decode(data), !Task.isCancelled else {
                        model.warning = "无法读取照片，请选择清晰的静态照片或检查 iCloud 网络。"
                        return
                    }
                    crop = CropInput(image: image)
                }
                .fullScreenCover(isPresented: $camera) {
                    AvatarCamera { image in
                        camera = false
                        if let image { crop = CropInput(image: image) }
                    }.ignoresSafeArea()
                }
                .sheet(item: $crop) { input in
                    AvatarCrop(image: input.image) { data, side in
                        model.warning = nil
                        localPreview = UIImage(data: data)
                        model.upload(data, side: side)
                    }
                }
                .confirmationDialog("移除头像并取消正在进行的更换？", isPresented: $remove, titleVisibility: .visible) {
                    Button("移除头像", role: .destructive) { Task { await model.remove(cancelOnly: false) } }
                }
            }
        }
        // A newly submitted avatar should leave the idle 45-second cadence immediately.
        .task(id: RefreshKey(phase: phase, pendingID: model.state?.pending?.uploadId)) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                if model.progress == nil { await model.refresh() }
                do { try await Task.sleep(for: .seconds(model.state?.pending == nil ? 45 : 1)) }
                catch { break }
            }
        }
        .onDisappear { model.stop() }
    }
}

private struct CropInput: Identifiable {
    let id = UUID()
    let image: UIImage
    @concurrent static func decode(_ data: Data) async -> UIImage? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let type = CGImageSourceGetType(source) as String?,
              [UTType.jpeg.identifier, UTType.png.identifier, UTType.heic.identifier].contains(type),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              min(width,height) >= 256, width <= 48_000_000 / height,
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 4096
              ] as CFDictionary), min(cg.width, cg.height) >= 256 else { return nil }
        return UIImage(cgImage: cg)
    }
}

struct AvatarCrop: View {
    @Environment(\.dismiss) private var dismiss
    let image: UIImage
    let save: (Data, Int) -> Void
    @State private var offset = CGSize.zero
    @State private var zoom = 1.0
    @GestureState private var drag = CGSize.zero
    @GestureState private var pinch: CGFloat = 1
    @State private var failed = false

    private func frame(_ side: CGFloat) -> CGRect {
        let scale = side / min(image.size.width, image.size.height) * min(4, max(1, zoom * pinch))
        let w = image.size.width * scale, h = image.size.height * scale
        return CGRect(x: min(0, max(side-w, (side-w)/2 + offset.width * side + drag.width)),
                      y: min(0, max(side-h, (side-h)/2 + offset.height * side + drag.height)),
                      width: w, height: h)
    }

    static func jpeg(_ image: UIImage, rect: CGRect, side: Int) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: side, height: side)
        let photo = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            image.draw(in: rect)
        }
        return [0.88, 0.76, 0.6].lazy.compactMap { photo.jpegData(compressionQuality: $0) }
            .first { $0.count <= 2097152 }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    GeometryReader { proxy in
                        let side = proxy.size.width
                        let rect = frame(side)
                        ZStack(alignment: .topLeading) {
                            Color.white
                            Image(uiImage: image).resizable().frame(width: rect.width, height: rect.height)
                                .offset(x: rect.minX, y: rect.minY)
                        }
                        .frame(width: side, height: side).clipShape(Circle()).contentShape(Circle())
                        .gesture(DragGesture().updating($drag) { value, state, _ in state = value.translation }
                            .onEnded { value in
                                let x = (rect.width-side)/2, y = (rect.height-side)/2
                                offset = CGSize(width: min(x,max(-x,offset.width*side+value.translation.width))/side,
                                                height: min(y,max(-y,offset.height*side+value.translation.height))/side)
                            })
                        .simultaneousGesture(MagnifyGesture().updating($pinch) { value, state, _ in state = value.magnification }
                            .onEnded { zoom = min(4,max(1,zoom * $0.magnification)) })
                    }.aspectRatio(1, contentMode: .fit)
                    Slider(value: $zoom, in: 1...4).accessibilityLabel("缩放头像")
                    Button("重置") { zoom = 1; offset = .zero }
                    Text("拖动或双指缩放来调整头像").font(.subheadline)
                    Text("头像会显示在个人资料、聊天和已授权的位置共享中。更换头像不会开启位置共享。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if failed { Text("图片处理失败，请尝试其他照片。") }
                }.padding()
            }
            .navigationTitle("调整头像").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let side = min(1024, Int(min(image.size.width, image.size.height) * image.scale))
                        guard let data = Self.jpeg(image, rect: frame(CGFloat(side)), side: side) else { failed = true; return }
                        save(data, side)
                        dismiss()
                    }
                }
            }
        }
    }
}

private struct AvatarCamera: UIViewControllerRepresentable {
    let finish: (UIImage?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let finish: (UIImage?) -> Void
        init(finish: @escaping (UIImage?) -> Void) { self.finish = finish }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { finish(nil) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            finish(info[.originalImage] as? UIImage)
        }
    }
}
