import XCTest
import UIKit

final class DisposableFavoritesSmoke: XCTestCase {
    func testFavoritesRoutesSourceHeartAndPersistence() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        let receipt = addUIInterruptionMonitor(withDescription:"SideStore notification permission") { alert in
            guard alert.label.contains("SideStore") && alert.label.contains("Notifications") else { return false }
            let button = alert.buttons["Don’t Allow"]
            guard button.exists else { return false }
            button.tap(); return true
        }
        defer { removeUIInterruptionMonitor(receipt) }
        app.launchArguments += ["-AppleLanguages","(en)","-AppleLocale","en_US"]
        app.launch()
        let tabs = app.tabBars
        if !tabs.buttons["Browse"].exists {
            let start = app.buttons["Get Started"]
            XCTAssertTrue(start.waitForExistence(timeout:30))
            start.tap()
            for step in ["Pairing File","LocalDevVPN","Apple ID"] {
                let later = app.buttons["Set Up Later"]
                XCTAssertTrue(later.waitForExistence(timeout:12),"Normal defer-setup missing: \(step)")
                later.tap(); Thread.sleep(forTimeInterval:0.8)
            }
            let open = app.buttons["Open SideStore"]
            XCTAssertTrue(open.waitForExistence(timeout:12))
            open.tap()
        }
        XCTAssertTrue(tabs.buttons["Browse"].waitForExistence(timeout:35))
        func capture(_ title: String) {
            let a = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
            a.name = title; a.lifetime = .keepAlways; self.add(a)
        }
        func element(_ id: String) -> XCUIElement {
            app.descendants(matching:.any).matching(identifier:id).firstMatch
        }
        func reveal(_ target: XCUIElement, in scroll: XCUIElement, _ reason: String) {
            for _ in 0..<14 {
                if target.exists && target.isHittable { return }
                XCTAssertTrue(scroll.exists,"Missing scroll container: \(reason)")
                scroll.swipeUp()
            }
            for _ in 0..<14 {
                if target.exists && target.isHittable { return }
                scroll.swipeDown()
            }
            XCTAssertTrue(target.exists && target.isHittable,"Not reachable: \(reason)\n\(app.debugDescription)")
        }
        func openSettings() {
            let settings = tabs.buttons["Settings"]
            if settings.exists && settings.isHittable { settings.tap() }
            else {
                let more = tabs.buttons["More"]
                XCTAssertTrue(more.waitForExistence(timeout:12),"Settings/More unavailable")
                more.tap()
                let row = app.tables.cells.containing(.staticText,identifier:"Settings").firstMatch
                XCTAssertTrue(row.waitForExistence(timeout:12),"Settings missing from More")
                row.tap()
            }
        }
        func backToSettings() {
            let back = app.navigationBars.buttons["Settings"].firstMatch
            if back.exists && back.isHittable { back.tap() }
            else {
                let generic = app.navigationBars.buttons["Back"].firstMatch
                if generic.exists && generic.isHittable { generic.tap() }
            }
        }
        func assertFavoritesPresented() {
            if element("favorites.list").waitForExistence(timeout:8) { return }
            XCTAssertTrue(app.navigationBars["Favorites"].waitForExistence(timeout:12),"Favorites title missing")
            let empty = app.staticTexts["Nothing saved yet"]
            let actualRow = app.staticTexts["Favorites Smoke App"]
            XCTAssertTrue(empty.exists || actualRow.exists,"Favorites content not presented; \(app.debugDescription)")
        }
        func openFavoritesFromSettings() {
            openSettings()
            let row = element("settings.favorites")
            reveal(row,in:app.tables.firstMatch,"Settings Favorites row")
            row.tap()
            assertFavoritesPresented()
        }
        func assertEmptyFavorites() {
            let empty = app.staticTexts["Nothing saved yet"]
            XCTAssertTrue(empty.waitForExistence(timeout:15),"Fresh Favorites library should be empty")
        }
        func assertHeart(_ heart: XCUIElement, saved: Bool) {
            XCTAssertTrue(heart.waitForExistence(timeout:15),"Favorite heart unavailable")
            XCTAssertEqual(heart.value as? String,saved ? "Saved" : "Not saved")
            XCTAssertEqual(heart.isSelected,saved,"Favorite accessibility selected state inconsistent")
            XCTAssertGreaterThanOrEqual(heart.frame.width,43.5,"Heart width below 44pt target")
            XCTAssertGreaterThanOrEqual(heart.frame.height,43.5,"Heart height below 44pt target")
        }
        func openUserCustomizations() {
            openSettings()
            if !app.navigationBars["User Customizations"].exists {
                let row = element("settings.userCustomizations")
                reveal(row,in:app.tables.firstMatch,"User Customizations")
                row.tap()
            }
            XCTAssertTrue(app.navigationBars["User Customizations"].waitForExistence(timeout:15))
        }
        let dedicated = tabs.buttons["favorites.tab"]
        let toggle = app.switches["favorites.separateTab"]
        func setLiveFavoritesTab(enabled: Bool) {
            reveal(toggle,in:app.scrollViews.firstMatch,"Show Favorites Tab")
            let expected = enabled ? "1" : "0"
            XCTAssertNotEqual(toggle.value as? String,expected,"Test must exercise an actual toggle transition")
            // Use the actual trailing switch, not a row's blank center.
            toggle.coordinate(withNormalizedOffset:CGVector(dx:0.93,dy:0.5)).tap()
            let changes = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@",expected),object:toggle)
            XCTAssertEqual(XCTWaiter.wait(for:[changes],timeout:10),.completed,"Favorites setting did not change")
            XCTAssertTrue(app.navigationBars["User Customizations"].exists,"Live tab update lost Settings navigation stack")
            XCTAssertTrue(tabs.buttons["Settings"].isSelected,"Live tab update changed selected Settings tab")
            XCTAssertEqual(toggle.value as? String,expected)
            if enabled {
                XCTAssertTrue(dedicated.waitForExistence(timeout:15),"Favorites did not appear immediately")
                XCTAssertTrue(tabs.buttons["More"].exists,"Enabled compact layout lacks native More")
            } else {
                let gone = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"),object:dedicated)
                XCTAssertEqual(XCTWaiter.wait(for:[gone],timeout:10),.completed,"Favorites tab did not disappear immediately")
                XCTAssertTrue(tabs.buttons["Sources"].exists && tabs.buttons["News"].exists,"Original direct tabs did not return")
            }
            capture(enabled ? "Favorites enabled instantly on same Settings screen" : "Favorites disabled instantly on same Settings screen")
        }

