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
            a.name = title; a.lifetime = .keepAlways; add(a)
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
        let add = preview.buttons["add"]
        XCTAssertTrue(add.waitForExistence(timeout:15),"Fixture preview Add control missing")
        let enabled = NSPredicate(format:"enabled == true")
        expectation(for:enabled,evaluatedWith:add,handler:nil)
        waitForExpectations(timeout:20)
        XCTAssertTrue(add.isEnabled)
        add.tap()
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
        addHeart.tap()
        let removeHeart = app.buttons.matching(identifier:"FavoriteHeartButton").matching(NSPredicate(format:"label == %@","Remove \(appName) from Favorites")).firstMatch
        XCTAssertTrue(removeHeart.waitForExistence(timeout:15),"Heart did not update after favoriting source app")
        capture("Source-backed favorite heart selected")
        openFavoritesFromSettings()
        let favorite = app.staticTexts[appName]
        XCTAssertTrue(favorite.waitForExistence(timeout:20),"Favorited source app is missing from library")
        XCTAssertTrue(app.buttons["favorites.openDetails"].waitForExistence(timeout:20),"Exact live source app action missing")
        capture("Actual source app visible in Favorites")
        backToSettings()

        openSettings()
        let userCustomizations = element("settings.userCustomizations")
        reveal(userCustomizations,in:app.tables.firstMatch,"User Customizations")
        userCustomizations.tap()
        let toggle = app.switches["favorites.separateTab"]
        reveal(toggle,in:app.scrollViews.firstMatch,"Show Favorites Tab")
        let before = toggle.value as? String
        XCTAssertEqual(before,"0","Default optional Favorites tab should be disabled")
        toggle.tap()
        XCTAssertEqual(toggle.value as? String,"1","Favorites tab setting did not change")
        capture("Optional Favorites tab enabled")
        app.terminate(); app.launch()
        let dedicated = tabs.buttons["favorites.tab"]
        XCTAssertTrue(dedicated.waitForExistence(timeout:35),"Optional Favorites tab missing after relaunch")
        dedicated.tap()
        assertFavoritesPresented()
        XCTAssertTrue(favorite.waitForExistence(timeout:20),"Favorite lost across relaunch")
        capture("Optional Favorites tab and persisted app")
        let remove = app.buttons["favorites.remove"]
        XCTAssertTrue(remove.waitForExistence(timeout:15),"Favorite removal control unavailable")
        remove.tap()
        let removal = app.alerts["Remove favorite?"]
        XCTAssertTrue(removal.waitForExistence(timeout:15),"Expected explicit removal confirmation")
        removal.buttons["Remove"].tap()
        assertEmptyFavorites()
        capture("Favorite removed from disposable library")
        // The optional tab supplements rather than replaces Settings access.
        openFavoritesFromSettings()
        assertEmptyFavorites()
        print("PASS: actual Settings Favorites route, empty library, localhost source preview/add, source heart toggle, persisted optional tab and favorite, removal, Settings access preserved; no installation.")
        #else
        throw XCTSkip("This smoke test is simulator-only.")
        #endif
    }
}
