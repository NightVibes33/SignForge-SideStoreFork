import XCTest
import UIKit
import CoreGraphics

final class DisposableThemeSmoke: XCTestCase {
    func testDefaultSimulatorNormalLaunchAndRelaunch() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages","(en)","-AppleLocale","en_US"]
        let receipt = addUIInterruptionMonitor(withDescription:"SideStore notification permission") { alert in
            guard alert.label.contains("SideStore") && alert.label.contains("Notifications") else { return false }
            let button = alert.buttons["Don’t Allow"]
            guard button.exists else { return false }
            button.tap(); return true
        }
        defer { removeUIInterruptionMonitor(receipt) }
        func evidence(_ name: String) {
            let a = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
            a.name = name; a.lifetime = .keepAlways; add(a)
        }
        func requireNoGroupFailure(_ stage: String) {
            let alert = app.alerts["App Group Container Inaccessible"]
            if alert.exists { evidence("App Group unavailable – \(stage)") }
            XCTAssertFalse(alert.exists,"Default Xcode simulator build did not get its declared shared App Group at \(stage). \(app.debugDescription)")
        }
        app.launch()
        Thread.sleep(forTimeInterval:2)
        requireNoGroupFailure("first launch")
        let browse = app.tabBars.buttons["Browse"]
        if !browse.exists {
            let start = app.buttons["Get Started"]
            XCTAssertTrue(start.waitForExistence(timeout:30),"Normal onboarding not available")
            requireNoGroupFailure("before onboarding")
            start.tap()
            for step in ["Pairing File","LocalDevVPN","Apple ID"] {
                let later = app.buttons["Set Up Later"]
                XCTAssertTrue(later.waitForExistence(timeout:15),"Normal defer action unavailable: \(step)")
                requireNoGroupFailure(step)
                later.tap()
                Thread.sleep(forTimeInterval:0.8)
            }
            let open = app.buttons["Open SideStore"]
            XCTAssertTrue(open.waitForExistence(timeout:15))
            requireNoGroupFailure("before opening SideStore")
            open.tap()
        }
        XCTAssertTrue(browse.waitForExistence(timeout:45),"Normal interface never opened")
        requireNoGroupFailure("main interface")
        evidence("Normal first launch with default Simulator build")
        app.terminate()
        app.launch()
        let ready = browse.waitForExistence(timeout:45)
        evidence("Actual normal relaunch with default Simulator build")
        requireNoGroupFailure("relaunch")
        XCTAssertTrue(ready,"Relaunch did not restore main interface: \(app.debugDescription)")
        XCTAssertEqual(app.state,.runningForeground)
        print("PASS: actual first launch and actual process relaunch using default Xcode Simulator build; no shared-container error, no account/signing/pairing override.")
        #else
        throw XCTSkip("Disposable iOS Simulator capability test only")
        #endif
    }

    func testThemeEditorUpdatesTabsAndPersists() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        let receipt = addUIInterruptionMonitor(withDescription: "SideStore notification permission") { alert in
            guard alert.label.contains("SideStore") && alert.label.contains("Notifications") else { return false }
            let button = alert.buttons["Don’t Allow"]
            guard button.exists else { return false }
            button.tap()
            return true
        }
        defer { removeUIInterruptionMonitor(receipt) }
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        // Exactly the normal public onboarding path used in the verified Browse smoke.
        let tabs = app.tabBars
        if !tabs.buttons["Browse"].exists {
            let start = app.buttons["Get Started"]
            XCTAssertTrue(start.waitForExistence(timeout: 30), "Initial onboarding screen did not appear")
            start.tap()
            for step in ["Pairing File", "LocalDevVPN", "Apple ID"] {
                let later = app.buttons["Set Up Later"]
                XCTAssertTrue(later.waitForExistence(timeout: 12), "Normal defer-setup action unavailable: \(step)")
                later.tap()
                Thread.sleep(forTimeInterval: 0.8)
            }
            let open = app.buttons["Open SideStore"]
            XCTAssertTrue(open.waitForExistence(timeout: 12), "Normal onboarding did not finish")
            open.tap()
        }
        XCTAssertTrue(tabs.buttons["Browse"].waitForExistence(timeout: 35))

        func capture(_ title: String) -> XCUIScreenshot {
            let shot = XCUIScreen.main.screenshot()
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = title
            attachment.lifetime = .keepAlways
            add(attachment)
            return shot
        }
        // Require pixel evidence on actual screens, not merely the presence of an editor preview.
        // Downsampling the center of the screenshot excludes status/tab bars and makes the result scale-independent.
        func colorPixels(_ shot: XCUIScreenshot, _ rgb: (Int,Int,Int), tolerance: Int = 10) -> Int {
            guard let image = shot.image.cgImage else { XCTFail("No screenshot CGImage"); return 0 }
            let w = 120, h = 260
            var bytes = [UInt8](repeating:0,count:w*h*4)
            return bytes.withUnsafeMutableBytes { data -> Int in
                guard let context = CGContext(data:data.baseAddress,width:w,height:h,bitsPerComponent:8,
                                              bytesPerRow:w*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,
                                              bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
                    XCTFail("Could not sample screenshot"); return 0
                }
                context.interpolationQuality = .medium
                context.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
                let p = data.bindMemory(to:UInt8.self)
                var count = 0
                for y in 32..<(h-32) {
                    for x in 2..<(w-2) {
                        let i = (y*w+x)*4
                        if abs(Int(p[i])-rgb.0) <= tolerance && abs(Int(p[i+1])-rgb.1) <= tolerance && abs(Int(p[i+2])-rgb.2) <= tolerance {
                            count += 1
                        }
                    }
                }
                return count
            }
        }
        func id(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier:identifier).firstMatch
        }
        func usableViewport(_ scroll: XCUIElement) -> CGRect {
            var visible = scroll.frame.intersection(app.frame)
            guard !visible.isNull else { return .null }
            // The editor scroll frame extends UNDER its navigation bar.
            // A snapshot can report the text field as hittable even when it
            // has already scrolled above the visible viewport.
            let editorBar = app.navigationBars["Theme Editor"]
            let nav = editorBar.exists ? editorBar : app.navigationBars.firstMatch
            if nav.exists {
                let cover = nav.frame.intersection(visible)
                if !cover.isNull && cover.minY < visible.minY + 150 {
                    let top = max(visible.minY,cover.maxY)
                    visible = CGRect(x:visible.minX,y:top,width:visible.width,height:max(0,visible.maxY-top))
                }
            }
            if app.keyboards.firstMatch.exists {
                let keyboard = app.keyboards.firstMatch.frame
                if visible.intersects(keyboard) && keyboard.minY > visible.minY {
                    visible.size.height = min(visible.height,keyboard.minY-visible.minY)
                }
            }
            if tabs.firstMatch.exists {
                let tabBar = tabs.firstMatch.frame
                if visible.intersects(tabBar) && tabBar.minY > visible.minY {
                    visible.size.height = min(visible.height,tabBar.minY-visible.minY)
                }
            }
            return visible
        }
        func reveal(_ element: XCUIElement, in scroll: XCUIElement, context: String, downFirst: Bool = true, requireHittable: Bool = true) {
            func targetReady() -> Bool {
                guard scroll.exists && element.exists else { return false }
                let extent = element.frame
                let viewport = usableViewport(scroll)
                guard !viewport.isNull && viewport.height > 50 else { return false }
                let visible = extent.intersection(viewport)
                guard !visible.isNull else { return false }
                if requireHittable {
                    let midpoint = CGPoint(x:extent.midX,y:extent.midY)
                    return element.isHittable && viewport.insetBy(dx:4,dy:10).contains(midpoint)
                        && visible.width >= min(80,extent.width * 0.75)
                        && visible.height >= min(36,extent.height * 0.8)
                }
                // Static preview deliberately does not receive touch.
                return visible.width >= min(100,extent.width * 0.8)
                    && visible.height >= min(100,extent.height * 0.8)
            }
            if targetReady() { return }
            for defaultDirection in [downFirst,!downFirst] {
                for _ in 0..<15 {
                    if targetReady() { return }
                    XCTAssertTrue(scroll.exists,"Scroll container missing: \(context)\n\(app.debugDescription)")
                    let visible = usableViewport(scroll)
                    XCTAssertTrue(!visible.isNull && visible.height > 100,"Usable scrolling viewport missing: \(context)")
                    var downward = defaultDirection
                    if element.exists {
                        let frame = element.frame
                        if frame.midY <= visible.minY + 12 { downward = false }
                        else if frame.midY >= visible.maxY - 12 { downward = true }
                    }
                    let x = visible.minX + min(22,visible.width * 0.12)
                    let top = visible.minY + visible.height * 0.25
                    let bottom = visible.minY + visible.height * 0.82
                    let origin = app.coordinate(withNormalizedOffset:.zero)
                    func point(_ y: CGFloat) -> XCUICoordinate {
                        origin.withOffset(CGVector(dx:x-app.frame.minX,dy:y-app.frame.minY))
                    }
                    point(downward ? bottom : top).press(forDuration:0.04,thenDragTo:point(downward ? top : bottom))
                }
            }
            XCTAssertTrue(targetReady(),"Control not reachable: \(context)\n\(app.debugDescription)")
        }
        func requireKeyboardDismissed(_ context: String) {
            let finished = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"),object:app.keyboards.firstMatch)
            XCTAssertEqual(XCTWaiter.wait(for:[finished],timeout:10),.completed,"Keyboard remained active after \(context)")
        }
        func setPreview(expanded: Bool) {
            let toggle = app.buttons["theme.preview.toggle"]
            reveal(toggle,in:scroll(),context:"Live preview expansion",downFirst:false)
            let desired = expanded ? "Hide screen preview" : "Show screen preview"
            if toggle.label != desired { toggle.tap() }
            XCTAssertEqual(toggle.label,desired,"Preview expansion did not change")
        }
        func requireGlassStyle(_ expected: String) {
            let picker = id("theme.glassStyle")
            reveal(picker,in:scroll(),context:"Glass style",downFirst:false)
            let text = picker.label + " " + (picker.value as? String ?? "")
            XCTAssertTrue(text.contains(expected),"Glass style not selected: \(text)")
        }
        func requireMyAppsHeading() {
            let heading = app.staticTexts["myapps.heading.large"]
            XCTAssertTrue(heading.waitForExistence(timeout:10),"My Apps large heading missing at tab top")
            XCTAssertEqual(heading.label,"My Apps")
            let visibleHeading = heading.frame.intersection(app.frame)
            XCTAssertTrue(!visibleHeading.isNull && visibleHeading.width > 0 && visibleHeading.height > 0,"My Apps heading outside viewport")
        }
        func openThemeEditor() {
            let settings = tabs.buttons["Settings"]
            XCTAssertTrue(settings.waitForExistence(timeout:20))
            settings.tap()
            let row = id("settings.userCustomizations")
            let table = app.tables.firstMatch
            reveal(row,in:table,context:"User Customizations")
            row.tap()
            let open = app.buttons["appearance.openThemeEditor"]
            XCTAssertTrue(open.waitForExistence(timeout:15))
            open.tap()
            XCTAssertTrue(id("theme.appearance").waitForExistence(timeout:20), "Theme Editor appearance control not presented: \(app.debugDescription)")
            XCTAssertTrue(app.buttons["appearance.dismissThemeEditor"].waitForExistence(timeout:10), "Theme Editor dismiss control not presented")
            _ = capture("Theme Editor presented")
        }
        func scroll() -> XCUIElement {
            let identified = app.scrollViews["theme.editor"]
            return identified.exists ? identified : app.scrollViews.firstMatch
        }
        func menu(_ identifier: String, choose title: String) {
            let picker = id(identifier)
            reveal(picker,in:scroll(),context:identifier,downFirst:false)
            picker.tap()
            let option = app.buttons.matching(NSPredicate(format:"label == %@",title)).allElementsBoundByIndex.first(where:{$0.isHittable})
            if let option { option.tap() }
            else {
                let fallback = app.buttons[title].firstMatch
                XCTAssertTrue(fallback.waitForExistence(timeout:10), "Menu option missing: \(title)")
                fallback.tap()
            }
        }
        func write(_ field: XCUIElement, value: String) {
            reveal(field,in:scroll(),context:"Visible HEX field",downFirst:false)
            field.tap()
            let keyboard = app.keyboards.firstMatch
            if !keyboard.waitForExistence(timeout:4) {
                // One real focus retry only, after positioning within the visible content.
                reveal(field,in:scroll(),context:"HEX field focus",downFirst:false)
                field.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).tap()
            }
            XCTAssertTrue(keyboard.waitForExistence(timeout:6),"HEX field did not acquire visible keyboard focus: \(app.debugDescription)")
            let existing = field.value as? String ?? ""
            field.typeText(String(repeating:XCUIKeyboardKey.delete.rawValue,count:existing.count) + value)
        }
        func closeThemeEditor() {
            let done = app.buttons["appearance.dismissThemeEditor"]
            XCTAssertTrue(done.waitForExistence(timeout:15))
            done.tap()
            // Back out of the explicit User Customizations navigation stack.
            let back = app.navigationBars.buttons["Settings"].firstMatch
            if back.exists && back.isHittable { back.tap() }
            XCTAssertTrue(tabs.buttons["Browse"].waitForExistence(timeout:15))
        }
        func visit(_ name: String) {
            let tab = tabs.buttons[name]
            XCTAssertTrue(tab.isHittable,"Tab unavailable: \(name)")
            tab.tap()
            Thread.sleep(forTimeInterval:0.8)
            XCTAssertEqual(app.state,.runningForeground,"App left foreground on \(name)")
        }
        func requirePreviewScrollsWithPage() {
            let canvas = id("theme.preview.canvas")
            let viewport = scroll()
            reveal(canvas,in:viewport,context:"Visible in-flow preview",downFirst:false,requireHittable:false)
            let before = canvas.frame
            let visible = before.intersection(usableViewport(viewport))
            XCTAssertTrue(!visible.isNull && visible.height > 100,"Preview canvas has no usable gesture area")
            _ = capture("Preview before content-origin swipe")
            let start = CGPoint(x:visible.midX,y:visible.minY + visible.height * 0.72)
            let endY = max(usableViewport(viewport).minY + 16,start.y - min(230,visible.height * 0.68))
            XCTAssertGreaterThan(start.y-endY,70,"Insufficient canvas-origin drag distance")
            let origin = app.coordinate(withNormalizedOffset:.zero)
            func coordinate(_ p: CGPoint) -> XCUICoordinate {
                origin.withOffset(CGVector(dx:p.x-app.frame.minX,dy:p.y-app.frame.minY))
            }
            coordinate(start).press(forDuration:0.04,thenDragTo:coordinate(CGPoint(x:start.x,y:endY)))
            XCTAssertTrue(app.buttons["appearance.dismissThemeEditor"].exists,"Preview gesture exited editor")
            let after = canvas.exists ? canvas.frame.minY : -CGFloat.greatestFiniteMagnitude
            _ = capture("Preview after content-origin swipe")
            XCTAssertLessThan(after,before.minY-30,"Preview stayed pinned or captured vertical scrolling")
            reveal(id("theme.editPalette"),in:viewport,context:"Palette reachable after preview-origin swipe")
        }
        let customColor = (216,242,218)
        openThemeEditor()
        requirePreviewScrollsWithPage()
        setPreview(expanded:false)
        menu("theme.appearance",choose:"Light")
        menu("theme.glassStyle",choose:"Regular")
        requireGlassStyle("Regular")
        menu("theme.glassStyle",choose:"Clear")
        requireGlassStyle("Clear")
        let borders = app.switches["theme.newsBorders"]
        reveal(borders,in:scroll(),context:"News borders",downFirst:false)
        let initialBorders = borders.value as? String
        XCTAssertTrue(initialBorders == "0" || initialBorders == "1","Unexpected News border state")
        let expectedBorders = initialBorders == "1" ? "0" : "1"
        _ = capture("Before tapping actual News border switch")
        print("News border switch frame: \(borders.frame); before: \(String(describing:initialBorders))")
        // SwiftUI's accessibility Switch can span its label and trailing control.
        // Tap the actual switch thumb/track rather than the center of the label row.
        borders.coordinate(withNormalizedOffset:CGVector(dx:0.93,dy:0.5)).tap()
        let changedBorders = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@",expectedBorders),object:borders)
        let borderResult = XCTWaiter.wait(for:[changedBorders],timeout:10)
        let savedBorders = borders.value as? String
        _ = capture("After tapping actual News border switch")
        XCTAssertNotNil(savedBorders)
        XCTAssertEqual(borderResult,.completed,"News border switch did not change after tapping its actual trailing control. Before \(String(describing:initialBorders)), after \(String(describing:savedBorders)); \(app.debugDescription)")
        XCTAssertEqual(savedBorders,expectedBorders)
        XCTAssertNotEqual(initialBorders,savedBorders,"News border switch did not change")
        let opacity = app.sliders["theme.materialOpacity"]
        reveal(opacity,in:scroll(),context:"Material opacity",downFirst:false)
        let initialOpacity = opacity.value as? String
        opacity.adjust(toNormalizedSliderPosition:0.35)
        let savedOpacity = opacity.value as? String
        XCTAssertNotEqual(initialOpacity,savedOpacity)
        setPreview(expanded:true)
        menu("theme.preview.screen",choose:"Sources")
        _ = capture("Live Sources preview and appearance controls")
        let full = app.buttons["theme.preview.openFull"]
        reveal(full,in:scroll(),context:"Full-screen preview",downFirst:false)
        full.tap()
        let closeFull = app.buttons["theme.preview.full.close"]
        XCTAssertTrue(closeFull.waitForExistence(timeout:15))
        XCTAssertTrue(id("theme.preview.full.palette").exists)
        XCTAssertTrue(id("theme.preview.full.layout").exists)
        for (key,title,heading) in [("browse","Browse","Recently Updated"),("myApps","My Apps","No Updates Available")] {
            let identified = app.tabBars.buttons["theme.preview.full.tab.\(key)"]
            let tab = identified.exists ? identified : app.tabBars.buttons[title].firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout:10))
            tab.tap()
            XCTAssertTrue(app.staticTexts[heading].waitForExistence(timeout:10),"Native preview page unavailable: \(title)")
            XCTAssertTrue(closeFull.exists,"Left isolated preview unexpectedly")
            _ = capture("Full-screen preview – \(title)")
        }
        closeFull.tap()
        XCTAssertTrue(id("theme.appearance").waitForExistence(timeout:15),"Could not return from isolated preview")
        setPreview(expanded:false)

        let presets = app.buttons["theme.presets.toggle"]
        reveal(presets,in:scroll(),context:"Preset catalog")
        presets.tap()
        let toxic = app.buttons["theme.preset.Toxic"]
        reveal(toxic,in:scroll(),context:"Toxic preset")
        toxic.tap()
        reveal(presets,in:scroll(),context:"Collapse preset catalog",downFirst:false)
        presets.tap()

        let field = app.textFields["theme.hex.background"]
        reveal(field,in:scroll(),context:"Light background hex",downFirst:false)
        write(field,value:"ZZZZZZ")
        let apply = app.buttons["theme.commit.background"]
        XCTAssertFalse(apply.isEnabled,"Invalid HEX enabled commit")
        write(field,value:"D8F2DA")
        XCTAssertTrue(apply.isEnabled,"A valid HEX color was rejected")
        reveal(apply,in:scroll(),context:"Apply changed background HEX")
        apply.tap()
        requireKeyboardDismissed("background HEX Apply")
        XCTAssertEqual(field.value as? String,"#D8F2DA","HEX edit was not committed")

        let expiry = app.textFields["theme.hex.healthyExpiry"]
        reveal(expiry,in:scroll(),context:"Healthy expiration badge HEX")
        write(expiry,value:"E62BFF")
        let applyExpiry = app.buttons["theme.commit.healthyExpiry"]
        XCTAssertTrue(applyExpiry.isEnabled,"Valid expiry HEX was rejected")
        reveal(applyExpiry,in:scroll(),context:"Apply changed expiry HEX")
        applyExpiry.tap()
        requireKeyboardDismissed("expiry HEX Apply")
        XCTAssertEqual(expiry.value as? String,"#E62BFF","Expiration badge edit not committed")
        setPreview(expanded:true)
        menu("theme.preview.screen",choose:"My Apps")
        let preview = id("theme.preview.canvas")
        reveal(preview,in:scroll(),context:"My Apps expiration badge preview",downFirst:false,requireHittable:false)
        XCTAssertGreaterThan(colorPixels(capture("Custom expiration badge in My Apps preview"),(230,43,255)),10,
                             "Updated healthy expiry tint not visible in preview")
        setPreview(expanded:false)
        
        let name = app.textFields["theme.saved.name"]
        reveal(name,in:scroll(),context:"Save named theme")
        name.tap()
        name.typeText("Simulator Theme")
        let save = app.buttons["theme.saved.save"]
        reveal(save,in:scroll(),context:"Save theme button")
        save.tap()
        let saved = app.buttons["Apply Simulator Theme"]
        reveal(saved,in:scroll(),context:"Saved theme library")
        XCTAssertTrue(saved.exists,"Theme library did not retain saved palette")
        _ = capture("Saved light palette")
        closeThemeEditor()

        for tab in ["Browse","Sources","My Apps","News","Settings"] {
            visit(tab)
            if tab == "My Apps" {
                requireMyAppsHeading()
            }
            let shot = capture("Global light background – \(tab)")
            let count = colorPixels(shot,customColor)
            print("Global light background \(tab): \(count) sampled pixels")
            XCTAssertGreaterThan(count,80,"Custom background not visibly applied on actual \(tab) tab")
        }

        app.terminate()
        app.launch()
        XCTAssertTrue(tabs.buttons["Browse"].waitForExistence(timeout:35),"Relaunch lost main interface")
        visit("Browse")
        XCTAssertGreaterThan(colorPixels(capture("Browse after relaunch"),customColor),80,"Appearance did not persist across app relaunch")
        openThemeEditor()
        setPreview(expanded:false)
        requireGlassStyle("Clear")
        reveal(borders,in:scroll(),context:"Persisted News borders",downFirst:false)
        XCTAssertEqual(borders.value as? String,savedBorders,"News color border setting did not persist")
        reveal(opacity,in:scroll(),context:"Persisted opacity",downFirst:false)
        XCTAssertEqual(opacity.value as? String,savedOpacity,"Material opacity did not persist")
        reveal(field,in:scroll(),context:"Persisted background hex")
        XCTAssertEqual(field.value as? String,"#D8F2DA","Palette did not persist")
        reveal(expiry,in:scroll(),context:"Persisted expiration badge HEX")
        XCTAssertEqual(expiry.value as? String,"#E62BFF","Expiration badge did not persist")
        reveal(saved,in:scroll(),context:"Persisted saved theme")
        XCTAssertTrue(saved.exists)

        menu("theme.appearance",choose:"AMOLED Black")
        closeThemeEditor()
        for tab in ["My Apps","News"] {
            visit(tab)
            if tab == "My Apps" { requireMyAppsHeading() }
            let count = colorPixels(capture("AMOLED – \(tab)"),(0,0,0),tolerance:6)
            print("AMOLED background \(tab): \(count) sampled black pixels")
            XCTAssertGreaterThan(count,1000,"Pure black appearance not visible on \(tab)")
        }
        openThemeEditor()
        setPreview(expanded:false)
        reveal(saved,in:scroll(),context:"Apply saved light theme")
        saved.tap()
        closeThemeEditor()
        visit("Browse")
        XCTAssertGreaterThan(colorPixels(capture("Restored saved theme on Browse"),customColor),80,"Saved-theme application did not restore global palette")
        print("PASS: real UI editor, invalid/valid HEX, keyboard dismissal, preset, Regular/Clear glass, News borders, preview-origin scrolling, full-screen native preview, saved library, 5 actual tabs, heading, relaunch, AMOLED, restore.")
        #else
        throw XCTSkip("This smoke test is simulator-only.")
        #endif
    }
}
