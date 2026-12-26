import QuickLook
import SwiftUI
import XCTest
@testable import HikingApp

nonisolated final class UnifiedFilePreviewTests: XCTestCase {
    @MainActor private var png: Data {
        UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }

    @MainActor func testTypedPreviewFilesPreserveOriginalAndCleanUp() async throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: source) }
        let bytes = png
        try bytes.write(to: source)
        var files: PreviewImageFiles? = PreviewImageFiles()
        let local = try await files!.image(at: source, title: "标记")
        let remote = try await files!.image(data: bytes, title: "聊天")
        for item in [local, remote] {
            XCTAssertEqual(item.fileURL.pathExtension, "png")
            XCTAssertEqual(try Data(contentsOf: item.fileURL), bytes)
            XCTAssertTrue(QLPreviewController.canPreview(item.fileURL as NSURL))
        }
        files = nil
        XCTAssertFalse(local.isLocalFileAvailable)
        XCTAssertFalse(remote.isLocalFileAvailable)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    @MainActor func testInvalidImageRejected() async {
        do {
            _ = try await PreviewImageFiles().image(data: Data("bad".utf8), title: "无效")
            XCTFail("Invalid bytes should not reach Quick Look")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cannotDecodeContentData)
        }
    }

    @MainActor func testQuickLookLoadsSelectedPageAndNextPageOnDemand() async throws {
        let bytes = png
        var pages = [Int]()
        let preview = UnifiedFilePreview(count: 3, startIndex: 1, style: .quickLook) { page, files in
            pages.append(page)
            return try await files.image(data: bytes, title: "照片 \(page)")
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil }
        let host = UIHostingController(rootView: preview)
        window.rootViewController = host
        window.isHidden = false
        func find(_ root: UIViewController) -> QLPreviewController? {
            if let preview = root as? QLPreviewController { return preview }
            for child in root.children {
                if let preview = find(child) { return preview }
            }
            return nil
        }
        for _ in 0..<60 where find(host) == nil { try await Task.sleep(for: .milliseconds(50)) }
        let controller = try XCTUnwrap(find(host))
        XCTAssertEqual(controller.currentPreviewItemIndex, 1)
        XCTAssertEqual(pages, [1])
        controller.currentPreviewItemIndex = 2
        for _ in 0..<60 where controller.currentPreviewItem?.previewItemURL == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(pages, [1, 2])
        XCTAssertEqual(controller.currentPreviewItemIndex, 2)
        XCTAssertNotNil(controller.currentPreviewItem?.previewItemURL)
    }

    @MainActor func testOnlyImageGalleriesUseCameraStyle() {
        let image = FilePreviewInput(fileURL: URL(fileURLWithPath: "/photo.jpg"))
        let pdf = FilePreviewInput(fileURL: URL(fileURLWithPath: "/guide.pdf"))
        XCTAssertEqual(ImagePreviewStyle.secondCamera.resolved(for: [image]), .secondCamera)
        XCTAssertEqual(ImagePreviewStyle.quickLook.resolved(for: [image]), .quickLook)
        XCTAssertEqual(ImagePreviewStyle.secondCamera.resolved(for: [pdf]), .quickLook)
        XCTAssertEqual(ImagePreviewStyle.secondCamera.resolved(for: [image, pdf]), .quickLook)
    }

    @MainActor func testCameraStyleUsesCameraZoomViewAtSelectedPage() async throws {
        let bytes = png
        var pages = [Int]()
        let preview = UnifiedFilePreview(count: 3, startIndex: 1, style: .secondCamera) { page, files in
            pages.append(page)
            return try await files.image(data: bytes, title: "照片 \(page)")
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil }
        let host = UIHostingController(rootView: preview)
        window.rootViewController = host
        window.isHidden = false
        func hasCamera(_ view: UIView) -> Bool {
            if view.next is SecondCameraUIKitImagePreviewViewController { return true }
            return view.subviews.contains { hasCamera($0) }
        }
        for _ in 0..<80 where !hasCamera(host.view) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(hasCamera(host.view))
        XCTAssertEqual(pages, [1])
    }
}

