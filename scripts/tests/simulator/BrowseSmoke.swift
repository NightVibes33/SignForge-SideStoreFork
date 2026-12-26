import XCTest
import Foundation

final class DisposableBrowseSmoke: XCTestCase {
    func testBrowseTabSurvivesEntryAndReturn() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        let receipt = addUIInterruptionMonitor(withDescription: "SideStore notification permission") { alert in
            guard alert.label.contains("SideStore") && alert.label.contains("Notifications") else {
                return false
            }
            let button = alert.buttons["Don’t Allow"]
            guard button.exists else { return false }
            button.tap()
            return true
        }
        defer { removeUIInterruptionMonitor(receipt) }

        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        func screenshot(_ name: String) {
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        screenshot("Initial launch")
        let tabs = app.tabBars
        let browse = tabs.buttons["Browse"]
        if !browse.exists {
            let start = app.buttons["Get Started"]
            XCTAssertTrue(start.waitForExistence(timeout: 30), "Initial onboarding screen did not appear")
            start.tap()
            for title in ["Pairing File", "LocalDevVPN", "Apple ID"] {
                let later = app.buttons["Set Up Later"]
                XCTAssertTrue(later.waitForExistence(timeout: 12), "Normal defer-setup action unavailable: \(title)")
                later.tap()
                // All three onboarding screens use the same button text. Give UIKit time to finish the page animation.
                Thread.sleep(forTimeInterval: 0.8)
            }
            let open = app.buttons["Open SideStore"]
            XCTAssertTrue(open.waitForExistence(timeout: 12), "Normal onboarding did not finish")
            open.tap()
        }
        XCTAssertTrue(browse.waitForExistence(timeout: 35), "Tab bar failed to load after normal onboarding")
        screenshot("Before opening Browse")
        for i in 1...3 {
            XCTAssertEqual(app.state, .runningForeground)
            XCTAssertTrue(browse.isHittable)
            browse.tap()
            let nav = app.navigationBars["Browse"]
            XCTAssertTrue(nav.waitForExistence(timeout: 20), "Browse did not present")
            let catalog = app.collectionViews.firstMatch
            XCTAssertTrue(catalog.waitForExistence(timeout: 10), "Browse collection is missing")
            XCTAssertEqual(app.state, .runningForeground)
            screenshot("Browse open \(i)")
            catalog.swipeUp()
            catalog.swipeDown()
            XCTAssertEqual(app.state, .runningForeground)
            let news = tabs.buttons["News"]
            XCTAssertTrue(news.isHittable)
            news.tap()
        }
        browse.tap()
        XCTAssertTrue(app.navigationBars["Browse"].waitForExistence(timeout: 20))
        screenshot("Final Browse state")
        print("PASS: Browse tab opened and scrolled repeatedly in disposable iPhone simulator")
        #else
        throw XCTSkip("This smoke test is simulator-only.")
        #endif
    }
}
