import SwiftUI

struct HikingWaypointPhotoDraft {
    let original: Data
    private(set) var rendered: Data?
    private(set) var markup: HikingPhotoMarkup?
    private var committed: SecondCameraImageEditingSession?

    init(_ bytes: Data) { original = bytes }

    var photo: Data { rendered ?? original }

    // Edit a separate model so cancelling a second pass keeps the last accepted draft.
    func begin() throws -> SecondCameraImageEditingSession {
        guard let image = UIImage(data: original) else { throw HikingWaypointError.invalidPhoto }
        let next = try SecondCameraEditorAttachmentFactory.makeSecondCameraImageEditingSession(from: image)
        if let model = committed?.model {
            next.model.replace(transform: model.currentTransform())
            for item in model.items() { next.model.append(item: item) }
        }
        return next
    }

    mutating func accept(_ image: UIImage, session: SecondCameraImageEditingSession) throws {
        guard let data = image.jpegData(compressionQuality: 0.92) else { throw HikingWaypointError.invalidPhoto }
        let layers = try JSONEncoder().encode(WaypointLayers(session.model))
        committed = session
        rendered = data
        markup = HikingPhotoMarkup(original: original, layers: layers)
    }
}

private struct WaypointLayers: Encodable {
    struct Layer: Encodable {
        let kind: String
        let points: [CGPoint]
        let width: CGFloat
        let rgba: [CGFloat]?
        var text: String?
        var rotation: CGFloat?
        var scale: CGFloat?
        var fontSize: CGFloat?
        var referenceWidth: CGFloat?
        var style: String?
        var decoration: String?
    }
    let version = 1
    let sourceSize: CGSize
    let outputSize: CGSize
    let translation: CGPoint
    let rotation: CGFloat
    let scale: CGFloat
    let flipped: Bool
    let layers: [Layer]

    init(_ model: SecondCameraImageEditorModel) {
        let transform = model.currentTransform()
        sourceSize = model.srcImageSizePixels
        outputSize = transform.outputSizePixels
        translation = transform.unitTranslation
        rotation = transform.rotationRadians
        scale = transform.scaling
        flipped = transform.isFlipped
        func components(_ color: UIColor?) -> [CGFloat]? {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard color?.getRed(&r, green: &g, blue: &b, alpha: &a) == true else { return nil }
            return [r,g,b,a]
        }
        layers = model.items().compactMap { item in
            if let pen = item as? SecondCameraImageEditorStrokeItem {
                return Layer(kind: String(describing: pen.strokeType), points: pen.unitSamples,
                             width: pen.unitStrokeWidth, rgba: components(pen.color))
            }
            if let label = item as? SecondCameraImageEditorTextItem {
                return Layer(kind: "text", points: [label.unitCenter], width: label.unitWidth,
                             rgba: components(label.color.color), text: label.text, rotation: label.rotationRadians,
                             scale: label.scaling, fontSize: label.fontSize, referenceWidth: label.fontReferenceImageWidth,
                             style: String(describing: label.textStyle), decoration: String(describing: label.decorationStyle))
            }
            return nil
        }
    }
}

struct HikingWaypointMarkupTools: View {
    @Binding var draft: HikingWaypointPhotoDraft?
    @State private var editor: SecondCameraImageEditingSession?
    @State private var showing = false
    @Environment(\.appFeedback) private var feedback

    private func reportFailure() {
        feedback.error(L10n.ui("无法处理照片，已保留之前的草稿。"), source: "recording.markup")
    }
    @State private var reset = false

    @State private var crop = false

    private func edit(cropping: Bool) {
        do {
            crop = cropping
            editor = try draft?.begin()
            showing = editor != nil
        } catch { reportFailure() }
    }

    var body: some View {
        HStack {
            Button { edit(cropping: false) } label: {
                WaypointTool(title: L10n.ui("标注"), icon: "pencil.tip.crop.circle")
            }.accessibilityIdentifier("waypoint.markup")
            Button { edit(cropping: true) } label: {
                WaypointTool(title: L10n.ui("裁剪"), icon: "crop")
            }
            if draft?.markup != nil {
                Button { reset = true } label: { WaypointTool(title: L10n.ui("还原"), icon: "arrow.uturn.backward") }
            }
        }
        .confirmationDialog(L10n.ui("还原为原图？"), isPresented: $reset, titleVisibility: .visible) {
            Button(L10n.ui("还原原图"), role: .destructive) {
                if let source = draft?.original { draft = HikingWaypointPhotoDraft(source) }
            }
        }
        .fullScreenCover(isPresented: $showing, onDismiss: { editor = nil }) {
            if let editor {
                WaypointEditor(crop: crop,
                    model: editor.model, onDismiss: { showing = false }, onChatResult: { result in
                        switch result {
                        case .completed(let image):
                            do { try draft?.accept(image, session: editor) }
                            catch { reportFailure() }
                        case .cancelled: break
                        case .failed: reportFailure()
                        }
                        showing = false
                    })
                    .ignoresSafeArea().interactiveDismissDisabled()
            }
        }
    }
}

struct WaypointTool: View {
    let title: String
    let icon: String
    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: icon).font(.title3)
            Text(title).font(.caption)
        }.frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
    }
}

// Use the editing engine only. The waypoint flow owns its draft, navigation and result.
private struct WaypointEditor: UIViewControllerRepresentable {
    let crop: Bool
    let model: SecondCameraImageEditorModel
    let onDismiss: () -> Void
    let onChatResult: (SecondCameraImageEditorViewController.ChatResult) -> Void

    func makeUIViewController(context: Context) -> SecondCameraImageEditorViewController {
        let editor = SecondCameraImageEditorViewController(model: model, secondCameraStickerSheetDelegate: nil)
        editor.feedback = context.environment.appFeedback
        editor.startCroppingOnViewAppear = crop
        editor.onChatResult = onChatResult
        editor.secondCameraFullScreenCoverDismissHandler = onDismiss
        return editor
    }

    func updateUIViewController(_ editor: SecondCameraImageEditorViewController, context: Context) {
        editor.feedback = context.environment.appFeedback
    }
}