extension UnifiedFilePreviewTests {
    @MainActor func testT046TwoViewersSurviveClearWithoutChangingOriginal() async throws {
        let source = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:source) }
        let original = png
        try original.write(to:source)
        let before = try source.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
        var a: PreviewImageFiles? = PreviewImageFiles()
        var b: PreviewImageFiles? = PreviewImageFiles()
        let first = try await a!.image(at:source,title:"a")
        let second = try await b!.image(at:source,title:"b")
        a = nil
        XCTAssertFalse(first.isLocalFileAvailable)
        NotificationCenter.default.post(name:.hikingCacheDidClear,object:nil)
        XCTAssertEqual(try Data(contentsOf:second.fileURL),original)
        b = nil
        XCTAssertFalse(second.isLocalFileAvailable)
        XCTAssertEqual(try Data(contentsOf:source),original)
        XCTAssertEqual(try source.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,before)
    }

    @MainActor func testT042T048RecoveryOnlyReloadsSeventhItemInBothModes() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for style in [ImagePreviewStyle.quickLook, .secondCamera] {
            let window = UIWindow(windowScene:scene)
            defer { window.isHidden = true; window.rootViewController = nil }
            let data = png
            var pages: [Int] = []
            let preview = UnifiedFilePreview(count:12,startIndex:6,style:style) { index, files in
                pages.append(index)
                return try await files.image(data:data,title:"item",isThumbnail:pages.count == 1)
            }
            window.rootViewController = UIHostingController(rootView:preview)
            window.isHidden = false
            for _ in 0..<60 where pages.isEmpty { try await Task.sleep(for:.milliseconds(40)) }
            try await Task.sleep(for:.milliseconds(350))
            XCTAssertEqual(pages,[6])
            NotificationCenter.default.post(name:.hikingPreviewNetworkRestored,object:nil)
            for _ in 0..<60 where pages.count < 2 { try await Task.sleep(for:.milliseconds(40)) }
            try await Task.sleep(for:.milliseconds(200))
            NotificationCenter.default.post(name:.hikingPreviewNetworkRestored,object:nil)
            try await Task.sleep(for:.milliseconds(120))
            XCTAssertEqual(pages,[6,6])
        }
    }
}

extension UnifiedFilePreviewTests {
    @MainActor func testNeighborhoodKeepsVisibleFramesAndBoundsWork() async throws {
        let frames = PreviewNeighborhood()
        let image = try XCTUnwrap(UIImage(data: png))
        var local = [Int]()
        await frames.prepare(index: 3, count: 7) { page in
            local.append(page)
            return image
        }
        XCTAssertEqual(local, [3, 4, 2])
        XCTAssertTrue(frames[4] === image)
        XCTAssertTrue(frames[2] === image)
        frames.offer(image, page: 0)
        XCTAssertNil(frames[0])
        await frames.prepare(index: 4, count: 7, local: nil)
        XCTAssertTrue(frames[4] === image)
        XCTAssertNil(frames[2])
        frames.offer(image, page: 5)
        XCTAssertTrue(frames[5] === image)
        frames.trim(to: 4)
        XCTAssertNil(frames[5])
        XCTAssertTrue(frames[4] === image)
        local.removeAll()
        await frames.prepare(index: 0, count: 1) { page in local.append(page); return image }
        XCTAssertEqual(local, [0])
    }

    @MainActor func testSupersededNeighborCannotReplaceNewSelection() async throws {
        let frames = PreviewNeighborhood()
        let image = try XCTUnwrap(UIImage(data: png))
        let work = Task {
            await frames.prepare(index: 3, count: 7) { _ in
                try? await Task.sleep(for: .milliseconds(100))
                return image
            }
        }
        await Task.yield()
        await frames.prepare(index: 6, count: 7, local: nil)
        await work.value
        XCTAssertNil(frames[3])
        XCTAssertNil(frames[4])
        frames.offer(image, page: 6)
        XCTAssertTrue(frames[6] === image)
    }
}

private actor FileFetchCounter {
    var calls = 0
    func load() async throws -> Data {
        calls += 1
        try await Task.sleep(for: .milliseconds(25))
        return Data([1, 2, 3])
    }
}