        openFavoritesFromSettings()
        assertEmptyFavorites()
        capture("Favorites empty via Settings")
        backToSettings()

        // The only fixture source is metadata and a small icon served from the simulator host.
        // It contains no IPA. The workflow separately rejects any request to its nonexistent IPA URL.
        let sourceName = "Favorites Smoke Source"
        let appName = "Favorites Smoke App"
        let sourceURL = "http://127.0.0.1:8765/fixture.json"
        tabs.buttons["Sources"].tap()
        let plus = app.navigationBars["Sources"].buttons["Add"]
        XCTAssertTrue(plus.waitForExistence(timeout:20))
        plus.tap()
        let input = app.textFields["apps.sidestore.io"]
        XCTAssertTrue(input.waitForExistence(timeout:20))
        input.tap(); input.typeText(sourceURL)
        if app.keyboards.count > 0 { input.typeText("\n") }
        let preview = app.collectionViews.cells.containing(NSPredicate(format:"label CONTAINS %@",sourceName)).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout:35),"Loopback fixture preview was not loaded through normal UI; \(app.debugDescription)")
        let addSourceButton = preview.buttons["add"]
        XCTAssertTrue(addSourceButton.waitForExistence(timeout:15),"Fixture preview Add control missing")
        let enabled = NSPredicate(format:"enabled == true")
        expectation(for:enabled,evaluatedWith:addSourceButton,handler:nil)
        waitForExpectations(timeout:20)
        XCTAssertTrue(addSourceButton.isEnabled)
        addSourceButton.tap()
        let done = app.navigationBars["Add Source"].buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout:15))
        done.tap()
        let confirmation = app.alerts.matching(NSPredicate(format:"label CONTAINS %@",sourceName)).firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout:20),"Expected explicit source-add confirmation")
        let confirm = confirmation.buttons["Add Source"]
        XCTAssertTrue(confirm.exists)
        confirm.tap()
        XCTAssertTrue(app.navigationBars["Sources"].waitForExistence(timeout:25),"Source modal did not return to Sources")
        let source = app.buttons.matching(NSPredicate(format:"label CONTAINS %@",sourceName)).firstMatch
        XCTAssertTrue(source.waitForExistence(timeout:35),"Fixture source was not persisted normally")
        source.tap()

        let addHeart = app.buttons.matching(identifier:"FavoriteHeartButton").matching(NSPredicate(format:"label == %@","Add \(appName) to Favorites")).firstMatch
        reveal(addHeart,in:app.collectionViews.firstMatch,"Fixture app favorite heart")
        assertHeart(addHeart,saved:false)
        let outlineFrame = addHeart.frame
        capture("Source-backed favorite heart outline, not saved")
        addHeart.tap()
        let removeHeart = app.buttons.matching(identifier:"FavoriteHeartButton").matching(NSPredicate(format:"label == %@","Remove \(appName) from Favorites")).firstMatch
        XCTAssertTrue(removeHeart.waitForExistence(timeout:15),"Heart did not update after favoriting source app")
        assertHeart(removeHeart,saved:true)
        XCTAssertEqual(removeHeart.frame.width,outlineFrame.width,accuracy:1)
        XCTAssertEqual(removeHeart.frame.height,outlineFrame.height,accuracy:1)
        capture("Source-backed favorite heart filled, saved")
        openFavoritesFromSettings()
        let favorite = app.staticTexts[appName]
        XCTAssertTrue(favorite.waitForExistence(timeout:20),"Favorited source app is missing from library")
        let details = app.buttons["favorites.openDetails"]
        XCTAssertTrue(details.waitForExistence(timeout:20),"Exact live source app action missing")
        assertHeart(app.buttons["favorites.remove"],saved:true)
        capture("Actual source app and filled heart visible in Favorites")
        details.tap() // Opens metadata details only; never tap an install/download action.
        let detailHeart = app.buttons.matching(identifier:"FavoriteHeartButton").matching(NSPredicate(format:"label == %@","Remove \(appName) from Favorites")).firstMatch
        assertHeart(detailHeart,saved:true)
        XCTAssertTrue(app.buttons["AppDetailBannerDownloadButton"].waitForExistence(timeout:15),"Actual detail route did not open")
        capture("Same filled favorite heart on actual app details")
        let favoriteBack = app.navigationBars.buttons["Favorites"].firstMatch
        if favoriteBack.exists && favoriteBack.isHittable { favoriteBack.tap() }
        else {
            let genericBack = app.navigationBars.buttons["Back"].firstMatch
            XCTAssertTrue(genericBack.exists && genericBack.isHittable,"No return from fixture detail")
            genericBack.tap()
        }
        assertFavoritesPresented()
        XCTAssertTrue(favorite.waitForExistence(timeout:15))
        backToSettings()

        openUserCustomizations()
        reveal(toggle,in:app.scrollViews.firstMatch,"Show Favorites Tab")
        XCTAssertEqual(toggle.value as? String,"0","Default optional Favorites tab should be disabled")
        setLiveFavoritesTab(enabled:true)
        setLiveFavoritesTab(enabled:false)
        setLiveFavoritesTab(enabled:true)
        dedicated.tap()
        assertFavoritesPresented()
        XCTAssertTrue(favorite.waitForExistence(timeout:20),"Live Favorites route lost saved app")
        capture("Dedicated Favorites used without restarting")
        app.terminate(); app.launch()
        XCTAssertTrue(dedicated.waitForExistence(timeout:35),"Optional Favorites tab missing after relaunch")
        dedicated.tap()
        assertFavoritesPresented()
        XCTAssertTrue(favorite.waitForExistence(timeout:20),"Favorite lost across relaunch")
        capture("Optional Favorites tab and persisted app")
        let remove = app.buttons["favorites.remove"]
        assertHeart(remove,saved:true)
        remove.tap()
        let removal = app.alerts["Remove favorite?"]
        XCTAssertTrue(removal.waitForExistence(timeout:15),"Expected explicit removal confirmation")
        removal.buttons["Remove"].tap()
        assertEmptyFavorites()
        capture("Favorite removed from disposable library")
        // The optional tab supplements rather than replaces Settings access.
        openFavoritesFromSettings()
        assertEmptyFavorites()
        backToSettings()
        openUserCustomizations()
        setLiveFavoritesTab(enabled:false)
        // Removing the fixture favorite must restore the real source appearance, too.
        tabs.buttons["Sources"].tap()
        if !addHeart.exists {
            XCTAssertTrue(source.waitForExistence(timeout:20),"Fixture source missing after relaunch")
            source.tap()
        }
        reveal(addHeart,in:app.collectionViews.firstMatch,"Restored outline source heart")
        assertHeart(addHeart,saved:false)
        capture("Source heart restored to outline after removal")
        print("PASS: actual Settings Favorites route, empty library, localhost source preview/add, outline/filled heart state and detail route, live optional tab enable/disable/re-enable, relaunch persistence, removal and synchronized source heart; no installation.")
        #else
        throw XCTSkip("This smoke test is simulator-only.")
        #endif
    }
}
