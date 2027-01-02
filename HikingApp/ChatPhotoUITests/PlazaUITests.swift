import XCTest
import UIKit

nonisolated final class PlazaUITests: XCTestCase {
    @MainActor func testCastProfileEntry() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages","(zh-Hans)"]
        app.launch()
        let collapse = app.buttons["收起记录页面"].firstMatch
        if collapse.waitForExistence(timeout: 6) { collapse.tap() }
        let mine = app.tabBars.buttons["我的"]
        if mine.exists {
            mine.tap()
        } else {
            app.tabBars.buttons["更多"].tap()
            app.staticTexts["我的"].firstMatch.tap()
        }
        let wardrobe = app.buttons["profile.plaza"]
        XCTAssertTrue(wardrobe.waitForExistence(timeout: 8))
        wardrobe.tap()
        XCTAssertTrue(app.segmentedControls.buttons["小罗"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["cast.trial"].exists)
        _ = try horizon("正常启动选角")
    }

    @MainActor func testWardrobeOutings() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let args = ["-plaza-test", "-my-outings", "-few", "-AppleLanguages", "(zh-Hans)"]
        app.launchArguments = args + ["-wardrobe"]
        app.launch()
        let picker = app.segmentedControls.buttons
        XCTAssertTrue(picker["自定义"].waitForExistence(timeout: 10))
        picker["自定义"].tap()
        XCTAssertTrue(app.staticTexts["外套"].exists)
        for name in ["卡尔","道格","凯文","小罗"] {
            picker[name].tap()
            XCTAssertTrue(picker[name].isSelected)
            XCTAssertFalse(app.staticTexts["外套"].exists)
            _ = try horizon(name)
        }
        app.buttons["保存"].tap()
        app.launch()
        XCTAssertTrue(picker["小罗"].waitForExistence(timeout: 10))
        XCTAssertTrue(picker["小罗"].isSelected)
        for mode in ["-solo", "-team"] {
            app.launchArguments = args + [mode]
            app.launch()
            XCTAssertTrue(app.buttons["plaza.action"].waitForExistence(timeout: 12))
            XCTAssertEqual(app.buttons["plaza.action"].label, mode == "-solo" ? "编辑出行" : "我的队伍")
            _ = try horizon(mode == "-solo" ? "我的单人出行" : "我在队伍中")
        }
    }

    // Downsample a sky / ridgeline band, excluding animated hikers and the system clock.
    @MainActor private func horizon(_ label:String) throws -> [UInt8] {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot:shot)
        attachment.name = label
        attachment.lifetime = .keepAlways
        add(attachment)
        let image = try XCTUnwrap(shot.image.cgImage)
        let band = CGRect(x:0,y:image.height/5,width:image.width,height:image.height/5)
        let sample = try XCTUnwrap(image.cropping(to:band))
        let ctx = try XCTUnwrap(CGContext(data:nil,width:80,height:40,bitsPerComponent:8,bytesPerRow:320,
                                     space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.interpolationQuality = .high
        ctx.draw(sample,in:CGRect(x:0,y:0,width:80,height:40))
        let raw = try XCTUnwrap(ctx.data)
        return Array(UnsafeBufferPointer(start:raw.assumingMemoryBound(to:UInt8.self),count:12800))
    }

    @MainActor func testPanoramaLoop() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-plaza-test","-few","-AppleLanguages","(zh-Hans)"]
        app.launch()
        let menu = app.buttons["plaza.scenes"]
        let heading = app.buttons["plaza.position"]
        XCTAssertTrue(menu.waitForExistence(timeout:30))
        let start = app.coordinate(withNormalizedOffset:CGVector(dx:0.875,dy:0.76))
        let finish = app.coordinate(withNormalizedOffset:CGVector(dx:0.125,dy:0.76))
        for (index,name) in ["雪山草甸","杉林溪谷","海岸栈道"].enumerated() {
            menu.tap()
            let option = app.descendants(matching:.any)["vista.Vista\(index)"].firstMatch
            option.tap()
            XCTAssertTrue(heading.waitForExistence(timeout:5))
            XCTAssertTrue(heading.label.contains(name),heading.label)
            let x = app.buttons["plaza.select.0"].frame.midX
            let initial = try horizon(name+"-0")
            for i in 1...8 {
                start.press(forDuration:0.04,thenDragTo:finish,withVelocity:.fast,thenHoldForDuration:0.04)
                if i == 4 || i == 8 {
                    let frame = try horizon(name+"-\(45*i)")
                    let sum = zip(initial,frame).reduce(0) { $0 + abs(Int($1.0)-Int($1.1)) }
                    let error = Double(sum)/Double(frame.count)
                    print("Panorama",name,45*i,"mean pixel difference",error)
                    if i == 4 {
                        XCTAssertTrue(heading.label.contains("180°"),heading.label)
                        XCTAssertGreaterThan(error,10)
                    } else { XCTAssertLessThan(error,4) }
                }
            }
            XCTAssertEqual(app.buttons["plaza.select.0"].frame.midX,x,accuracy:8)
            XCTAssertTrue(heading.label.contains("0°") || heading.label.contains("359°"),heading.label)
            app.buttons["plaza.select.0"].tap()
            XCTAssertTrue(app.buttons["plaza.action"].waitForExistence(timeout:6))
            app.buttons["plaza.back"].tap()
            XCTAssertTrue(menu.waitForExistence(timeout:5))
        }
    }

    @MainActor func testSparseShore() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-plaza-test","-few"]
        app.launch()
        XCTAssertTrue(app.buttons["plaza.back"].waitForExistence(timeout:25))
        let solo = app.buttons["plaza.select.1"]
        XCTAssertTrue(solo.waitForExistence(timeout:6))
        let before = solo.frame.midX
        let from = app.coordinate(withNormalizedOffset:CGVector(dx:0.8,dy:0.72))
        let to = app.coordinate(withNormalizedOffset:CGVector(dx:0.42,dy:0.72))
        from.press(forDuration:0.1,thenDragTo:to,withVelocity:.slow,thenHoldForDuration:0.1)
        XCTAssertEqual(solo.frame.midX,before-0.38*app.frame.width,accuracy:18)
        solo.tap()
        XCTAssertTrue(app.buttons["plaza.action"].waitForExistence(timeout:5))
    }

    @MainActor func testTimelineWardrobe() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let args = ["-plaza-test","-my-outings","-few","-AppleLanguages","(zh-Hans)"]
        for color in ["橙", "紫"] {
            app.launchArguments = args + ["-wardrobe"]
            app.launch()
            let custom = app.segmentedControls.buttons["自定义"]
            XCTAssertTrue(custom.waitForExistence(timeout: 15))
            custom.tap()
            app.buttons["远足"].firstMatch.tap()
            app.buttons[color].firstMatch.tap()
            app.buttons["保存"].tap()
            app.launchArguments = args + ["-preview","-plaza-2d"]
            app.launch()
            XCTAssertTrue(app.buttons["timeline.select.1"].waitForExistence(timeout: 25))
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "本人换装-" + color
            shot.lifetime = .keepAlways
            add(shot)
        }
    }

    @MainActor func testLiveTimeline() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-plaza-test", "-preview", "-plaza-2d", "-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let team = app.buttons["timeline.select.0"]
        XCTAssertTrue(team.waitForExistence(timeout: 35))
        // Compare the same stationary row, excluding the clock and map.
        Thread.sleep(forTimeInterval: 1)
        let initial = team.screenshot().image.pngData()
        Thread.sleep(forTimeInterval: 1.45)
        XCTAssertNotEqual(initial, team.screenshot().image.pngData())
        for index in [0, 1] {
            app.buttons["timeline.select.\(index)"].tap()
            XCTAssertTrue(app.buttons["timeline.route"].waitForExistence(timeout: 8))
            Thread.sleep(forTimeInterval: 3.5)
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(team.waitForExistence(timeout: 6))
        }
        app.buttons["timeline.all"].tap()
        XCTAssertTrue(app.navigationBars["全部同行"].waitForExistence(timeout: 6))
        Thread.sleep(forTimeInterval: 2)
        app.buttons["timeline.row.team2"].tap()
        XCTAssertTrue(app.buttons["timeline.route"].waitForExistence(timeout: 8))
        Thread.sleep(forTimeInterval: 4)
    }

    @MainActor func testRouteOutings() {
        continueAfterFailure = false
        let app = XCUIApplication()
        for empty in [false, true] {
            app.launchArguments = ["-plaza-test", "-route-outings", "-AppleLanguages", "(zh-Hans)"]
            if empty { app.launchArguments.append("-empty-week") }
            app.launch()
            let entry = empty ? app.buttons["place.create"] : app.buttons["timeline.select.0"]
            XCTAssertTrue(entry.waitForExistence(timeout: 35))
            XCTAssertFalse(app.buttons["plaza.date"].exists)
            XCTAssertFalse(app.staticTexts["timeline.empty"].exists)
            XCTAssertFalse(app.buttons["timeline.select.1"].exists)
            XCTAssertTrue(app.buttons["plaza.expand"].exists)
            let proof = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            proof.name = empty ? "线路空状态" : "线路有同行"
            proof.lifetime = .keepAlways
            add(proof)
            app.buttons["place.create"].tap()
            XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
            app.terminate()
        }
    }

    @MainActor func testEmptyWeek() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-plaza-test","-preview","-plaza-2d","-empty-week","-AppleLanguages","(zh-Hans)"]
        app.launch()
        XCTAssertTrue(app.staticTexts["timeline.empty"].waitForExistence(timeout: 35))
        XCTAssertFalse(app.buttons["timeline.all"].exists)
        XCTAssertFalse(app.buttons["plaza.date"].exists)
        XCTAssertFalse(app.staticTexts["找同行"].exists)
        let create = app.buttons["place.create"]
        XCTAssertTrue(create.isHittable)
        let proof = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        proof.name = "空状态-未来七天"
        proof.lifetime = .keepAlways
        add(proof)
        create.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor func testTimeline() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-plaza-test","-preview","-plaza-2d","-AppleLanguages","(zh-Hans)"]
        app.launch()
        let team = app.buttons["timeline.select.0"]
        let solo = app.buttons["timeline.select.1"]
        let action = app.buttons["plaza.action"]
        XCTAssertTrue(team.waitForExistence(timeout: 35))
        XCTAssertFalse(app.buttons["plaza.expand"].exists)
        func capture(_ title: String) {
            let item = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            item.name = title
            item.lifetime = .keepAlways
            add(item)
        }
        XCTAssertTrue(solo.isHittable)
        XCTAssertFalse(app.staticTexts["找同行"].exists)
        XCTAssertFalse(app.buttons["plaza.date"].exists)
        let create = app.buttons["place.create"]
        let summary = app.buttons["timeline.all"]
        XCTAssertTrue(create.isHittable)
        XCTAssertLessThan(summary.frame.maxX, create.frame.minX)
        XCTAssertEqual(summary.frame.midY, create.frame.midY, accuracy: 2)
        capture("2D-地点详情")
        for (entry, label, name) in [(team,"申请加入","2D-队伍详情"),(solo,"聊聊并邀同行","2D-单人详情")] {
            entry.tap()
            XCTAssertTrue(action.waitForExistence(timeout: 8))
            XCTAssertEqual(action.label,label)
            XCTAssertTrue(app.buttons["timeline.route"].isHittable)
            capture(name)
            action.tap()
            XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
            app.alerts.firstMatch.buttons.firstMatch.tap()
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(team.waitForExistence(timeout: 6))
        }
        let y = solo.frame.midY / app.frame.height
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.87, dy: y))
        start.press(forDuration: 0.08,thenDragTo:app.coordinate(withNormalizedOffset: CGVector(dx: 0.27,dy: y)),
                    withVelocity: .slow,thenHoldForDuration:0.1)
        XCTAssertTrue(app.buttons["timeline.select.3"].isHittable)
        XCTAssertFalse(team.isHittable)
        app.buttons["timeline.all"].tap()
        XCTAssertTrue(app.navigationBars["全部同行"].waitForExistence(timeout: 6))
        capture("2D-全部同行")
        app.buttons["timeline.row.team0"].firstMatch.tap()
        XCTAssertTrue(action.waitForExistence(timeout: 6))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["全部同行"].waitForExistence(timeout: 6))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(create.waitForExistence(timeout: 6))
        create.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor func testDestinationLayout() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-plaza-test","-preview", "-plaza-3d", "-AppleLanguages","(zh-Hans)"]
        app.launch()
        XCTAssertTrue(app.buttons["plaza.select.0"].waitForExistence(timeout:30))
        XCTAssertFalse(app.buttons["hikingDiscovery.filters"].exists)
        XCTAssertFalse(app.segmentedControls["与地点的关系"].exists)
        let title = app.staticTexts["徒步线路"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout:6))
        func keep(_ image:UIImage,_ name:String) {
            let attachment = XCTAttachment(image:image,quality:.original)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        // Join actual simulator frames at the same document coordinate, above the route title.
        Thread.sleep(forTimeInterval:7)
        let above = title.frame.minY
        let top = XCUIScreen.main.screenshot().image
        keep(top,"place-top")
        let plazaStart = app.coordinate(withNormalizedOffset:CGVector(dx:0.52,dy:0.67))
        let plazaEnd = app.coordinate(withNormalizedOffset:CGVector(dx:0.52,dy:0.19))
        plazaStart.press(forDuration:0.08,thenDragTo:plazaEnd,withVelocity:.slow,thenHoldForDuration:0.15)
        Thread.sleep(forTimeInterval:1.2)
        let below = title.frame.minY
        let lower = XCUIScreen.main.screenshot().image
        keep(lower,"place-bottom")
        let factor = top.size.width / app.frame.width
        let offset = ((above-below)*factor*top.scale).rounded()/top.scale
        XCTAssertGreaterThan(offset,0)
        let cut = (above-4)*factor
        let format = UIGraphicsImageRendererFormat()
        format.scale = top.scale
        let full = UIGraphicsImageRenderer(size:CGSize(width:top.size.width,height:top.size.height+offset),format:format)
        keep(full.image { renderer in
            lower.draw(at:CGPoint(x:0,y:offset))
            renderer.cgContext.clip(to:CGRect(x:0,y:0,width:top.size.width,height:cut))
            top.draw(at:.zero)
        },"place-full")
        let day = app.buttons["place.day.1"]
        XCTAssertTrue(day.isHittable)
        day.tap()
        XCTAssertTrue(day.isSelected)
        let origin = app.coordinate(withNormalizedOffset:CGVector(dx:0.8,dy:(below+112)/app.frame.height))
        let end = app.coordinate(withNormalizedOffset:CGVector(dx:0.16,dy:(below+112)/app.frame.height))
        origin.press(forDuration:0.08,thenDragTo:end)
        Thread.sleep(forTimeInterval:0.7)
        keep(XCUIScreen.main.screenshot().image,"place-routes")
        XCTAssertTrue(app.buttons["hikingDiscovery.route.3"].firstMatch.isHittable)
        let down = app.coordinate(withNormalizedOffset:CGVector(dx:0.46,dy:0.28))
        down.press(forDuration:0.08,thenDragTo:plazaStart,withVelocity:.slow,thenHoldForDuration:0.1)
        let solo = app.buttons["plaza.select.1"]
        let before = solo.frame.midX
        let y = (solo.frame.maxY+48)/app.frame.height
        let from = app.coordinate(withNormalizedOffset:CGVector(dx:0.79,dy:y))
        let to = app.coordinate(withNormalizedOffset:CGVector(dx:0.55,dy:y))
        from.press(forDuration:0.1,thenDragTo:to,withVelocity:.slow,thenHoldForDuration:0.12)
        XCTAssertEqual(solo.frame.midX,before-0.24*app.frame.width,accuracy:18)
        app.buttons["place.info"].tap()
        XCTAssertTrue(app.navigationBars["大明湖"].waitForExistence(timeout:5))
    }

    @MainActor func testBrowseFocusAndFilter() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-plaza-test", "-preview", "-plaza-3d", "-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let expand = app.buttons["plaza.expand"]
        XCTAssertTrue(expand.waitForExistence(timeout:25))
        let proof = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        proof.name = "3D-地点详情"
        proof.lifetime = .keepAlways
        add(proof)
        expand.tap()
        let back = app.buttons["plaza.back"]
        XCTAssertTrue(back.waitForExistence(timeout:15))
        let team = app.buttons["plaza.select.0"]
        let solo = app.buttons["plaza.select.1"]
        XCTAssertTrue(team.waitForExistence(timeout:10))
        let teamX = team.frame.midX
        let slider = app.coordinate(withNormalizedOffset:CGVector(dx:0.64,dy:0.79))
        let middle = app.coordinate(withNormalizedOffset:CGVector(dx:0.40,dy:0.79))
        slider.press(forDuration:0.06,thenDragTo:middle,withVelocity:.slow,thenHoldForDuration:0.1)
        XCTAssertEqual(team.frame.midX,teamX-0.24*app.frame.width,accuracy:18)
        middle.press(forDuration:0.06,thenDragTo:slider,withVelocity:.slow,thenHoldForDuration:0.1)
        XCTAssertEqual(team.frame.midX,teamX,accuracy:18)
        team.tap()
        let action = app.buttons["plaza.action"]
        XCTAssertTrue(action.waitForExistence(timeout:8))
        XCTAssertEqual(action.label,"申请加入")
        XCTAssertTrue(app.buttons["plaza.trail"].isHittable)
        back.tap()
        XCTAssertTrue(solo.waitForExistence(timeout:8))
        let point = app.coordinate(withNormalizedOffset:CGVector(dx:0.806,dy:0.638))
        point.tap()
        XCTAssertTrue(action.waitForExistence(timeout:8))
        XCTAssertEqual(action.label,"聊聊并邀同行")
        action.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout:5))
        alert.buttons.firstMatch.tap()
        back.tap()
        XCTAssertTrue(team.waitForExistence(timeout:8))
        let start = app.coordinate(withNormalizedOffset:CGVector(dx:0.78,dy:0.75))
        start.press(forDuration:0.1,thenDragTo:app.coordinate(withNormalizedOffset:CGVector(dx:0.2,dy:0.75)))
        XCTAssertTrue(app.buttons["plaza.select.2"].waitForExistence(timeout:6))
        XCTAssertFalse(app.buttons["plaza.select.0"].isHittable)
        app.pinch(withScale:0.64,velocity:-1.0)
        XCTAssertTrue(app.buttons["plaza.select.2"].isHittable)
        app.buttons["plaza.date"].firstMatch.tap()
        app.buttons["今天"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["这段时间没有公开约伴"].waitForExistence(timeout:6))
        app.buttons["plaza.date"].firstMatch.tap()
        app.buttons["未来 7 天"].firstMatch.tap()
        XCTAssertTrue(team.waitForExistence(timeout:6))
        back.tap()
        XCTAssertTrue(expand.waitForExistence(timeout:6))
    }
}

extension PlazaUITests {
    @MainActor func testWardrobePersistsOutfit() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-plaza-test", "-my-outings", "-few", "-wardrobe", "-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let guide = app.buttons["wardrobe.item.2"].firstMatch
        XCTAssertTrue(guide.waitForExistence(timeout: 30))
        let target = guide.isSelected ? app.buttons["wardrobe.item.1"].firstMatch : guide
        target.tap()
        XCTAssertTrue(target.isSelected)
        app.buttons["保存"].firstMatch.tap()
        XCTAssertTrue(target.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        app.launch()
        XCTAssertTrue(target.waitForExistence(timeout: 30))
        XCTAssertTrue(target.isSelected)
    }
}