extension UnifiedFilePreviewTests {
    func testAccountCacheCoalescesAndReopensWithoutTransport() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = ManagedFileRecord(id: 1, fileUUID: UUID().uuidString, filePath: nil,
            originalName: "photo.jpg", fileSize: 3, mimeType: "image/jpeg", fileMD5: "", objectKey: nil, storageType: nil)
        let cache = FileCacheManager(root: root)
        await cache.activateAccountContext(1)
        let counter = FileFetchCounter()
        let jobs = (0..<12).map { _ in Task { try await cache.resolve(file) { try await counter.load() } } }
        let path = try await jobs[0].value
        for job in jobs {
            let url = try await job.value
            XCTAssertEqual(url, path)
        }
        let cold = FileCacheManager(root: root)
        await cold.activateAccountContext(2)
        let hidden = await cold.local(file)
        XCTAssertNil(hidden)
        try await cold.clearAll()
        await cold.activateAccountContext(1)
        let hit = try await cold.resolve(file) { try await counter.load() }
        XCTAssertEqual(try Data(contentsOf: hit), Data([1, 2, 3]))
        let count = await counter.calls
        XCTAssertEqual(count, 1)
        let rewritten = try await cold.save(data: Data([4,5,6]), fileUUID: file.fileUUID, fileName: file.originalName)
        XCTAssertEqual(try Data(contentsOf: rewritten), Data([4,5,6]))
        let safe = try await cold.save(data: Data([1]), fileUUID: "../../", fileName: "..")
        XCTAssertTrue(safe.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/account-1/Attachments/"))
    }
}

extension UnifiedFilePreviewTests {
    @MainActor func testPagerMaintainsHalfSwipeThroughRefreshAndCommitsOnce() throws {
        let pager = PhotoPagerController<Text>()
        pager.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        var selections: [Int] = []
        func refresh(_ index: Int) {
            pager.configure(count: 100, index: index, page: { Text(String($0)) }, select: { selections.append($0) })
        }
        refresh(2)
        let scroll = try XCTUnwrap(pager.view.subviews.first as? UIScrollView)
        XCTAssertEqual(scroll.contentOffset.x, 800)
        let original = pager.children.map(ObjectIdentifier.init)
        scroll.contentOffset.x = 1000
        refresh(2)
        XCTAssertEqual(scroll.contentOffset.x, 1000)
        XCTAssertEqual(pager.children.map(ObjectIdentifier.init), original)
        XCTAssertEqual(pager.children.filter { $0.view.frame.intersects(scroll.bounds) }.count, 2)
        pager.scrollViewDidEndDragging(scroll, willDecelerate: true)
        XCTAssertTrue(selections.isEmpty)
        scroll.contentOffset.x = 1200
        pager.scrollViewDidEndDecelerating(scroll)
        refresh(3)
        pager.scrollViewDidEndDecelerating(scroll)
        XCTAssertEqual(selections, [3])
        scroll.contentOffset.x = 800
        pager.scrollViewDidEndDragging(scroll, willDecelerate: false)
        XCTAssertEqual(selections, [3, 2])
        refresh(99)
        XCTAssertEqual(scroll.contentOffset.x, 39600)
        XCTAssertEqual(pager.children.count, 2)
        pager.view.frame.size = CGSize(width: 800, height: 400)
        pager.view.layoutIfNeeded()
        XCTAssertEqual(scroll.contentOffset.x, 79200)
    }

    @MainActor func testReplacingThumbnailPreservesZoomAndFocalPoint() throws {
        func photo(_ width: CGFloat) -> UIImage {
            UIGraphicsImageRenderer(size: CGSize(width: width, height: width)).image { _ in }
        }
        let controller = SecondCameraUIKitImagePreviewViewController(
            imageID: 1, image: photo(200), contentInsets: .zero, cornerRadius: 0, maximumZoomScaleMultiplier: 5
        )
        controller.onZoomChange = { _ in }
        controller.view.frame = CGRect(x: 0, y: 0, width: 400, height: 600)
        controller.view.layoutIfNeeded()
        let inner = try XCTUnwrap(controller.view.subviews.first as? UIScrollView)
        XCTAssertFalse(inner.gestureRecognizerShouldBegin(inner.panGestureRecognizer))
        inner.zoomScale = inner.minimumZoomScale * 2
        inner.contentOffset = CGPoint(x: 90, y: 50)
        let scale = inner.zoomScale
        let offset = inner.contentOffset
        controller.update(imageID: 1, image: photo(800), contentInsets: .zero, cornerRadius: 0, maximumZoomScaleMultiplier: 5)
        controller.view.layoutIfNeeded()
        XCTAssertEqual(inner.zoomScale, scale)
        XCTAssertEqual(inner.contentOffset, offset)
    }
}
