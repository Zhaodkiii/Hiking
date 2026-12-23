import UIKit
import XCTest
@testable import HikingApp

nonisolated final class ChatCameraTests: XCTestCase {
    @MainActor private func sampleImage() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 128, height: 128), format: format).image { context in
            for x in 0..<128 {
                (x.isMultiple(of: 2) ? UIColor.red : UIColor.blue).setFill()
                context.fill(CGRect(x: x, y: 0, width: 1, height: 128))
            }
        }
    }

    @MainActor func testChatBudgetDoesNotAffectStandaloneAndDoesNotTruncate() throws {
        let store = SecondCameraMultiCaptureStore()
        store.chatSession = ChatCameraSession(limit: 2, requestAlbum: { _, _ in XCTFail() }, completion: { _ in XCTFail() })
        let item = SecondCameraPickedMedia.image(sampleImage(), assetIdentifier: nil)
        store.appendLibrary([item, item, item])
        XCTAssertTrue(store.isEmpty)
        store.appendCamera(try XCTUnwrap(item.customCameraMedia))
        XCTAssertEqual(store.remainingCapacity, 1)
        store.appendLibrary([item])
        XCTAssertFalse(store.canAddMore)
        store.remove(id: try XCTUnwrap(store.selectedID))
        XCTAssertEqual(store.remainingCapacity, 1)
        XCTAssertEqual(SecondCameraMultiCaptureStore().remainingCapacity, 10)
    }

    @MainActor func testMissingEditLayerFailsClosedEvenWhenSourceIsAvailable() throws {
        let session = try SecondCameraEditorAttachmentFactory.makeSecondCameraImageEditingSession(from: sampleImage())
        session.model.requiresCompleteRender = true
        session.model.append(item: SecondCameraImageEditorStrokeItem(strokeType: .pen, unitSamples: [], unitStrokeWidth: 0.1))
        XCTAssertNil(session.model.renderOutput())
        XCTAssertNil(SecondCameraImageRenderer.renderSecondCameraEditedPhoto(from: session.approvalItem, options: session.outputOptions))
    }

    @MainActor func testNewToolsAreIncludedInFlattenedOutputAndUndo() throws {
        for tool in [SecondCameraImageEditorStrokeItem.StrokeType.arrow, .rectangle, .ellipse, .mosaic] {
            let session = try SecondCameraEditorAttachmentFactory.makeSecondCameraImageEditingSession(from: sampleImage())
            let model = session.model
            model.requiresCompleteRender = true
            let before = try XCTUnwrap(model.renderOutput()?.pngData())
            model.append(item: SecondCameraImageEditorStrokeItem(
                color: .white, strokeType: tool, unitSamples: [CGPoint(x: 0.2, y: 0.3), CGPoint(x: 0.7, y: 0.8)], unitStrokeWidth: 0.12
            ))
            XCTAssertNotEqual(try XCTUnwrap(model.renderOutput()?.pngData()), before)
            model.undo()
            XCTAssertEqual(try XCTUnwrap(model.renderOutput()?.pngData()), before)
            model.redo()
            XCTAssertNotEqual(try XCTUnwrap(model.renderOutput()?.pngData()), before)
        }
    }

    @MainActor func testSpeechReplacesWholeUTF16SelectionAndPreservesSurroundingText() {
        let text = "去👨‍👩‍👧‍👦爬山"
        let range = (text as NSString).range(of: "👨‍👩‍👧‍👦")
        let (updated, cursor) = ChatDraftEditor.replacingSelection(in: text, range: range, with: "🏕️附近")
        XCTAssertEqual(updated, "去🏕️附近爬山")
        XCTAssertEqual(cursor, NSRange(location: "去🏕️附近".utf16.count, length: 0))
        let (recovered, _) = ChatDraftEditor.replacingSelection(in: text, range: NSRange(location: 999, length: 0), with: "！")
        XCTAssertEqual(recovered, text + "！")
    }

    @MainActor func testOutdoorSearchReturnsOnlyCompleteGraphemes() {
        XCTAssertTrue(ChatEmojiIndex.filter("山").contains("🏔️"))
        XCTAssertTrue(ChatEmojiIndex.filter("家庭").contains("👨‍👩‍👧‍👦"))
        XCTAssertTrue(ChatEmojiIndex.filter("不存在的搜索词").isEmpty)
        XCTAssertTrue(ChatEmojiIndex.filter("").allSatisfy { $0.count == 1 })
    }

    @MainActor func testEmojiPanelReuseRequiresMatchingAccountAndKeyboardHeight() {
        let panel = ChatEmojiKeyboard(width: 402, height: 314, accountID: 41)
        XCTAssertTrue(panel.canReuse(height: 314, accountID: 41))
        XCTAssertFalse(panel.canReuse(height: 314, accountID: 42))
        XCTAssertFalse(panel.canReuse(height: 260, accountID: 41))
    }

    @MainActor func testRepeatedSendDoesNotOpenMicrophone() throws {
        let bar = ChatInputBar(frame: CGRect(x: 0, y: 0, width: 340, height: 46))
        var actions = [String]()
        var sends = 0
        bar.onTool = { actions.append($0) }
        bar.onSubmit = { sends += 1; return true }
        bar.update(draft: "集合", prompt: "", enabled: true, focus: false)
        let send = try XCTUnwrap(bar.subviews.first { $0.accessibilityIdentifier == "chat.send" } as? UIButton)
        let microphone = try XCTUnwrap(bar.subviews.first { $0.accessibilityIdentifier == "chat.speech" } as? UIButton)
        send.sendActions(for: .touchUpInside)
        XCTAssertFalse(microphone.isHidden)
        microphone.sendActions(for: .touchUpInside)
        XCTAssertEqual(sends, 1)
        XCTAssertTrue(actions.isEmpty)
        bar.update(draft: "第二条", prompt: "", enabled: true, focus: false)
        send.sendActions(for: .touchUpInside)
        XCTAssertEqual(sends, 2)
    }
}
