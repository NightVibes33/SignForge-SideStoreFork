import XCTest
import UIKit
import CoreGraphics

final class DisposableThemeSmoke: XCTestCase {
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
        func reveal(_ element: XCUIElement, in scroll: XCUIElement, context: String, downFirst: Bool = true) {
            if element.exists && element.isHittable { return }
            for downward in [downFirst,!downFirst] {
                for _ in 0..<15 {
                    if element.exists && element.isHittable { return }
                    XCTAssertTrue(scroll.exists, "Scroll container missing: \(context)")
                    if downward { scroll.swipeUp() } else { scroll.swipeDown() }
                }
            }
            XCTAssertTrue(element.exists && element.isHittable, "Control not reachable: \(context)")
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
            field.tap()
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
        let customColor = (216,242,218)
        openThemeEditor()
        menu("theme.appearance",choose:"Light")
        let opacity = app.sliders["theme.materialOpacity"]
        reveal(opacity,in:scroll(),context:"Material opacity",downFirst:false)
        let initialOpacity = opacity.value as? String
        opacity.adjust(toNormalizedSliderPosition:0.35)
        let savedOpacity = opacity.value as? String
        XCTAssertNotEqual(initialOpacity,savedOpacity)
        menu("theme.preview.screen",choose:"Sources")
        _ = capture("Live Sources preview and appearance controls")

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
        if apply.isHittable { apply.tap() } else { field.typeText("\n") }
        XCTAssertEqual(field.value as? String,"#D8F2DA","HEX edit was not committed")

        let expiry = app.textFields["theme.hex.healthyExpiry"]
        reveal(expiry,in:scroll(),context:"Healthy expiration badge HEX")
        write(expiry,value:"E62BFF")
        let applyExpiry = app.buttons["theme.commit.healthyExpiry"]
        XCTAssertTrue(applyExpiry.isEnabled,"Valid expiry HEX was rejected")
        if applyExpiry.isHittable { applyExpiry.tap() } else { expiry.typeText("\n") }
        XCTAssertEqual(expiry.value as? String,"#E62BFF","Expiration badge edit not committed")
        menu("theme.preview.screen",choose:"My Apps")
        let preview = id("theme.preview.canvas")
        reveal(preview,in:scroll(),context:"My Apps expiration badge preview",downFirst:false)
        XCTAssertGreaterThan(colorPixels(capture("Custom expiration badge in My Apps preview"),(230,43,255)),10,
                             "Updated healthy expiry tint not visible in preview")
        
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
                XCTAssertTrue(app.navigationBars["My Apps"].waitForExistence(timeout:10), "My Apps navigation title disappeared after theme edit")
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
            let count = colorPixels(capture("AMOLED – \(tab)"),(0,0,0),tolerance:6)
            print("AMOLED background \(tab): \(count) sampled black pixels")
            XCTAssertGreaterThan(count,1000,"Pure black appearance not visible on \(tab)")
        }
        openThemeEditor()
        reveal(saved,in:scroll(),context:"Apply saved light theme")
        saved.tap()
        closeThemeEditor()
        visit("Browse")
        XCTAssertGreaterThan(colorPixels(capture("Restored saved theme on Browse"),customColor),80,"Saved-theme application did not restore global palette")
        print("PASS: real UI editor, invalid/valid HEX, preset, material, saved library, 5 actual tabs, relaunch, AMOLED, restore.")
        #else
        throw XCTSkip("This smoke test is simulator-only.")
        #endif
    }
}
